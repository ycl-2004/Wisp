import Foundation

/// 本地 JSON 对话存储。固定上限、手动删除、不做时间淘汰。
@MainActor
final class ConversationStore: ObservableObject {
    static let shared = ConversationStore()

    /// 磁盘格式版本，定义在 ConversationFile 上。
    static var schemaVersion: Int { ConversationFile.currentVersion }
    /// 最多保留几份损坏备份，多的按时间从旧到新删掉。
    static let maxCorruptBackups = 3

    /// 读盘时发生过的、需要让用户知道的事。不静默吞掉。
    enum LoadIssue: Equatable {
        /// 文件解不开，已改名备份，当前列表是空的。
        case recovered(backup: String)
        /// 文件解不开，连改名备份都失败了。为了不覆盖它，本次运行禁止写盘。
        case backupFailed
        /// 文件的格式版本号读不出来（不是整数，或小于 1）。为了不覆盖它，本次运行禁止写盘。
        case unreadableVersion
        /// 文件存在、却读不出来（被占用、被文件夹占了位置等）。本次运行禁止写盘。
        case unreadable
        /// 文件来自更新版本的 Wisp。为了不覆盖它，本次运行禁止写盘。
        case newerVersion(found: Int, supported: Int)

        var message: String {
            switch self {
            case .recovered(let backup):
                return String(localized: "上次的对话记录读不出来了，已经原样备份成 \(backup)，当前列表是空的。备份文件在 Wisp 的应用支持目录里，没有被删除。")
            case .backupFailed:
                return String(localized: "上次的对话记录读不出来了，而且备份也没成功。为了不覆盖原文件，本次运行不会保存任何改动。原文件还在 Wisp 的应用支持目录里，没有被改动。")
            case .unreadableVersion:
                return String(localized: "这份对话记录的格式版本号读不出来（可能来自其他版本，或被外部修改过）。为了不按旧格式覆盖它，本次运行不会保存任何改动。")
            case .unreadable:
                return String(localized: "对话记录文件读不出来（可能被占用、损坏，或被文件夹占了位置）。本次运行不会保存任何改动，新对话在重启后不会保留。")
            case .newerVersion(let found, let supported):
                return String(localized: "这份对话记录来自更新版本的 Wisp（格式 v\(found)，本版本只认到 v\(supported)）。为了不覆盖它，本次运行不会保存任何改动。请升级 Wisp，或在设置里把它备份后重新开始。")
            }
        }
    }

    @Published private(set) var conversations: [Conversation] = []
    @Published var activeID: UUID?
    /// 有值时界面上要显示提示条。
    @Published private(set) var loadIssue: LoadIssue?
    /// 写盘失败时置位（磁盘满、目录不可写）。写成功一次就清掉。
    /// persist 以前把所有失败都吞掉，磁盘满一整场会话的记录会无声消失（#35）。
    @Published private(set) var saveIssue: String?

    /// 读到了更新版本的文件时置位。置位期间一律不写盘，否则会把用户的数据覆盖掉。
    private var persistenceBlocked = false
    /// 正在流式生成的那条回答（#45）：appendStreaming 和 updateStreaming 的非最终更新
    /// 置位，persistNow 的最终更新、占位消息被移除、或对话被删时清掉。
    /// 只存在于内存里；进程重启后本来也没有流在跑。
    private var streaming: (conversationID: UUID, messageID: UUID)?
    private var streamingConversationID: UUID? { streaming?.conversationID }
    /// 只在内存里的对话：字幕提问里有对方的原话，不写盘，也不占对话上限。
    private var ephemeralIDs: Set<UUID> = []

    private let fileURL: URL
    private let settings: AppSettings
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Inject both storage and preferences for isolated acceptance tests.
    init(fileURL: URL? = nil, settings: AppSettings? = nil) {
        self.fileURL = fileURL ?? AppSettings.supportDirectory.appendingPathComponent("conversations.json")
        self.settings = settings ?? .shared
        load()
        if let saved = self.settings.lastActiveConversationID,
           let uuid = UUID(uuidString: saved),
           conversations.contains(where: { $0.id == uuid }) {
            activeID = uuid
        } else {
            activeID = conversations.first?.id
        }
    }

