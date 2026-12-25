import XCTest
import AppKit
import SwiftUI
@testable import Wisp

/// The half of ResponseModeTests whose subjects are AppKit/SwiftUI types
/// (PanelController, AssistantModel, ActiveModels, rendered views). Kept in
/// its own file so ResponseModeTests.swift stays Foundation-only and also
/// runs in the Linux harness.
extension ResponseModeTests {
    @MainActor
    func testCollapsedPanelHeightTracksMultilineComposerWithoutExtraDefaultSpace() {
        // One header row plus the composer; a multiline draft grows it point for point, to a cap.
        XCTAssertEqual(PanelController.collapsedHeight, 82)
        XCTAssertEqual(PanelController.collapsedHeight(forInputHeight: ChatInput.defaultHeight), 82)
        XCTAssertEqual(PanelController.collapsedHeight(forInputHeight: ChatInput.defaultHeight - 10), 82)
        XCTAssertEqual(PanelController.collapsedHeight(forInputHeight: ChatInput.defaultHeight + 60), 142)
        XCTAssertEqual(PanelController.collapsedHeight(forInputHeight: 400), 240)
    }

    @MainActor
    func testScreenshotOnlyDeepRetryRequiresMatchingWindowTitle() {
        var packet = ContextPacket(appName: "Browser", bundleID: "test.browser")
        packet.windowTitle = "Original page"
        let quickContext = packet.snapshot()
        packet.url = "https://example.com/original"
        XCTAssertTrue(AssistantModel.isSamePage(packet, quickContext))
        packet.windowTitle = "Different page"
        XCTAssertFalse(AssistantModel.isSamePage(packet, quickContext))
    }

    @MainActor
    func testCameraOffQuickSkipsCaptureAndPreservesChatHistory() async throws {
        let model = AssistantModel.shared
        let previous = model.packet
        defer { model.packet = previous }
        let fixture = ContextPacket(appName: "Capture must not run", bundleID: "test.fixture")
        model.packet = fixture
        await model.captureShot(screenshotOnly: true, attachScreenshot: false)
        XCTAssertEqual(model.packet?.id, fixture.id)
        XCTAssertFalse(model.isCapturing)
        let messages = [Message(role: .user, text: "Meeting topic one"),
                        Message(role: .assistant, text: "Agreed on option A"),
                        Message(role: .user, text: "What about the next topic?")]
        let payload = PromptBuilder.build(messages: messages, liveScreenshot: nil, mode: .quick)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        XCTAssertTrue(text.contains("Meeting topic one"))
        XCTAssertTrue(text.contains("Agreed on option A"))
        XCTAssertTrue(text.contains("What about the next topic?"))
        XCTAssertFalse(text.contains("image_url"))
    }

