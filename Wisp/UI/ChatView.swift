import AppKit
import SwiftUI

struct ChatView: View {
    static let errorRowHeight: CGFloat = 36

    @EnvironmentObject var model: AssistantModel
    @EnvironmentObject var store: ConversationStore
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var commands = QuickCommandStore.shared
    @ObservedObject private var captions = LiveCaptions.shared
    @ObservedObject private var pushToTalk = PushToTalk.shared
    @AppStorage(AppSettings.settingsTabKey) private var settingsTab: SettingsView.Tab = .model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focusRequest = 0
    @State private var inputHeight = ChatInput.defaultHeight
    /// 鼠标停在面板上，或者面板拿着焦点。半透明只在两者都不成立时生效。
    @State private var isActive = false
    /// 回答流式输出时是否自动滚到底。用户自己往上翻就停下，翻回底部再接着跟。
    @State private var followsLatest = true
    @State private var isNearBottom = true

    /// 到轮次上限或对话数上限时不让继续输入。
    private var inputDisabled: Bool {
        if let conversation = store.active { return store.isAtTurnLimit(conversation) }
        return !store.canCreateNew
    }

    /// 面板底此刻的不透明度。
    ///
    /// 只有毛玻璃和边框跟着它走，文字和控件永远是实心的——透明是为了对照着底下的
    /// 窗口提问，不是为了把回答也一起看不清。开了「用的时候变实」就在悬停或聚焦时
    /// 回到 1：想读回答的那一刻不该还隔着桌面壁纸。
    private var backgroundOpacity: Double {
        let resting = settings.panelBackgroundOpacity
        guard resting < 1 else { return 1 }
        return (settings.panelOpaqueWhenActive && isActive) ? 1 : resting
    }

    var body: some View {
        ZStack {
            VisualEffect(material: .hudWindow)
                .opacity(backgroundOpacity)
            content
        }
        .clipShape(RoundedRectangle(cornerRadius: DS.windowCorner, style: .continuous))
        // specularRim 本身就是上亮下暗，再叠一层纯黑描边只会让边框发闷。
        // 透明时边框反而更要留着：底没了，它是唯一还能说清窗口边界在哪的东西。
        .overlay(
            RoundedRectangle(cornerRadius: DS.windowCorner, style: .continuous)
                .strokeBorder(DS.specularRim, lineWidth: 0.75)
        )
        .dragsPanel()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: backgroundOpacity)
        .onHover { inside in
            PanelController.shared.setPointerInside(inside)
        }
        .onReceive(NotificationCenter.default.publisher(for: .wispPanelDidShow)) { _ in
            focusRequest += 1
            isActive = true
            model.panelDidShow()
        }
        .onReceive(NotificationCenter.default.publisher(for: .wispPanelActivityChanged)) { note in
            isActive = note.userInfo?["active"] as? Bool ?? false
        }
        .onChange(of: model.speechDraftRevision) { focusRequest += 1 }
        .onChange(of: inputHeight) { _, height in
            PanelController.shared.updateCollapsedHeight(forInputHeight: height)
        }
        .onChange(of: model.panelError != nil) { PanelController.shared.rowsChanged() }
        .onChange(of: model.showsConversationList) { _, showsHistory in
            if showsHistory, model.isCollapsed { model.setCollapsed(false) }
            // 选完对话、新建或返回之后，搜索框没了，光标回到输入框。
            if !showsHistory { focusRequest += 1 }
        }
        // 准备期间输入框被禁用会丢掉焦点；准备完把它还回去，接着打下一句不用再点。
        .onChange(of: model.isPreparingResponse) { _, preparing in
            if !preparing { focusRequest += 1 }
        }
        .sheet(isPresented: $model.showsOnboarding,
               onDismiss: { model.onboardingSheetDismissed() }) {
            OnboardingView()
                .background(ScreenPrivacyWindow())
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            ContextHeaderView()

            if captions.showsStrip {
                CaptionStrip().transition(.opacity)
            }
            if pushToTalk.isActive {
                PushToTalkBar().transition(.opacity)
            }

            if !model.isCollapsed {
                Group {
                    if model.showsConversationList {
                        ConversationListView()
                    } else {
                        messageList
                    }
                }
                .transition(.opacity)
            }

            if let error = model.panelError { errorRow(error) }
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 挂在这里而不是对话列表上：面板收起时列表根本没上屏，
        // 挂在列表上的话满额时点新建不会有任何反应。
        .alert("腾出位置新建对话？", isPresented: $model.confirmsEviction) {
            Button("删掉最旧的并新建", role: .destructive) { model.evictOldestAndCreate() }
            Button("取消", role: .cancel) { model.confirmsEviction = false }
        } message: {
            let candidates = model.evictionCandidateTitles
            if candidates.count > 1 {
                Text("上限比现有的对话少，要删掉最久没更新的 \(candidates.count) 个：\(ListFormatter.localizedString(byJoining: candidates))。它们会被永久删除，无法撤销。")
            } else {
                Text("「\(candidates.first ?? "")」是最久没更新的那个，它会被永久删除，无法撤销。")
            }
        }
    }

