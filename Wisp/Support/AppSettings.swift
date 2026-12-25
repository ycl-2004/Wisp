import Foundation

/// 一次采集能动用到什么程度。越往下拿到的正文越全，代价也越大。
enum CaptureMode: String, CaseIterable, Identifiable {
    /// 只截图 + 网址标题。不注入 JS，最快，什么都不碰。
    case screenshotOnly
    /// 额外注入 JS 读整页正文。普通网页足够，虚拟滚动页面只能拿到一屏。
    case pageText

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenshotOnly: return String(localized: "纯截图")
        case .pageText: return String(localized: "读取页面正文")
        }
    }

    var symbol: String {
        switch self {
        case .screenshotOnly: return "camera.viewfinder"
        case .pageText: return "doc.text"
        }
    }

    var detail: String {
        switch self {
        case .screenshotOnly:
            return String(localized: "只发截图和网址。不读页面，最快。")
        case .pageText:
            return String(localized: "读取页面正文。动态页面可能只包含当前可见内容。")
        }
    }

    /// 要不要注入 JS 读正文。
    var readsPageText: Bool { self != .screenshotOnly }
}

/// 截图截多大一块。和 `CaptureMode`（正文读到什么程度）是两根轴：三种采集模式都会截图。
enum CaptureScope: String, CaseIterable, Identifiable, Codable {
    /// 焦点应用最前面的那个窗口。旁边的东西一概不进画面。
    case window
    /// 焦点窗口所在的整块屏幕。排除的应用和整屏隐藏的应用会被挖掉。
    case screen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .window: return String(localized: "当前窗口")
        case .screen: return String(localized: "整个屏幕")
        }
    }

    var symbol: String {
        switch self {
        case .window: return "macwindow"
        case .screen: return "display"
        }
    }

    var detail: String {
        switch self {
        case .window:
            return String(localized: "只截焦点应用最前面的窗口，旁边的窗口不会进画面；找不到窗口时改截整块屏幕。")
        case .screen:
            return String(localized: "截焦点窗口所在的整块屏幕，旁边的窗口也在画面里。显示器越大，每个窗口里的字越小。")
        }
    }
}