    @MainActor
    func testModesAndOverridesRemainEditableWhileStreamingAndRender() throws {
        let settings = AppSettings.shared
        let model = AssistantModel.shared
        let defaults = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier
        let persisted = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        let keys = ["responseMode", "responseModels"]
        let oldStreaming = model.isStreaming
        defer {
            for key in keys {
                if let value = persisted[key] { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            model.isStreaming = oldStreaming
        }
        let baseline = ProviderConfig.selection()
        model.isStreaming = true
        settings.responseMode = .quick
        settings.setResponseModel("fixture-fast", for: .quick, connection: baseline.responseConnectionKey)
        let sent = baseline.selecting(settings.responseMode, model: settings.responseModel(for: .quick, connection: baseline.responseConnectionKey))
        settings.responseMode = .deep
        settings.setResponseModel("fixture-deep", for: .deep, connection: baseline.responseConnectionKey)
        XCTAssertEqual(sent.model, "fixture-fast")
        XCTAssertEqual(settings.responseMode, .deep)
        XCTAssertEqual(settings.responseModel(for: .deep, connection: baseline.responseConnectionKey), "fixture-deep")
        XCTAssertTrue(model.isStreaming)
        let view = NSHostingView(rootView: ResponseModeSettings().padding(20).frame(width: 620, height: 520)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.isReleasedWhenClosed = false
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "/private/tmp/wisp-response-settings.png"))
    }

    @MainActor
    func testNarrowComposerFitsWithVoiceAndModeControls() throws {
        let model = AssistantModel.shared
        let collapsed = model.isCollapsed
        let enabled = LiveCaptions.shared.isEnabled
        model.setCollapsedSilently(true)
        LiveCaptions.shared.isEnabled = true
        defer {
            model.setCollapsedSilently(collapsed)
            LiveCaptions.shared.isEnabled = enabled
        }
        let view = NSHostingView(rootView: ChatView().environmentObject(model).environmentObject(model.store)
            .frame(width: 380, height: PanelController.collapsedHeight))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: PanelController.collapsedHeight), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.isReleasedWhenClosed = false
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "/private/tmp/wisp-response-narrow.png"))
    }

    /// Sending, Test Connection, the header menu and Settings all read one `ActiveModels`: Quick
    /// sends the default model itself, Deep following the default takes its High thinking level
    /// on Antigravity, an explicit per-mode choice always wins, and each connection keeps its own.
    @MainActor
    func testQuickUsesTheDefaultModelAndDeepItsHighThinkingLevel() throws {
        let defaults = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier
        let persisted = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        let keys = ["providerKind", "cliProvider", "agyModel", "agyPath", "codexModel", "responseModels", "responseMode"]
        defer {
            for key in keys {
                if let value = persisted[key] { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        let settings = AppSettings.shared, state = ModelMenuState()
        settings.providerKind = ProviderKind.codexCLI.rawValue
        settings.cliProvider = .agy
        settings.agyPath = "/fixture/agy"
        defaults.removeObject(forKey: "responseModels")
        settings.agyModel = "gemini-4-neon-low"

        var models = ActiveModels(settings: settings, state: state)
        XCTAssertEqual(models.connectionTitle, CLIProvider.agy.title)
        XCTAssertEqual(models.effectiveModel(for: .quick), "gemini-4-neon-low")
        XCTAssertEqual(models.effectiveModel(for: .deep), "gemini-4-neon-high")
        XCTAssertEqual(models.config(for: .deep).model, "gemini-4-neon-high")
        XCTAssertEqual(models.config(for: .deep).responseMode, .deep)
        XCTAssertEqual(models.config(for: .quick).model, "gemini-4-neon-low")
        XCTAssertFalse(models.defaultRaisesThinking(for: .quick))
        XCTAssertTrue(models.defaultRaisesThinking(for: .deep))
        XCTAssertTrue(models.defaultChoiceTitle(for: .quick).contains(models.title(of: "gemini-4-neon-low")))
        XCTAssertTrue(models.defaultChoiceTitle(for: .deep).contains(models.title(of: "gemini-4-neon-high")))

        // An explicit choice wins over the High level, and never moves the default model.
        models.setChoice("fixture-deep", for: .deep)
        XCTAssertEqual(models.effectiveModel(for: .deep), "fixture-deep")
        XCTAssertEqual(models.effectiveModel(for: .quick), "gemini-4-neon-low")
        XCTAssertEqual(settings.agyModel, "gemini-4-neon-low")
        XCTAssertEqual(models.presets(including: "fixture-deep").last?.slug, "fixture-deep")
        XCTAssertEqual(models.presets(including: "gemini-4-neon-low").count, models.presets.count)

        // Another connection starts from its own default; switching back restores the choice.
        settings.cliProvider = .codex
        XCTAssertEqual(ActiveModels(settings: settings, state: state).choice(for: .deep), "")
        settings.cliProvider = .agy
        XCTAssertEqual(ActiveModels(settings: settings, state: state).choice(for: .deep), "fixture-deep")
        models.setChoice("", for: .deep)

        // Models without a listed High level, already at High, or at XHigh keep the default for Deep.
        for slug in ["gpt-oss-120b-medium", "claude-sonnet-4-6", "gemini-3.8-flash-high", "gemini-4-neon-xhigh"] {
            settings.agyModel = slug
            models = ActiveModels(settings: settings, state: state)
            XCTAssertEqual(models.effectiveModel(for: .deep), slug)
            XCTAssertFalse(models.defaultRaisesThinking(for: .deep), slug)
        }

        // Codex raises thinking through its effort parameter, so both modes keep one model.
        settings.cliProvider = .codex
        settings.codexModel = "gpt-5.6-luna"
        models = ActiveModels(settings: settings, state: state)
        XCTAssertEqual(models.effectiveModel(for: .deep), "gpt-5.6-luna")
        XCTAssertEqual(models.effectiveModel(for: .quick), "gpt-5.6-luna")

        settings.cliProvider = .agy
        settings.agyModel = ""
        let empty = ActiveModels(settings: settings, state: state)
        XCTAssertEqual(empty.defaultTitle, String(localized: "Agy 默认"))
        XCTAssertEqual(empty.effectiveTitle(for: .deep), String(localized: "Agy 默认"))
    }

    /// Views under test ask for the AGY model list. Launching the installed `agy` from the test host
    /// makes macOS ask for folder access in Wisp's name.
    @MainActor
    func testTheTestHostDoesNotLaunchTheInstalledAgy() {
        let state = ModelMenuState()
        state.refreshAgy()
        XCTAssertFalse(state.isScanningAgy)
        XCTAssertEqual(state.agyPresets, AgyCLIProvider.fallbackModels)
    }

    @MainActor
    func testModelSettingsPageRenders() throws {
        let defaults = UserDefaults.standard
        let domain = Bundle.main.bundleIdentifier
        let persisted = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        let keys = ["providerKind", "cliProvider", "responseModels", "agyPath"]
        defer {
            for key in keys {
                if let value = persisted[key] { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            ModelMenuState.shared.reset()
        }
        AppSettings.shared.providerKind = ProviderKind.codexCLI.rawValue
        AppSettings.shared.cliProvider = .agy
        let view = NSHostingView(rootView: ModelSettingsView(flat: true).frame(width: 620)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
        view.frame.size = view.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.isReleasedWhenClosed = false
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "/private/tmp/wisp-model-settings.png"))
    }

    /// 头部只去掉开头的 `www.`：别处出现的是域名的一部分。
    @MainActor
    func testHeaderAddressDropsOnlyALeadingWWW() {
        XCTAssertEqual(ContextHeaderView.shortURL("https://www.example.com/"), "example.com")
        XCTAssertEqual(ContextHeaderView.shortURL("https://awww.example.com/a"), "awww.example.com/a")
        XCTAssertEqual(ContextHeaderView.shortURL("https://docs.www.example.com"), "docs.www.example.com")
        XCTAssertEqual(ContextHeaderView.shortURL("not a url"), "not a url")
    }

    /// 空对话的说明跟着截图开关和正文读取走：用户靠这句判断什么会离开本机。
    @MainActor
    func testEmptyStateSaysWhatSendingAttaches() {
        let notes = [(true, true), (true, false), (false, true), (false, false)].map {
            ChatEmptyStateView.contextNote(sendsScreenshot: $0.0, readsPageText: $0.1)
        }
        XCTAssertEqual(Set(notes).count, 4)
        XCTAssertEqual(notes[1], String(localized: "发送时附带截图，不读网页正文。"))
        XCTAssertEqual(notes[3], String(localized: "发送时不附带截图，也不读网页正文。"))
    }

    /// 英文里一个就是一个："1 turn"，不是 "1 turns"。
    @MainActor
    func testEnglishCountsUseTheSingularForOne() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let english = try XCTUnwrap(Bundle(path: path))
        let locale = Locale(identifier: "en")
        XCTAssertEqual(String(localized: "\(1) 轮", bundle: english, locale: locale), "1 turn")
        XCTAssertEqual(String(localized: "\(2) 轮", bundle: english, locale: locale), "2 turns")
        XCTAssertEqual(String(localized: "\(1) 分钟前", bundle: english, locale: locale), "1 minute ago")
        XCTAssertEqual(String(localized: "等待 \(1) 秒", bundle: english, locale: locale), "Wait 1 second")
        XCTAssertEqual(String(localized: "最多保留 \(1) 个对话", bundle: english, locale: locale),
                       "Keep at most 1 conversation")
    }

    /// 历史列表按最近使用排序，不按创建顺序；搜索结果同样。
    @MainActor
    func testConversationListShowsTheMostRecentlyUsedFirst() {
        func conversation(_ title: String, at seconds: TimeInterval) -> Conversation {
            Conversation(title: title, updatedAt: Date(timeIntervalSince1970: seconds))
        }
        let all = [conversation("alpha", at: 1), conversation("beta", at: 3), conversation("alpine", at: 2)]
        XCTAssertEqual(ConversationListView.listed(all, matching: "").map(\.title), ["beta", "alpine", "alpha"])
        XCTAssertEqual(ConversationListView.listed(all, matching: " ALP ").map(\.title), ["alpine", "alpha"])
    }

    /// 面板头部换了模型，设置页的自定义框要跟着换，不然改一个字就把旧模型写回去。
    func testCustomModelFieldFollowsAChoiceMadeElsewhere() {
        let presets = [ModelCatalog.Preset(slug: "listed", title: "Listed", note: "")]
        // 自己正在打字（写回去的只是去掉了首尾空格），清空重填也一样：不动输入框。
        XCTAssertNil(ModelCatalog.resyncedCustomField(value: "my-model", typed: "my-model ", presets: presets))
        XCTAssertNil(ModelCatalog.resyncedCustomField(value: "", typed: "", presets: presets))
        let listed = ModelCatalog.resyncedCustomField(value: "listed", typed: "my-model", presets: presets)
        XCTAssertEqual(listed?.custom, false)
        XCTAssertEqual(listed?.text, "listed")
        let other = ModelCatalog.resyncedCustomField(value: "other", typed: "my-model", presets: presets)
        XCTAssertEqual(other?.custom, true)
        XCTAssertEqual(other?.text, "other")
    }

    /// 测试连接要几秒，回来时配置变了就不能拿旧结果说事。凡是会改请求的设置都算变了。
    func testEverySettingThatChangesAConnectionTestChangesItsIdentity() {
        let base = ProviderConfig(kind: .openAICompatible, baseURL: "http://a/v1", apiKey: "k", model: "m",
                                  cliProvider: .codex, cliPath: "", responseMode: .quick)
        let changes: [(inout ProviderConfig) -> Void] = [
            { $0.kind = .ollama }, { $0.baseURL = "http://b/v1" }, { $0.apiKey = "other" }, { $0.model = "n" },
            { $0.cliProvider = .agy }, { $0.cliPath = "/usr/local/bin/x" }, { $0.responseMode = .deep },
        ]
        for change in changes {
            var changed = base
            change(&changed)
            XCTAssertNotEqual(changed.testIdentity, base.testIdentity)
        }
    }

    /// A re-answer reads the page again only when the question was about the page still open.
    func testReanswerRereadsOnlyTheSamePage() {
        func snapshot(bundle: String?, url: String?) -> ContextSnapshot {
            ContextSnapshot(appName: "App", bundleID: bundle, windowTitle: nil, url: url, pageTitle: nil, pageText: nil,
                            pageTextTotalChars: nil, selectedText: nil, iframeURLs: [], hadScreenshot: false, capturedAt: Date())
        }
        let page = ContextPacket(appName: "Chrome", bundleID: "com.google.Chrome", url: "https://example.com/a")
        XCTAssertTrue(AssistantModel.isSamePage(page, snapshot(bundle: "com.google.Chrome", url: "https://example.com/a")))
        XCTAssertFalse(AssistantModel.isSamePage(page, snapshot(bundle: "com.google.Chrome", url: "https://example.com/b")))
        XCTAssertFalse(AssistantModel.isSamePage(page, snapshot(bundle: "com.apple.Safari", url: "https://example.com/a")))
        XCTAssertFalse(AssistantModel.isSamePage(page, nil))
        XCTAssertFalse(AssistantModel.isSamePage(nil, snapshot(bundle: "com.google.Chrome", url: "https://example.com/a")))
        // The saved URL is clipped; a page with a very long one is still the same page.
        var long = page
        long.url = "data:text/html;base64," + String(repeating: "A", count: 200_000)
        XCTAssertTrue(AssistantModel.isSamePage(long, long.snapshot()))
        var otherLong = long
        otherLong.url = "data:text/html;base64," + String(repeating: "B", count: 200_000)
        XCTAssertFalse(AssistantModel.isSamePage(otherLong, long.snapshot()))
        // Two long URLs that only differ past the clip are told apart by the window title.
        var sameStart = long
        sameStart.url = (long.url ?? "") + "tail"
        XCTAssertTrue(AssistantModel.isSamePage(sameStart, long.snapshot()))
        sameStart.windowTitle = "Another page"
        XCTAssertFalse(AssistantModel.isSamePage(sameStart, long.snapshot()))
        let editor = ContextPacket(appName: "Xcode", bundleID: "com.apple.dt.Xcode")
        XCTAssertTrue(AssistantModel.isSamePage(editor, snapshot(bundle: "com.apple.dt.Xcode", url: nil)))
        var excluded = page
        excluded.isExcluded = true
        XCTAssertFalse(AssistantModel.isSamePage(excluded, snapshot(bundle: "com.google.Chrome", url: "https://example.com/a")))
    }

    /// Caption questions set to use the API fall back to the panel's connection while no key is
    /// stored, so they work with only an Agent CLI or Ollama connected.
    func testCaptionQuestionsNeedAKeyToUseTheAPI() {
        XCTAssertEqual(AssistantModel.captionConnection(asksThroughAPI: true, hasAPIKey: true), .api)
        XCTAssertEqual(AssistantModel.captionConnection(asksThroughAPI: true, hasAPIKey: false), .current)
        XCTAssertEqual(AssistantModel.captionConnection(asksThroughAPI: false, hasAPIKey: true), .current)
    }
}