    // MARK: - 消息

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let conversation = store.active, !conversation.messages.isEmpty {
                        let messages = conversation.messages
                        ForEach(messages) { message in
                            MessageRow(message: message).id(message.id)
                        }
                    } else {
                        ChatEmptyStateView()
                    }

                    // 上次读盘出过问题就摆在最显眼的地方，不静默吞掉。
                    if let issue = store.loadIssue {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(issue.message)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            // 只读时提示里说「在设置里备份后重新开始」，那就直接给去那里的按钮。
                            if store.isReadOnly {
                                Button("打开设置") {
                                    settingsTab = .general
                                    SettingsWindowPresenter.open(using: openSettings)
                                }
                            }
                            Button("知道了") { store.dismissLoadIssue() }
                        }
                        .font(DS.meta)
                    }

                    // 写盘失败同样要摆出来：磁盘满时再聊多久都是白聊（#35）。
                    if let saveIssue = store.saveIssue {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(saveIssue)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button("知道了") { store.dismissSaveIssue() }
                        }
                        .font(DS.meta)
                    }

                    Color.clear.frame(height: 2).id("bottom")
                }
                .padding(.horizontal, DS.gutter)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.never)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 60
            } action: { _, nearBottom in
                isNearBottom = nearBottom
            }
            // 只认用户自己的滚动：程序滚到底（.animating）不改跟随状态。
            // 以前每来一段字都强制滚到底，往上翻着读前文会被一下下拽回去。
            .onScrollPhaseChange { oldPhase, newPhase in
                switch newPhase {
                case .interacting:
                    followsLatest = false
                case .idle where oldPhase == .interacting || oldPhase == .decelerating:
                    followsLatest = isNearBottom
                default:
                    break
                }
            }
            .onChange(of: store.active?.messages.last?.text) {
                guard followsLatest else { return }
                withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            // 新的一问（或换了对话）总是跳到底并恢复跟随。
            .onChange(of: store.active?.messages.count) {
                followsLatest = true
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: store.activeID) {
                followsLatest = true
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
        .frame(maxHeight: .infinity)
        .mask(
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.95),
                .init(color: .black.opacity(0), location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
    }

    // MARK: - 输入

    private func errorRow(_ error: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(error)
                .font(DS.meta)
                .lineLimit(2)
                .textSelection(.enabled)
                .help(Text(error))
            Spacer(minLength: 0)
            ErrorDetailButton(message: error) { model.copyToPasteboard($0) }
            if let tab = model.errorSettingsTab {
                Button("打开设置") {
                    settingsTab = tab
                    SettingsWindowPresenter.open(using: openSettings)
                }
                .controlSize(.small)
            }
            Button("知道了") {
                model.errorText = nil
                pushToTalk.clearError()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, DS.gutter)
        .frame(height: Self.errorRowHeight)
        .background(DS.subtleBackground)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 0) {
            composerNotices
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    PanelController.shared.noticeHeightChanged(to: $0)
                }
            HStack(alignment: .bottom, spacing: 6) {
                ChatInput(text: $model.input,
                          placeholder: inputDisabled
                              ? String(localized: "新建对话后继续提问")
                              : String(localized: "问点什么…  Return 发送，Shift+Return 换行"),
                          isEnabled: !inputDisabled && !model.isPreparingResponse,
                          onSubmit: { model.send() },
                          onEscape: { PanelController.shared.escape() },
                          focusRequest: $focusRequest,
                          measuredHeight: $inputHeight)
                    .frame(height: inputHeight)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: DS.cardCorner, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.cardCorner, style: .continuous)
                            .strokeBorder(DS.hairline, lineWidth: 0.5)
                    )

                ResponseModeToggle()
                commandsMenu
                sendButton
            }
        }
        .padding(.horizontal, DS.gutter)
        .padding(.vertical, 9)
        .background(alignment: .top) {
            if !model.isCollapsed {
                Rectangle().fill(DS.hairline).frame(height: 0.5)
            }
        }
    }

    /// 输入框上面的提示行。收起态要为它们让出高度，所以单独成一块好量；间距算在每行里，
    /// 一行都没有时整块高度就是 0。
    private var composerNotices: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let limit = model.turnLimitMessage ?? (store.active == nil ? model.conversationLimitMessage : nil) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(limit)
                        .font(DS.meta)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    // 提示里说「新建一个」，这里就给那颗按钮；满额时它会先问要顶掉哪一个。
                    Button("新建对话") { model.newConversation() }
                        .controlSize(.small)
                        .keyboardShortcut("n", modifiers: .command)
                }
                .padding(.bottom, 5)
            }

            if model.isSpeechDraft {
                Text("转写草稿 · Enter 发送，附带当前上下文")
                    .font(DS.meta).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 5)
            }
        }
    }

    /// 常用指令随时可用，不只是空对话里那几颗胶囊。
    private var commandsMenu: some View {
        Menu {
            ForEach(commands.commands.filter(\.isRunnable)) { command in
                Button { model.run(command) } label: { Label(command.displayTitle, systemImage: command.symbol) }
                    .disabled(!model.canStartQuestion)
            }
            Divider()
            Button("编辑常用指令…") {
                settingsTab = .commands
                SettingsWindowPresenter.open(using: openSettings)
            }
        } label: {
            Image(systemName: "sparkles").font(.system(size: 11, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("常用指令")
        .accessibilityLabel(Text("常用指令"))
    }

    /// 当前在用哪家、哪个模型。放在发送键的提示里，不占版面。
    private var providerLabel: String {
        let mode = settings.responseMode
        let models = ActiveModels(settings: settings, state: .shared)
        return mode.title + " · " + models.connectionTitle + " · " + models.effectiveTitle(for: mode)
    }

    @ViewBuilder
    private var sendButton: some View {
        if model.isStreaming || model.isPreparingResponse {
            Button { model.stopStreaming() } label: {
                Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 27, height: 27)
                    .background(Circle().fill(Color.secondary))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(".", modifiers: .command)
            .help("停止（⌘.）")
            .accessibilityLabel(Text("停止生成"))
        } else {
            Button { model.send() } label: {
                Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(model.canSend ? Color.white : Color.secondary)
                    .frame(width: 27, height: 27)
                    .background(
                        Circle().fill(model.canSend ? Color.accentColor : Color.primary.opacity(0.10))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!model.canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .help("发送（⌘↩）· \(providerLabel)")
            .accessibilityLabel(Text("发送"))
            .animation(.easeOut(duration: 0.12), value: model.canSend)
        }
    }
}

// MARK: - 空状态（智能上下文与建议问题）

/// 也被 IslandRenderer 拿去离线出图，所以不是 private。
struct ChatEmptyStateView: View {
    @EnvironmentObject var model: AssistantModel
    @ObservedObject private var commands = QuickCommandStore.shared
    @ObservedObject private var settings = AppSettings.shared

    private var appName: String {
        model.packet?.appName ?? String(localized: "当前应用")
    }

    /// 发送时会带上什么。用户靠这句判断什么会离开本机，所以跟着截图开关、回答模式和采集方式说。
    static func contextNote(sendsScreenshot: Bool, readsPageText: Bool) -> String {
        switch (sendsScreenshot, readsPageText) {
        case (true, true): return String(localized: "发送时附带屏幕截图，并读取网页正文。直接提问即可。")
        case (true, false): return String(localized: "发送时附带屏幕截图，不读取网页正文。直接提问即可。")
        case (false, true): return String(localized: "发送时读取网页正文，不附带屏幕截图。直接提问即可。")
        case (false, false): return String(localized: "发送时不附带屏幕截图，也不读取网页正文。直接提问即可。")
        }
    }

    /// 排除的应用什么都不带；这次没截到图（比如没给屏幕录制权限）就不说会附带截图。
    private var contextNote: String {
        let excluded = model.packet?.isExcluded == true
        return Self.contextNote(
            sendsScreenshot: settings.sendScreenshot && !excluded && model.packet?.hasScreenshot != false,
            readsPageText: !excluded && settings.responseMode.capturesPageText && settings.captureMode.readsPageText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("问点关于「\(appName)」的事")
                        .font(.system(size: 13, weight: .medium))
                    Text(contextNote)
                        .font(DS.meta)
                        .foregroundStyle(.secondary)
                }
            }

            // 常用指令胶囊：输入框里写了的东西会作为材料跟在指令后面，所以不必等它清空。
            let runnable = commands.commands.filter(\.isRunnable)
            if !runnable.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("常用指令：")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6, alignment: .leading)],
                              alignment: .leading, spacing: 6) {
                        ForEach(runnable) { command in
                            SuggestionChip(icon: command.symbol, title: command.displayTitle) { model.run(command) }
                                // 不可用时明确压暗，而不是点了才发现没反应。
                                .disabled(!model.canStartQuestion)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 4)
    }
}

/// 空状态里的建议胶囊。hover 时描边和底色一起跟上，让它看起来确实可以点；
/// 发不出去的时候整体压暗，而不是点了没反应。
private struct SuggestionChip: View {
    let icon: String
    let title: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(hovering ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(DS.meta)
                    .lineLimit(1)
            }
            .foregroundStyle(Color.primary.opacity(0.85))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: DS.chipCorner, style: .continuous)
                    .fill(hovering ? DS.accentFaint : DS.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.chipCorner, style: .continuous)
                    .strokeBorder(hovering ? Color.accentColor.opacity(0.30) : DS.hairline,
                                  lineWidth: 0.5)
            )
        }
        .buttonStyle(PressFeedbackButtonStyle())
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = isEnabled && $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - 单条消息

