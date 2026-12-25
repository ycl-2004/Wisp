import AppKit
import Foundation
import ServiceManagement

/// 开机自启。用 macOS 13 起的 SMAppService，不写 LaunchAgent plist。
enum LaunchAtLogin {

    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static var isEnabled: Bool { status == .enabled }

    static func set(_ enabled: Bool) throws {
        if enabled {
            guard status != .enabled else { return }
            try SMAppService.mainApp.register()
        } else {
            guard status != .notRegistered else { return }
            try SMAppService.mainApp.unregister()
        }
    }

    static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// 状态行上的提醒。`.notFound` 不在这里报：从没登记过的 App 也是这个状态，打开开关就登记得上；
    /// 真登记不上时由 `enableFailureNote` 说。
    static var statusNote: String? {
        status == .requiresApproval
            ? String(localized: "系统把它拦下了。去「系统设置 → 通用 → 登录项与扩展」里允许 Wisp。")
            : nil
    }

    /// 打开开关之后还是没登记上时的说明。
    static var enableFailureNote: String? {
        status == .notFound
            ? String(localized: "系统找不到这个 App 的登录项。把 Wisp.app 放到「应用程序」或「~/应用程序」里再试。")
            : nil
    }
}

/// 界面语言。默认跟随系统，也可以在应用内钉死一种。
/// 原理是往本 App 自己的 UserDefaults 域写 `AppleLanguages`，它会盖过系统全局设置。
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system:            return String(localized: "跟随系统")
        case .english:           return "English"
        case .simplifiedChinese: return "简体中文"
        }
    }

    /// 不能直接读 AppleLanguages 来判断：没设过的时候读到的是系统那份列表，
    /// 会把「跟随系统」误判成一个具体语言。所以另存一个我们自己的键。
    static var current: AppLanguage {
        AppLanguage(rawValue: AppSettings.shared.appLanguage) ?? .system
    }

    static func apply(_ language: AppLanguage) {
        AppSettings.shared.appLanguage = language.rawValue
        let defaults = UserDefaults.standard
        switch language {
        case .system:
            defaults.removeObject(forKey: AppSettings.appleLanguagesKey)
        case .english, .simplifiedChinese:
            defaults.set([language.rawValue], forKey: AppSettings.appleLanguagesKey)
        }
    }
}

/// 退出 Wisp 的入口：菜单栏、药丸和设置里的「退出」，换语言后的重开，以及系统发来的退出请求
/// （注销、关机、别的程序让 Wisp 退出）都走这里。窗口上挂着表单（欢迎页、确认框）时 AppKit
/// 会拒绝退出：点了「退出」没反应，注销和关机也被 Wisp 拦下。所以先把表单收掉再退。
@MainActor
enum AppQuit {
    static func now() {
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        NSApp.terminate(nil)
    }
}

/// 改完语言要重开才生效：Bundle 的本地化表在进程启动时就定好了。
@MainActor
enum AppRelaunch {
    static func now() {
        // 先落盘，否则新进程可能读不到刚写的设置。
        UserDefaults.standard.synchronize()
        ConversationStore.shared.flush()

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                           configuration: configuration) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                AppQuit.now()
            }
        }
    }
}

/// 启动时那次检查的结果，用来在菜单栏里挂一条提示。
@MainActor
final class UpdateNotice: ObservableObject {
    static let shared = UpdateNotice()
    @Published var availableVersion: String?
    private init() {}
}

/// 检查 GitHub 上有没有更新版本。只读一次 releases 接口，请求只带
/// `Wisp/<版本>` 的 User-Agent，不带其他标识信息（与 PRIVACY.md 的说明一致），
/// 也不自动下载或安装——发现新版本只是给个链接。
enum UpdateChecker {

    static let repositorySlug = "ycl-2004/Wisp"

    static var latestReleaseAPI: URL {
        URL(string: "https://api.github.com/repos/\(repositorySlug)/releases/latest")!
    }

    static var releasesPage: URL {
        URL(string: "https://github.com/\(repositorySlug)/releases/latest")!
    }

    static var issuesPage: URL {
        URL(string: "https://github.com/\(repositorySlug)/issues/new")!
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// 所有对外请求共用的 User-Agent，从版本号现算，永远不会过期。
    static var userAgent: String { "Wisp/\(currentVersion)" }

    enum Outcome: Equatable {
        case upToDate(current: String)
        case available(latest: String)
        case failed(String)
    }

    private struct ReleasePayload: Decodable {
        var tagName: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
        }
    }

    static func check() async -> Outcome {
        var request = URLRequest(url: latestReleaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData

        do {
            let session = URLSession(configuration: OpenAICompatibleProvider.privateSessionConfiguration(),
                                     delegate: PrivateAPIRedirectPolicy(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            // 发布 JSON 通常几十 KB；给 1 MiB 上限，防的是抽风的响应而不是正常版本（#38）。
            let (data, response) = try await OpenAICompatibleProvider.cappedData(
                for: request, session: session, limit: 1 << 20)
            guard let http = response as? HTTPURLResponse else {
                return .failed(String(localized: "没有收到 HTTP 响应。"))
            }
            guard (200..<300).contains(http.statusCode) else {
                return .failed(String(localized: "GitHub 返回 HTTP \(http.statusCode)。"))
            }
            guard let payload = try? JSONDecoder().decode(ReleasePayload.self, from: data),
                  let tag = payload.tagName, !tag.isEmpty else {
                return .failed(String(localized: "没能从 GitHub 的响应里读出版本号。"))
            }
            AppSettings.shared.lastUpdateCheck = Date()
            return isNewer(tag, than: currentVersion)
                ? .available(latest: normalize(tag))
                : .upToDate(current: currentVersion)
        } catch let error as URLError where error.code == .notConnectedToInternet {
            return .failed(String(localized: "现在连不上网。"))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// "v0.1.0" 与 "0.1.0" 等价；按数字逐段比较，段数不同的短的一方补 0。
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let r = components(remote), l = components(local)
        for index in 0..<max(r.count, l.count) {
            let a = index < r.count ? r[index] : 0
            let b = index < l.count ? l[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    static func normalize(_ version: String) -> String {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
    }

    private static func components(_ version: String) -> [Int] {
        normalize(version)
            .split(separator: ".")
            .map { segment in
                Int(segment.prefix { $0.isNumber }) ?? 0
            }
    }
}