/// UserDefaults 包装。不存 API Key（Key 在 Keychain）。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// 每次执行恢复出厂时递增（仅内存计数，不进 UserDefaults），供已挂载的设置视图清空内存态缓存。
    @Published private(set) var dataWipeCount = 0

    private let d: UserDefaults
    /// 调试转储的开关文件和产物放在哪。nil 是应用支持目录；测试换成临时目录。
    private let supportOverride: URL?
    private let allowsDebugDump: Bool

    private enum K {
        static let providerKind = "providerKind"
        static let baseURL = "baseURL"
        static let cloudProvider = "cloudProvider"
        static let cloudModels = "cloudModels"
        static let ollamaBaseURL = "ollamaBaseURL"
        static let ollamaModel = "ollamaModel"
        static let codexPath = "codexPath"
        static let codexModel = "codexModel"
        static let cliProvider = "cliProvider"
        static let agyPath = "agyPath"
        static let agyModel = "agyModel"
        static let claudeCodePath = "claudeCodePath"
        static let claudeCodeModel = "claudeCodeModel"
        static let model = "model"
        static let excludedBundleIDs = "excludedBundleIDs"
        static let passwordAppsExcluded = "passwordAppsExcluded"
        static let pageTextLimit = "pageTextLimit"
        static let captureMode = "captureMode"
        static let captureScope = "captureScope"
        static let screenHiddenBundleIDs = "screenHiddenBundleIDs"
        static let maxConversations = "maxConversations"
        static let maxUserTurns = "maxUserTurns"
        static let sendScreenshot = "sendScreenshot"
        static let shortcutTrigger = "shortcutTrigger"
        static let advancedShortcut = "advancedShortcut"
        static let lastActiveConversationID = "lastActiveConversationID"
        static let panelFrame = "panelFrame"
        static let debugDumpEnabled = "debugDumpEnabled"
        static let showIsland = "showIsland"
        static let showsMenuBarIcon = "showsMenuBarIcon"
        static let hideFromScreenCapture = "hideFromScreenCapture"
        static let islandPosition = "islandPosition"
        static let idleDismissSeconds = "idleDismissSeconds"
        static let panelBackgroundOpacity = "panelBackgroundOpacity"
        static let panelOpaqueWhenActive = "panelOpaqueWhenActive"
        static let checkForUpdates = "checkForUpdates"
        static let lastUpdateCheck = "lastUpdateCheck"
        static let islandOrigin = "islandOrigin"   // 0.2.0 开发期的旧键，只用于迁移
        static let islandAnchor = "islandAnchor"
        static let appLanguage = "appLanguage"
        static let listeningEnabled = "listeningEnabled"
        static let responseMode = "responseMode"
        static let responseModels = "responseModels"
        static let settingsTab = "settingsTab"
        // 下面几项由别的类型读写，但键只在这里定义一次，好让恢复出厂一并清掉
        // （以前它们不在清单里，「删除全部数据」之后还留着，#5 的漏网）。
        static let listeningPreferences = "listeningPreferences"
        static let quickCommands = "quickCommands"
        static let captionCommandsSeeded = "captionCommandsSeeded"
        /// 系统键：界面语言钉选（AppLanguage）写在本 App 自己的域里。
        static let appleLanguages = "AppleLanguages"

        /// 已删除功能留下的键（录制笔记、光标锁、本地语音模型）。不再读写，只在恢复出厂时一并清掉。
        static let retired = ["notesText", "notesPanelFrame", "localCursorEnabled", "localSpeechScanRequested"]

        /// 全部键的清单，wipeLocalData 靠它一次清干净（恢复出厂，#5）。
        /// 新增键必须同步加进这里——漏一个，那项设置就会在「删除全部
        /// 数据」之后留下来；AppSettingsWipeTests 用一份独立枚举对着它查。
        static let all: [String] = [
            providerKind, baseURL, cloudProvider, cloudModels,
            ollamaBaseURL, ollamaModel, codexPath, codexModel,
            cliProvider, agyPath, agyModel, claudeCodePath,
            claudeCodeModel, model, excludedBundleIDs, pageTextLimit,
            captureMode, captureScope, screenHiddenBundleIDs,
            maxConversations, maxUserTurns, sendScreenshot,
            shortcutTrigger, advancedShortcut, lastActiveConversationID,
            panelFrame, debugDumpEnabled,
            showIsland, showsMenuBarIcon, hideFromScreenCapture,
            islandPosition, idleDismissSeconds,
            panelBackgroundOpacity, panelOpaqueWhenActive,
            checkForUpdates, lastUpdateCheck, islandOrigin,
            islandAnchor, appLanguage, listeningEnabled,
            responseMode, responseModels, settingsTab,
            listeningPreferences, quickCommands, captionCommandsSeeded,
            appleLanguages, passwordAppsExcluded,
        ]
    }

    /// 系统「密码」和 Bitwarden：后加进默认排除名单的两项，老用户另补一次。
    private static let passwordApps = ["com.apple.Passwords", "com.bitwarden.desktop"]

    init(defaults: UserDefaults = .standard, supportDirectory: URL? = nil,
         allowsDebugDump: Bool = AppSettings.buildAllowsDebugDump) {
        d = defaults
        supportOverride = supportDirectory
        self.allowsDebugDump = allowsDebugDump
        d.register(defaults: [
            K.providerKind: ProviderKind.openAICompatible.rawValue,
            K.baseURL: CloudProvider.openRouter.baseURL ?? "",
            K.ollamaBaseURL: OllamaSupport.defaultBaseURL,
            K.ollamaModel: "",
            K.codexPath: "",
            K.codexModel: "",
            K.cliProvider: CLIProvider.codex.rawValue,
            K.agyPath: "",
            K.agyModel: "",
            K.claudeCodePath: "",
            K.claudeCodeModel: "",
            K.model: CloudProvider.openRouter.defaultModel,
            K.excludedBundleIDs: [
                "com.1password.1password",
                "com.apple.keychainaccess",
                "com.agilebits.onepassword7",
            ] + Self.passwordApps,
            K.pageTextLimit: 60_000,
            K.captureMode: CaptureMode.pageText.rawValue,
            K.captureScope: CaptureScope.window.rawValue,
            K.maxConversations: 10,
            K.maxUserTurns: 30,
            K.sendScreenshot: true,
            K.shortcutTrigger: ShortcutTriggerMode.standard.rawValue,
            K.debugDumpEnabled: false,
            K.showIsland: true,
            K.showsMenuBarIcon: true,
            K.hideFromScreenCapture: true,
            K.islandPosition: "bottom",
            K.idleDismissSeconds: 10.0,
            K.panelBackgroundOpacity: 1.0,
            K.panelOpaqueWhenActive: true,
            K.checkForUpdates: false,
            K.appLanguage: "system",
            K.listeningEnabled: true,
        ])
        addPasswordAppExclusions()
    }

    /// register(defaults:) 够不到改过排除名单的用户，所以补一次并记下来：
    /// 之后删掉哪一项都不会再被加回去。
    private func addPasswordAppExclusions() {
        guard !d.bool(forKey: K.passwordAppsExcluded) else { return }
        let current = excludedBundleIDs
        let missing = Self.passwordApps.filter { !current.contains($0) }
        if !missing.isEmpty { d.set(current + missing, forKey: K.excludedBundleIDs) }
        d.set(true, forKey: K.passwordAppsExcluded)
    }

    var providerKind: String {
        get { d.string(forKey: K.providerKind) ?? ProviderKind.openAICompatible.rawValue }
        set { d.set(newValue, forKey: K.providerKind); objectWillChange.send() }
    }

    var ollamaBaseURL: String {
        get { d.string(forKey: K.ollamaBaseURL) ?? OllamaSupport.defaultBaseURL }
        set { d.set(newValue, forKey: K.ollamaBaseURL); objectWillChange.send() }
    }

    var ollamaModel: String {
        get { d.string(forKey: K.ollamaModel) ?? "" }
        set { d.set(newValue, forKey: K.ollamaModel); objectWillChange.send() }
    }

    var codexPath: String {
        get { d.string(forKey: K.codexPath) ?? "" }
        set { d.set(newValue, forKey: K.codexPath); objectWillChange.send() }
    }

    var codexModel: String {
        get { d.string(forKey: K.codexModel) ?? "" }
        set { d.set(newValue, forKey: K.codexModel); objectWillChange.send() }
    }

    var cliProvider: CLIProvider {
        get { CLIProvider(rawValue: d.string(forKey: K.cliProvider) ?? "") ?? .codex }
        set { d.set(newValue.rawValue, forKey: K.cliProvider); objectWillChange.send() }
    }

    var agyPath: String {
        get { d.string(forKey: K.agyPath) ?? "" }
        set { d.set(newValue, forKey: K.agyPath); objectWillChange.send() }
    }

    var agyModel: String {
        get { d.string(forKey: K.agyModel) ?? "" }
        set { d.set(newValue, forKey: K.agyModel); objectWillChange.send() }
    }

    var claudeCodePath: String {
        get { d.string(forKey: K.claudeCodePath) ?? "" }
        set { d.set(newValue, forKey: K.claudeCodePath); objectWillChange.send() }
    }

    var claudeCodeModel: String {
        get { d.string(forKey: K.claudeCodeModel) ?? "" }
        set { d.set(newValue, forKey: K.claudeCodeModel); objectWillChange.send() }
    }

    var baseURL: String {
        get { d.string(forKey: K.baseURL) ?? CloudProvider.openRouter.baseURL ?? "" }
        set { d.set(newValue, forKey: K.baseURL); objectWillChange.send() }
    }

    var model: String {
        get { d.string(forKey: K.model) ?? CloudProvider.openRouter.defaultModel }
        set { d.set(newValue, forKey: K.model); objectWillChange.send() }
    }

    /// 云端接法当前选的是哪一家。0.2.x 只存了 Base URL，读不到就按它反推一次。
    var cloudProvider: CloudProvider {
        get {
            if let raw = d.string(forKey: K.cloudProvider),
               let provider = CloudProvider(rawValue: raw) { return provider }
            return CloudProvider.matching(baseURL: baseURL) ?? .custom
        }
        set { d.set(newValue.rawValue, forKey: K.cloudProvider); objectWillChange.send() }
    }

    /// 每家各自选过的模型。切回来时不用重挑，也免得把上一家的模型名发给下一家。
    private var cloudModels: [String: String] {
        get { d.dictionary(forKey: K.cloudModels) as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: K.cloudModels) }
    }

    /// 0.2.x 的出厂 Base URL 和模型。register 的默认值后来换成了 OpenRouter，
    /// 判断老配置属于哪一家时只能用这两个常量，不能读当前的默认值。
    static let legacyDefaultBaseURL = "https://api.openai.com/v1"
    static let legacyDefaultModel = "gpt-4o-mini"

    /// 0.2.x 升上来时，认出那份不分家的 Key 属于哪一家，顺便把当时的云端配置钉住。
    ///
    /// 只有实际改过 Base URL 的用户才在 UserDefaults 里落过盘；没落盘的那批人用的是
    /// 0.2.x 的出厂 OpenAI 地址。而 `baseURL` 现在会返回 register 的新默认值 OpenRouter，
    /// 照它反查，OpenAI 的 Key 会被记到 OpenRouter 名下，地址和模型也跟着静默换掉——
    /// 旧条目迁移完就删了，退不回去。所以这里一律读实际落盘的值。
    ///
    /// 只在真有旧条目时调用，全新安装不该被当成升级来改动一份本来就对的默认配置。
    func adoptLegacyCloudConfig() -> CloudProvider {
        if let persisted = d.object(forKey: K.baseURL) as? String {
            return CloudProvider.matching(baseURL: persisted) ?? .custom
        }
        // 把 0.2.x 的出厂值显式写回去，之后按新逻辑读就不会再漂移。
        baseURL = Self.legacyDefaultBaseURL
        if d.object(forKey: K.model) == nil { model = Self.legacyDefaultModel }
        let provider = CloudProvider.matching(baseURL: Self.legacyDefaultBaseURL) ?? .custom
        cloudProvider = provider
        return provider
    }

    /// 换一家：Base URL 跟着走，模型换成这一家上次用的（没用过就用它的第一个推荐）。
    func selectCloudProvider(_ provider: CloudProvider) {
        let previous = cloudProvider
        guard provider != previous else { return }
        if !model.isEmpty { cloudModels[previous.rawValue] = model }
        cloudProvider = provider
        if let url = provider.baseURL { baseURL = url }
        model = cloudModels[provider.rawValue] ?? provider.defaultModel
    }

    var excludedBundleIDs: [String] {
        get { d.stringArray(forKey: K.excludedBundleIDs) ?? [] }
        set { d.set(newValue, forKey: K.excludedBundleIDs); objectWillChange.send() }
    }

    var pageTextLimit: Int {
        // 下限防误设成 0；上限同样必要：设置里是自由输入框，调到几千万会
        // 让唯一的网页文本裁剪点失效（云端/本地路径都没有第二道预算，#44）。
        get { min(500_000, max(2_000, d.integer(forKey: K.pageTextLimit))) }
        set { d.set(newValue, forKey: K.pageTextLimit); objectWillChange.send() }
    }

    /// 一次采集能动用到什么程度。默认 `.pageText`；以前选过的「滚动采集」也回到它。
    var captureMode: CaptureMode {
        get { CaptureMode(rawValue: d.string(forKey: K.captureMode) ?? "") ?? .pageText }
        set { d.set(newValue.rawValue, forKey: K.captureMode); objectWillChange.send() }
    }

    /// 截图范围。默认只截当前窗口：画面最清楚，也不会顺带把旁边的东西发出去。
    var captureScope: CaptureScope {
        get { CaptureScope(rawValue: d.string(forKey: K.captureScope) ?? "") ?? .window }
        set { d.set(newValue.rawValue, forKey: K.captureScope); objectWillChange.send() }
    }

    /// 整屏截图时额外挖掉的应用。只管整屏；要让一个应用任何时候都不被读，放进 `excludedBundleIDs`。
    var screenHiddenBundleIDs: [String] {
        get { d.stringArray(forKey: K.screenHiddenBundleIDs) ?? [] }
        set { d.set(newValue, forKey: K.screenHiddenBundleIDs); objectWillChange.send() }
    }

    /// 整屏画面（整屏截图和演示屏）里要挖掉的全部应用。排除的应用任何时候都不截，所以一并算进来。
    var screenCaptureHiddenBundleIDs: Set<String> {
        Set(screenHiddenBundleIDs).union(excludedBundleIDs)
    }

    var maxConversations: Int {
        get { min(50, max(1, d.integer(forKey: K.maxConversations))) }
        set { d.set(newValue, forKey: K.maxConversations); objectWillChange.send() }
    }

    var maxUserTurns: Int {
        get { min(200, max(1, d.integer(forKey: K.maxUserTurns))) }
        set { d.set(newValue, forKey: K.maxUserTurns); objectWillChange.send() }
    }

    var sendScreenshot: Bool {
        get { d.bool(forKey: K.sendScreenshot) }
        set { d.set(newValue, forKey: K.sendScreenshot); objectWillChange.send() }
    }

    var shortcutTrigger: ShortcutTriggerMode {
        get {
            ShortcutTriggerMode(rawValue: d.string(forKey: K.shortcutTrigger) ?? "") ?? .standard
        }
        set { d.set(newValue.rawValue, forKey: K.shortcutTrigger); objectWillChange.send() }
    }

    var advancedShortcut: AdvancedShortcut? {
        get {
            guard let data = d.data(forKey: K.advancedShortcut) else { return nil }
            return try? JSONDecoder().decode(AdvancedShortcut.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                d.set(data, forKey: K.advancedShortcut)
            } else {
                d.removeObject(forKey: K.advancedShortcut)
            }
            objectWillChange.send()
        }
    }

    private var support: URL { supportOverride ?? Self.supportDirectory }

    /// 调试转储（last-context.json / last-screenshot.jpg）不能只认 defaults
    /// 里的布尔值（#39）：应用没有沙盒，同用户的任何进程都能用
    /// `defaults write` 把它打开，再到固定路径读走截图 — 等于借 Wisp 的
    /// 录屏授权当自己的截图通道。所以开关还要有一个「武装文件」：只有
    /// 应用内这个 setter 会在 0700 的应用支持目录里创建它，关掉就删。
    /// 单翻 defaults 键、文件不在，转储保持关闭。诚实地说，这挡的是
    /// 顺手翻键的脚本和普通恶意软件；铁了心读源码仿造文件的同用户进程
    /// 不在此列 — 那种对手也不缺别的办法。
    private var debugDumpArmFile: URL { support.appendingPathComponent("debug-dump.armed") }

    /// 调试转储只有 DEBUG 构建认。Debug 和 Release 用同一个 bundle id 和应用支持目录，
    /// 在 Debug 版里开过的开关，Release 版一律当作没开。
    static var buildAllowsDebugDump: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// 转储文件所在的目录。
    static func debugDumpDirectory(in support: URL) -> URL {
        support.appendingPathComponent("debug", isDirectory: true)
    }

    /// 启动时调用：不认调试转储的构建，把 Debug 版留下的文件删掉。
    func discardUnsupportedDebugDump() {
        if !allowsDebugDump { removeDebugDump() }
    }

    private func removeDebugDump() {
        try? FileManager.default.removeItem(at: Self.debugDumpDirectory(in: support))
        try? FileManager.default.removeItem(at: debugDumpArmFile)
    }

    var debugDumpEnabled: Bool {
        get {
            allowsDebugDump && d.bool(forKey: K.debugDumpEnabled)
                && FileManager.default.fileExists(atPath: debugDumpArmFile.path)
        }
        set {
            d.set(newValue, forKey: K.debugDumpEnabled)
            if newValue {
                try? Data().write(to: debugDumpArmFile)
            } else {
                removeDebugDump()
            }
            objectWillChange.send()
        }
    }

    var responseMode: ResponseMode {
        get {
            // Older releases stored Standard. Treat it as the new balanced
            // default rather than exposing a removed third mode after upgrade.
            guard let raw = d.string(forKey: K.responseMode), raw != ResponseMode.standard.rawValue,
                  let mode = ResponseMode(rawValue: raw) else { return .quick }
            return mode
        }
        set { objectWillChange.send(); d.set(newValue.rawValue, forKey: K.responseMode) }
    }

    func responseModel(for mode: ResponseMode, connection: String) -> String {
        let models = d.dictionary(forKey: K.responseModels) as? [String: String] ?? [:]
        return models[connection + "|" + mode.rawValue] ?? ""
    }

    func setResponseModel(_ model: String, for mode: ResponseMode, connection: String) {
        guard mode != .standard else { return }
        var models = d.dictionary(forKey: K.responseModels) as? [String: String] ?? [:]
        let key = connection + "|" + mode.rawValue
        let value = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { models.removeValue(forKey: key) } else { models[key] = value }
        objectWillChange.send()
        d.set(models, forKey: K.responseModels)
    }

    /// 语音功能的总开关。关掉之后面板上不再留那一行，快捷键也不响应。
    var listeningEnabled: Bool {
        get { d.bool(forKey: K.listeningEnabled) }
        set { d.set(newValue, forKey: K.listeningEnabled); objectWillChange.send() }
    }

    var showIsland: Bool {
        get { d.bool(forKey: K.showIsland) }
        set { d.set(newValue, forKey: K.showIsland); objectWillChange.send() }
    }

    /// `@AppStorage` 要直接绑这个键，所以键名必须能从 App 层拿到。
    static let showsMenuBarIconKey = K.showsMenuBarIcon
    static let settingsTabKey = K.settingsTab
    /// 由各自的类型读写、但登记在 `K.all` 里随恢复出厂一起清掉的键。
    static let listeningPreferencesKey = K.listeningPreferences
    static let quickCommandsKey = K.quickCommands
    static let captionCommandsSeededKey = K.captionCommandsSeeded
    static let appleLanguagesKey = K.appleLanguages

    /// 菜单栏图标由系统绘制，`sharingType` 对它无效，所以录屏里一定看得见。
    /// 关掉它是唯一能让菜单栏不留痕的办法；关掉后靠全局快捷键唤起面板，
    /// 面板头部会多出一个进设置的入口。
    var showsMenuBarIcon: Bool {
        get { d.bool(forKey: K.showsMenuBarIcon) }
        set { d.set(newValue, forKey: K.showsMenuBarIcon); objectWillChange.send() }
    }

    /// 请求兼容捕获路径排除 Wisp；不代表全局防录屏保证，也不覆盖系统生成的预览。
    var hideFromScreenCapture: Bool {
        get { d.bool(forKey: K.hideFromScreenCapture) }
        set {
            d.set(newValue, forKey: K.hideFromScreenCapture)
            objectWillChange.send()
        }
    }

    var islandPosition: String {
        get { d.string(forKey: K.islandPosition) ?? "bottom" }
        set { d.set(newValue, forKey: K.islandPosition); objectWillChange.send() }
    }

    /// 面板失去焦点后自动收起前等待的秒数。0 表示不自动收起。
    var idleDismissSeconds: Double {
        get { max(0, d.double(forKey: K.idleDismissSeconds)) }
        set { d.set(max(0, newValue), forKey: K.idleDismissSeconds); objectWillChange.send() }
    }

    /// 面板底的不透明度。1 = 完全不透明（默认），越小越能看穿到底下的窗口。
    ///
    /// 只作用在毛玻璃和边框上，文字、图标、按钮永远是实心的——透明是为了对照着
    /// 底下的东西提问，不是为了把回答也一起看不清。
    static let minimumPanelBackgroundOpacity: Double = 0.10

    var panelBackgroundOpacity: Double {
        get { Self.clampPanelOpacity(d.double(forKey: K.panelBackgroundOpacity)) }
        set {
            d.set(Self.clampPanelOpacity(newValue), forKey: K.panelBackgroundOpacity)
            objectWillChange.send()
        }
    }

    /// 鼠标停在面板上、或者面板拿到焦点时，先恢复成完全不透明。
    /// 半透明是给「一边看底下一边想问题」用的；真读起回答来还是要实底。
    var panelOpaqueWhenActive: Bool {
        get { d.bool(forKey: K.panelOpaqueWhenActive) }
        set { d.set(newValue, forKey: K.panelOpaqueWhenActive); objectWillChange.send() }
    }

    /// 落盘的值可能来自更早的版本或手改的 plist，读写两头都夹一遍。
    /// 夹到 0 会让面板彻底消失却还在吃点击，比看不清严重得多。
    private static func clampPanelOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(1, max(minimumPanelBackgroundOpacity, value))
    }

    /// 启动时去 GitHub 看一眼有没有新版本。请求只带 `Wisp/<版本>` 的 User-Agent，不自动下载。
    var checkForUpdates: Bool {
        get { d.bool(forKey: K.checkForUpdates) }
        set { d.set(newValue, forKey: K.checkForUpdates); objectWillChange.send() }
    }

    var lastUpdateCheck: Date? {
        get { d.object(forKey: K.lastUpdateCheck) as? Date }
        set { d.set(newValue, forKey: K.lastUpdateCheck) }
    }

    /// 用户把药丸拖到的位置，存的是**那颗小圆的中心**（屏幕坐标），不是窗口原点。
    /// 窗口比小圆大得多（要给展开态留地方），拿窗口原点当锚点会让小圆永远靠不到屏幕边。
    /// nil 表示还没拖过，用默认的底部居中。只对底部形态有意义。
    var islandAnchor: CGPoint? {
        get {
            guard let raw = d.string(forKey: K.islandAnchor), !raw.isEmpty else { return nil }
            return NSPointFromString(raw)
        }
        set {
            if let newValue {
                d.set(NSStringFromPoint(newValue), forKey: K.islandAnchor)
            } else {
                d.removeObject(forKey: K.islandAnchor)
            }
            objectWillChange.send()
        }
    }

    var hasCustomIslandAnchor: Bool { islandAnchor != nil }

    /// 旧键读写，只给迁移用。
    var legacyIslandOrigin: CGPoint? {
        get {
            guard let raw = d.string(forKey: K.islandOrigin), !raw.isEmpty else { return nil }
            return NSPointFromString(raw)
        }
        set {
            if newValue == nil { d.removeObject(forKey: K.islandOrigin) }
        }
    }

    /// 界面语言的选择本身（"system" / "en" / "zh-Hans"）。
    /// 真正生效靠 AppLanguage.apply 写的 AppleLanguages，这里只记住用户选了什么。
    var appLanguage: String {
        get { d.string(forKey: K.appLanguage) ?? "system" }
        set { d.set(newValue, forKey: K.appLanguage); objectWillChange.send() }
    }

    var lastActiveConversationID: String? {
        get { d.string(forKey: K.lastActiveConversationID) }
        set { d.set(newValue, forKey: K.lastActiveConversationID) }
    }

    var panelFrame: String? {
        get { d.string(forKey: K.panelFrame) }
        set { d.set(newValue, forKey: K.panelFrame) }
    }

    func isExcluded(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return excludedBundleIDs.contains(bundleID)
    }

    /// 应用支持目录：~/Library/Application Support/Wisp
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Wisp", isDirectory: true)
        try? ensurePrivateDirectory(dir)
        return dir
    }

    /// Restricts other local accounts; this does not isolate same-user processes.
    static func ensurePrivateDirectory(_ dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        // Apply to existing installations as well as new directories.
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }

    /// 恢复出厂：删除应用支持目录的全部内容（对话 JSON、聆听记录、调试
    /// 文件），并清掉 `K.all` 里的每一个 UserDefaults 键。带注册默认
    /// 值的键回到注册值、没注册的回到缺失——与全新安装第一次启动读到
    /// 的状态逐键一致（init 的 register(defaults:) 是易失域，不落盘）。
    /// Keychain、KeyboardShortcuts 库自管的快捷键绑定，以及已经读进内存的
    /// 语音偏好和常用指令，由调用方（设置页的「删除全部数据」）另行重置。
    func wipeLocalData(in directory: URL) throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch let error as CocoaError where
            error.code == .fileNoSuchFile && error.filePath == directory.path {
            // A retry after the directory has already been removed can still reset settings.
        }
        for key in K.all + K.retired {
            d.removeObject(forKey: key)
        }
        // 名单回到注册默认值，「补过了」的记号也要回到首次启动后的状态。
        addPasswordAppExclusions()
        dataWipeCount &+= 1
        objectWillChange.send()
    }
}