private struct MessageRow: View {
    let message: Message
    @EnvironmentObject var model: AssistantModel
    @State private var showsContext = false
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        Group {
            if message.role == .user {
                userCard
            } else {
                assistantCard
            }
        }
        .onHover { hovering = $0 }
    }

    // 用户消息：精美轻量卡片
    private var userCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            contextPanel
            Text(message.text)
                .font(DS.body)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: DS.cardCorner, style: .continuous)
                .fill(Color.accentColor.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.cardCorner, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.16), lineWidth: 0.5)
        )
    }

    // 助手消息：通栏 Markdown
    private var assistantCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            contextPanel

            if message.text.isEmpty && model.isGenerating(message.id) {
                HStack(spacing: 7) {
                    PulsingDots()
                    Text("正在思考…")
                        .font(DS.meta)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                MarkdownText(raw: message.text, showsCaret: model.isGenerating(message.id))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 「上下文」按钮展开的那块。上下文记在提问那条消息上，所以两种卡片都要能画它，
    /// 以前只有助手卡片画，点提问上的按钮只会改字、什么都不出来。
    @ViewBuilder
    private var contextPanel: some View {
        if showsContext, let context = message.context {
            ScrollView {
                Text(PromptBuilder.contextBlock(context, full: true))
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: 180)
            .background(
                RoundedRectangle(cornerRadius: DS.cardCorner, style: .continuous)
                    .fill(DS.faint)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.cardCorner, style: .continuous)
                    .strokeBorder(DS.hairline, lineWidth: 0.5)
            )
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1)
                .fill(message.role == .user ? Color.accentColor : Color.secondary.opacity(0.55))
                .frame(width: 2, height: 11)

            Text(message.role == .user ? "你" : "助手")
                .font(DS.label)
                .foregroundStyle(message.role == .user ? Color.accentColor : Color.secondary)

            if message.sentScreenshot {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.tertiary)
                    .help("这一轮附了截图")
            }

            Spacer(minLength: 0)

            if message.context != nil {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { showsContext.toggle() }
                } label: {
                    Text(showsContext ? "隐藏上下文" : "上下文").font(.system(size: 9.5))
                }
                .buttonStyle(PressFeedbackButtonStyle())
                .foregroundStyle(.tertiary)
                .opacity(hovering || showsContext ? 1 : 0.52)
                .help(showsContext ? "隐藏上下文" : "上下文")
            }

            if model.canReanswerDeeply(message) {
                Button { model.reanswerDeeply(message.id) } label: {
                    HStack(spacing: 2) {
                        Image(systemName: ResponseMode.deep.symbol).font(.system(size: 9))
                        Text("深入重答").font(.system(size: 9.5))
                    }
                }
                .buttonStyle(PressFeedbackButtonStyle())
                .foregroundStyle(Color.accentColor.opacity(hovering ? 1 : 0.75))
                .help("用深入模式重新回答这个问题：读全正文、提高思考强度，替换这条回答")
                .accessibilityLabel(Text("深入重答"))
            }

            if !message.text.isEmpty {
                Button {
                    model.copyToPasteboard(message.text)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9))
                        if copied {
                            Text("已复制").font(.system(size: 9))
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(copied ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .foregroundStyle(copied ? Color.accentColor : Color.secondary.opacity(0.7))
                .contentShape(Rectangle())
                .accessibilityLabel(Text(message.role == .user ? "复制提问" : "复制回答"))
                .help(message.role == .user ? "复制提问" : "复制回答")
            }
        }
        .frame(minHeight: 16)
    }
}

/// 错误行只放得下两行：这里看完整的那段，也能复制。
private struct ErrorDetailButton: View {
    let message: String
    let copy: (String) -> Void
    @State private var shown = false
    @State private var copied = false

    var body: some View {
        Button { shown = true } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
        }
        .buttonStyle(IconButtonStyle(size: 9))
        .accessibilityLabel(Text("查看完整错误"))
        .help("查看完整错误")
        .popover(isPresented: $shown) {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    Text(message)
                        .font(DS.meta)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // 短的错误按内容高，长的到头了滚动。
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
                Button(copied ? "已复制" : "复制") {
                    copy(message)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                }
                .controlSize(.small)
            }
            .padding(DS.gutter)
            .frame(width: 320, alignment: .leading)
            .background(ScreenPrivacyWindow())
        }
    }
}