    // MARK: - 读写

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            // 文件不存在是第一次启动，正常留空。但路径上明明有东西、却读不
            // 出来（比如被文件夹占了位置）时，每次写盘也必然失败 — 与其整场
            // 静默丢数据，不如一开始就只读并说明（#35）。
            if FileManager.default.fileExists(atPath: fileURL.path) {
                loadIssue = .unreadable
                persistenceBlocked = true
            }
            return
        }

        // 先只看版本号。比本版本新的文件绝不能碰——读不动，就更不能覆盖。
        if let probe = try? decoder.decode(ConversationFileVersionProbe.self, from: data) {
            // 版本号在、却不是整数（或小于 1）：不能按「缺失 = v1」处理，
            // 否则容错解码会把它当 v1 加载，下次写盘再按 v1 覆盖回去（#34）。
            if probe.hasUndecodableVersion || (probe.version.map { $0 < 1 } ?? false) {
                loadIssue = .unreadableVersion
                persistenceBlocked = true
                return
            }
            if let version = probe.version, version > Self.schemaVersion {
                loadIssue = .newerVersion(found: version, supported: Self.schemaVersion)
                persistenceBlocked = true
                return
            }
        }

        // 模型层是容错解码的：个别消息坏掉只会丢那一条，不会带走整个文件。
        if let file = try? decoder.decode(ConversationFile.self, from: data) {
            conversations = Self.deduplicated(file.conversations).map(Self.droppingEmptyAnswer)
            return
        }

        // 走到这里说明整份 JSON 都不成形了。备份改名，并且明确告诉用户。
        if let backup = moveCorruptFileAside() {
            loadIssue = .recovered(backup: backup.lastPathComponent)
            pruneCorruptBackups()
        } else {
            // 备份没成功就绝不能假装恢复过：原文件留在原地，本次运行只读，
            // 否则下一次 persist 就会把唯一一份（虽然损坏的）记录覆盖掉。
            loadIssue = .backupFailed
            persistenceBlocked = true
        }
    }

    /// 加载时按 id 去重、保留第一份（#49）：其余查找全是 first-match，
    /// 唯独 delete 是 removeAll — 重复 id（手改或合并出来的文件）会让
    /// 一份记录永远写不进去、删除时却被连带清掉。
    private static func deduplicated(_ input: [Conversation]) -> [Conversation] {
        var seenConversations = Set<UUID>()
        return input.compactMap { conversation in
            guard seenConversations.insert(conversation.id).inserted else { return nil }
            var seenMessages = Set<UUID>()
            var copy = conversation
            copy.messages = conversation.messages.filter { seenMessages.insert($0.id).inserted }
            return copy
        }
    }

    /// 末尾那条空回答是生成到一半没了进程留下的占位：没有流在跑，它只会永远显示「正在思考」。
    /// 现在占位不再写盘（见 `persist`），这里收拾的是以前的版本写下的文件。
    private static func droppingEmptyAnswer(_ conversation: Conversation) -> Conversation {
        guard let last = conversation.messages.last, last.role == .assistant, last.text.isEmpty else {
            return conversation
        }
        var copy = conversation
        copy.messages.removeLast()
        return copy
    }

    /// 把损坏文件改名备份。备份名只有秒级精度，同一秒内第二次损坏会撞上
    /// 已存在的备份名 — 撞名就加序号重试；不是撞名（权限之类）重试也没用，
    /// 直接放弃并交回 nil，让调用方走「备份失败」分支。
    private func moveCorruptFileAside() -> URL? {
        let stamp = Int(Date().timeIntervalSince1970)
        for attempt in 0..<100 {
            let name = attempt == 0 ? "corrupt-\(stamp)" : "corrupt-\(stamp)-\(attempt)"
            let backup = fileURL.deletingPathExtension().appendingPathExtension("\(name).json")
            if (try? FileManager.default.moveItem(at: fileURL, to: backup)) != nil {
                return backup
            }
            guard FileManager.default.fileExists(atPath: backup.path) else { return nil }
        }
        return nil
    }

    /// 损坏备份只留最新几份，否则每坏一次留一个几十 MB 的文件，无上限地涨。
    private func pruneCorruptBackups() {
        let directory = fileURL.deletingLastPathComponent()
        let prefix = fileURL.deletingPathExtension().lastPathComponent + ".corrupt-"
        guard let all = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let backups = all
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .sorted { lhs, rhs in
                Self.corruptBackupSortKey(lhs, prefix: prefix) < Self.corruptBackupSortKey(rhs, prefix: prefix)
            }
        guard backups.count > Self.maxCorruptBackups else { return }
        for name in backups.prefix(backups.count - Self.maxCorruptBackups) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    private static func corruptBackupSortKey(_ filename: String, prefix: String) -> (Int, Int, String) {
        let stem = String(filename.dropFirst(prefix.count).dropLast(".json".count))
        let parts = stem.split(separator: "-").compactMap { Int($0) }
        let stamp = parts.first ?? 0
        let attempt = parts.count > 1 ? parts[1] : 0
        return (stamp, attempt, filename)
    }

    private func persist() {
        // 文件比本版本新时只读不写，宁可这次改动不落盘，也不能覆盖用户的数据。
        guard !persistenceBlocked else { return }

        let file = ConversationFile(conversations: savedConversations())
        guard let data = try? encoder.encode(file) else { return noteSaveFailure() }
        let tmp = fileURL.appendingPathExtension("tmp")
        // Do not fall back to writing private content if directory protection fails.
        do { try AppSettings.ensurePrivateDirectory(fileURL.deletingLastPathComponent()) }
        catch { return noteSaveFailure() }
        do {
            try data.write(to: tmp, options: .atomic)
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tmp)
        } catch {
            do { try data.write(to: fileURL, options: .atomic) }
            catch {
                try? FileManager.default.removeItem(at: tmp)
                return noteSaveFailure()
            }
            try? FileManager.default.removeItem(at: tmp)
        }
        if saveIssue != nil { saveIssue = nil }
    }

    /// 要写盘的那一份：不含只在内存里的对话；还在生成的那条回答，空着就不写，有字就带上
    /// 「未完成」标记。生成途中任何一次写盘之后进程没了（退出、崩溃、断电），重启看到的
    /// 都不会是一个永远在思考的空壳，或一段看着像答完了的半截话。
    private func savedConversations() -> [Conversation] {
        var saved = conversations.filter { !ephemeralIDs.contains($0.id) }
        guard let streaming,
              let ci = saved.firstIndex(where: { $0.id == streaming.conversationID }),
              let mi = saved[ci].messages.firstIndex(where: { $0.id == streaming.messageID }) else { return saved }
        if saved[ci].messages[mi].text.isEmpty {
            saved[ci].messages.remove(at: mi)
        } else {
            saved[ci].messages[mi].text = Message.markedIncomplete(saved[ci].messages[mi].text)
        }
        return saved
    }

    /// 写盘失败的唯一出口：记下来让界面提示，只在状态变化时赋值，
    /// 免得磁盘一直满时每次 persist 都触发一遍界面刷新（#35）。
    private func noteSaveFailure() {
        guard saveIssue == nil else { return }
        saveIssue = String(localized: "对话记录保存失败（磁盘空间不足或目录不可写）。本次打开期间的改动在重启后会丢失。")
    }

    // MARK: - 提示条

    func dismissLoadIssue() {
        loadIssue = nil
    }

    func dismissSaveIssue() {
        saveIssue = nil
    }

    /// 「更新版本的文件」这种情况下的逃生口：把它另存一份，然后从空白开始。
    /// 只有用户在设置里显式点了才会走到这里。
    @discardableResult
    func archiveBlockingFileAndReset() -> String? {
        guard persistenceBlocked else { return nil }
        let stamp = Int(Date().timeIntervalSince1970)
        var movedTo: URL?
        for attempt in 0..<100 {
            let suffix = attempt == 0 ? "from-newer-version-\(stamp)" : "from-newer-version-\(stamp)-\(attempt)"
            let candidate = fileURL.deletingPathExtension().appendingPathExtension("\(suffix).json")
            if (try? FileManager.default.moveItem(at: fileURL, to: candidate)) != nil {
                movedTo = candidate
                break
            }
            guard FileManager.default.fileExists(atPath: candidate.path) else { return nil }
        }
        guard let backup = movedTo else { return nil }
        persistenceBlocked = false
        streaming = nil
        loadIssue = nil
        saveIssue = nil
        conversations = []
        ephemeralIDs.removeAll()
        activeID = nil
        settings.lastActiveConversationID = nil
        persist()
        return backup.lastPathComponent
    }

    var isReadOnly: Bool { persistenceBlocked }

    // MARK: - 上限

    var maxConversations: Int { settings.maxConversations }
    var maxUserTurns: Int { settings.maxUserTurns }

    var canCreateNew: Bool { savedCount < maxConversations }

    /// Conversations that count against the limit: every one except the in-memory ones.
    var savedCount: Int { conversations.count - ephemeralIDs.count }

    var active: Conversation? {
        guard let activeID else { return nil }
        return conversations.first { $0.id == activeID }
    }

    /// 当前对话存在、会写盘、而且一句都还没问。「新建对话」遇到它就直接复用。
    var activeIsBlank: Bool {
        guard let active else { return false }
        return active.messages.isEmpty && !ephemeralIDs.contains(active.id)
    }

    func isAtTurnLimit(_ conversation: Conversation) -> Bool {
        conversation.userTurnCount >= maxUserTurns
    }

    /// 满额时为了新建一个对话必须删掉的那些，最久没更新的在前。UI 拿它们来问用户
    /// 「删这些可以吗」。平时只有一个；用户把上限调低到现有数量以下时不止一个——
    /// 只删一个仍然是满的，新对话建不出来，用户却已经永久失去了一个对话。
    /// 正在流式生成的那个永不作数：流卡住时它的 updatedAt 不再刷新，
    /// 按时间挑正好会挑中它，答案会连同还在烧的 token 一起消失（#45）。
    /// 除它之外不够删的话返回空：这条路不提供。
    var evictionCandidates: [Conversation] {
        guard !canCreateNew else { return [] }
        let needed = savedCount - maxConversations + 1
        let eligible = conversations
            .filter { $0.id != streamingConversationID && !ephemeralIDs.contains($0.id) }
            .sorted { $0.updatedAt < $1.updatedAt }
        guard eligible.count >= needed else { return [] }
        return Array(eligible.prefix(needed))
    }

    // MARK: - 变更

    @discardableResult
    func createNew() -> Conversation? {
        guard canCreateNew else { return nil }
        let conversation = Conversation()
        conversations.insert(conversation, at: 0)
        activeID = conversation.id
        settings.lastActiveConversationID = conversation.id.uuidString
        persist()
        return conversation
    }

    /// 满额时腾位置再新建：删掉 `evictionCandidates`（通常就是最久没更新的那一个）。
    /// 会真的删数据，所以只在用户点了确认之后调用。
    @discardableResult
    func createNewEvictingOldest() -> Conversation? {
        let victims = Set(evictionCandidates.map(\.id))
        if !victims.isEmpty {
            conversations.removeAll { victims.contains($0.id) }
            if let activeID, victims.contains(activeID) { self.activeID = nil }
        }
        return createNew()
    }

    func select(_ id: UUID) {
        guard conversations.contains(where: { $0.id == id }) else { return }
        activeID = id
        // 不保存的对话下次启动就不在了，别让它成为「上次打开的那个」。
        if !ephemeralIDs.contains(id) { settings.lastActiveConversationID = id.uuidString }
    }

    // MARK: - 不保存的对话

    func isEphemeral(_ id: UUID) -> Bool { ephemeralIDs.contains(id) }

    /// 切到那个只在内存里的对话；还没有就建一个。
    @discardableResult
    func activateEphemeral(title: String) -> Conversation {
        if let existing = conversations.first(where: { ephemeralIDs.contains($0.id) }) {
            activeID = existing.id
            return existing
        }
        var conversation = Conversation()
        conversation.title = title
        conversations.insert(conversation, at: 0)
        ephemeralIDs.insert(conversation.id)
        activeID = conversation.id
        return conversation
    }

    /// 丢掉只在内存里的对话。正开着的话切回最近的那个已保存对话。
    func discardEphemeral() {
        guard !ephemeralIDs.isEmpty else { return }
        conversations.removeAll { ephemeralIDs.contains($0.id) }
        if let streamingConversationID, ephemeralIDs.contains(streamingConversationID) { streaming = nil }
        if let activeID, ephemeralIDs.contains(activeID) { self.activeID = conversations.first?.id }
        ephemeralIDs.removeAll()
    }

    /// 确保有一个可用的当前对话；已满且没有活跃对话时返回 nil。
    @discardableResult
    func ensureActive() -> Conversation? {
        if let active { return active }
        if let first = conversations.first(where: { !ephemeralIDs.contains($0.id) }) {
            activeID = first.id
            settings.lastActiveConversationID = first.id.uuidString
            return first
        }
        return createNew()
    }

    func append(_ message: Message, to id: UUID) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].messages.append(message)
        conversations[index].updatedAt = Date()
        conversations[index].retitleFromFirstUserMessage()
        persist()
    }

    /// 追加一条还没开始出字的回答。它从这一刻起算「生成中」，占位本身不会写盘。
    func appendStreaming(_ message: Message, to id: UUID) {
        guard conversations.contains(where: { $0.id == id }) else { return }
        streaming = (id, message.id)
        append(message, to: id)
    }

    /// 流式回答过程中就地更新最后一条 assistant 消息。不每次都写盘。
    func updateStreaming(text: String, messageID: UUID, in id: UUID, persistNow: Bool = false) {
        guard let ci = conversations.firstIndex(where: { $0.id == id }),
              let mi = conversations[ci].messages.firstIndex(where: { $0.id == messageID }) else { return }
        conversations[ci].messages[mi].text = text
        conversations[ci].updatedAt = Date()
        // persistNow 的那次更新是收尾（完成或中断标记），其余都是生成中（#45）。
        if persistNow {
            if streamingConversationID == id { streaming = nil }
        } else {
            streaming = (id, messageID)
        }
        if persistNow { persist() }
    }

    /// 深入重答重新读了同一页，问题记下的上下文换成读全的那份。
    func updateContext(_ context: ContextSnapshot?, sentScreenshot: Bool, messageID: UUID, in id: UUID) {
        guard let ci = conversations.firstIndex(where: { $0.id == id }),
              let mi = conversations[ci].messages.firstIndex(where: { $0.id == messageID }) else { return }
        conversations[ci].messages[mi].context = context
        conversations[ci].messages[mi].sentScreenshot = sentScreenshot
        persist()
    }

    func removeMessage(_ messageID: UUID, from id: UUID) {
        guard let ci = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[ci].messages.removeAll { $0.id == messageID }
        if streamingConversationID == id { streaming = nil }
        persist()
    }

    /// 撤回对话末尾那条没得到回答的提问，返回它的文字；末尾不是提问就什么都不做。
    /// 对话因此一句提问都不剩、标题又是拿这句起的，标题一起还原，等下一问重新起。
    @discardableResult
    func withdrawTrailingQuestion(from id: UUID) -> String? {
        guard let ci = conversations.firstIndex(where: { $0.id == id }),
              let question = conversations[ci].messages.last, question.role == .user else { return nil }
        conversations[ci].messages.removeLast()
        if !conversations[ci].messages.contains(where: { $0.role == .user }),
           conversations[ci].title == Conversation.title(fromQuestion: question.text) {
            conversations[ci].title = Conversation.untitledSentinel
        }
        persist()
        return question.text
    }

    func delete(_ id: UUID) {
        conversations.removeAll { $0.id == id }
        ephemeralIDs.remove(id)
        if streamingConversationID == id { streaming = nil }
        if activeID == id {
            activeID = conversations.first(where: { !ephemeralIDs.contains($0.id) })?.id ?? conversations.first?.id
            if let activeID, !ephemeralIDs.contains(activeID) {
                settings.lastActiveConversationID = activeID.uuidString
            } else {
                settings.lastActiveConversationID = nil
            }
        }
        persist()
    }

    /// Call after the factory reset has removed the store from disk.
    func resetAfterDataWipe() {
        persistenceBlocked = false
        streaming = nil
        loadIssue = nil
        saveIssue = nil
        conversations.removeAll()
        ephemeralIDs.removeAll()
        activeID = nil
        settings.lastActiveConversationID = nil
    }

    func flush() { persist() }
}
