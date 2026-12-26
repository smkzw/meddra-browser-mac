import AppKit
import MedDRACore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var pendingURLs = [URL]()
    weak var appState: AppState? {
        didSet {
            guard let appState, !pendingURLs.isEmpty else { return }
            let queued = pendingURLs
            pendingURLs.removeAll()
            appState.enqueueOrOpenExternalURLs(queued)
        }
    }

    private func appendPending(_ urls: [URL]) {
        for url in urls {
            let std = url.standardizedFileURL
            if !pendingURLs.contains(where: { $0.standardizedFileURL == std }) {
                pendingURLs.append(std)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let appState {
            appState.enqueueOrOpenExternalURLs(urls)
        } else {
            appendPending(urls)
        }
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        if let appState {
            appState.enqueueOrOpenExternalURLs(urls)
        } else {
            appendPending(urls)
        }
        sender.reply(toOpenOrPrint: .success)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--verify-resources") {
            guard ClinicalLinguistics.rules.count > 200,
                  ClinicalLinguistics.englishKey("oedema") == ClinicalLinguistics.englishKey("edema"),
                  PinyinIndex.coveredCharacterCount > 6000 else { exit(2) }
            print("MEDDRA_RESOURCES_OK"); exit(0)
        }
        NSApp.setActivationPolicy(.regular)
        if ProcessInfo.processInfo.environment["MEDDRA_NO_ACTIVATE"] != "1" {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state = appState else { return .terminateNow }
        if MainActor.assumeIsolated({ state.coding.hasUnsavedHumanEdits }) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "仍有未保存的项目工作台或近期任务修改"
            alert.informativeText = "关闭应用将丢失项目工作台以及本次会话近期任务中的未保存决定。建议先保存草稿或导出完整报告。"
            alert.addButton(withTitle: "返回保存")
            alert.addButton(withTitle: "直接退出")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        MainActor.assumeIsolated { state.cancelBackgroundWorkForWindowCloseOrTermination() }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { appState?.cancelBackgroundWorkForWindowCloseOrTermination() }
    }
}

final class MainWindowDelegate: NSObject, NSWindowDelegate {
    weak var appState: AppState?
    var onLayoutChange: ((NSWindow) -> Void)?

    private func isLastManagedWindow(_ closingWindow: NSWindow) -> Bool {
        let remaining = NSApp.windows.filter { win in
            win !== closingWindow && win.isVisible && !win.isSheet && !(win is NSPanel) && win.delegate is MainWindowDelegate
        }
        return remaining.isEmpty
    }

    func windowDidResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow { onLayoutChange?(window) }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow { onLayoutChange?(window) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow { onLayoutChange?(window) }
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow { onLayoutChange?(window) }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow { onLayoutChange?(window) }
    }

    func windowWillBeginSheet(_ notification: Notification) {
        if let window = notification.object as? NSWindow { onLayoutChange?(window) }
    }

    func windowDidEndSheet(_ notification: Notification) {
        if let window = notification.object as? NSWindow {
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.onLayoutChange?(window)
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let state = appState else { return true }
        guard isLastManagedWindow(sender) else { return true }
        if MainActor.assumeIsolated({ state.coding.hasUnsavedHumanEdits }) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "关闭窗口前请确认项目工作台决定"
            alert.informativeText = "当前项目工作台或本次会话的近期任务包含尚未导出或保存草稿的人工修改，直接关闭后不会自动保留。"
            alert.addButton(withTitle: "返回继续")
            alert.addButton(withTitle: "放弃修改并关闭")
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }
        MainActor.assumeIsolated { state.cancelBackgroundWorkForWindowCloseOrTermination() }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              isLastManagedWindow(window),
              let state = appState else { return }
        MainActor.assumeIsolated { state.cancelBackgroundWorkForWindowCloseOrTermination() }
    }
}

/// Transparent titlebar drag layer respecting system double-click preference.
struct WindowDragView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DraggableTitlebarView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DraggableTitlebarView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
                let miniaturize = UserDefaults.standard.bool(forKey: "AppleMiniaturizeOnDoubleClick")
                if action == "None" {
                    return
                } else if action == "Minimize" || miniaturize {
                    window?.miniaturize(nil)
                } else {
                    window?.performZoom(nil)
                }
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

struct WindowConfigurator: NSViewRepresentable {
    let appState: AppState

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            context.coordinator.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            guard let window = nsView?.window else { return }
            context.coordinator.applyAppearance(to: window)
        }
    }

    final class Coordinator {
        let appState: AppState
        let delegate = MainWindowDelegate()
        private weak var configuredWindow: NSWindow?
        private var keyMonitor: Any?
        private var titlebarObserver: NSObjectProtocol?
        private var isAdjustingTrafficLights = false

        init(appState: AppState) {
            self.appState = appState
            self.delegate.appState = appState
            self.delegate.onLayoutChange = { [weak self] window in
                self?.centerTrafficLights(in: window)
            }
        }

        deinit {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
            if let titlebarObserver {
                NotificationCenter.default.removeObserver(titlebarObserver)
            }
        }

        func centerTrafficLights(in window: NSWindow) {
            if !isAdjustingTrafficLights {
                let isFS = window.styleMask.contains(.fullScreen)
                MainActor.assumeIsolated {
                    if self.appState.isFullScreen != isFS {
                        self.appState.isFullScreen = isFS
                    }
                }
            }
            guard !isAdjustingTrafficLights,
                  !window.styleMask.contains(.fullScreen),
                  let closeBtn = window.standardWindowButton(.closeButton),
                  let minBtn = window.standardWindowButton(.miniaturizeButton),
                  let zoomBtn = window.standardWindowButton(.zoomButton),
                  let titlebarView = closeBtn.superview,
                  let containerView = titlebarView.superview else { return }

            isAdjustingTrafficLights = true
            defer { isAdjustingTrafficLights = false }

            let barHeight = AppPalette.toolbarHeight
            let targetContainer = NSRect(x: 0, y: window.frame.height - barHeight, width: window.frame.width, height: barHeight)
            if containerView.frame != targetContainer {
                containerView.frame = targetContainer
            }
            if titlebarView.frame != containerView.bounds {
                titlebarView.frame = containerView.bounds
            }

            let buttons = [closeBtn, minBtn, zoomBtn]
            let spacing: CGFloat = 6
            var x: CGFloat = 18
            for btn in buttons {
                let y = round((barHeight - btn.frame.height) / 2.0)
                let newOrigin = NSPoint(x: x, y: y)
                if btn.frame.origin != newOrigin {
                    btn.setFrameOrigin(newOrigin)
                }
                x += btn.frame.width + spacing
            }

            let closeFrame = titlebarView.convert(closeBtn.frame, to: nil)
            let zoomFrame = titlebarView.convert(zoomBtn.frame, to: nil)
            let midY = window.frame.height - closeFrame.midY
            let trailingX = zoomFrame.maxX
            MainActor.assumeIsolated {
                if abs(self.appState.trafficLightMidY - midY) > 0.5 {
                    self.appState.trafficLightMidY = midY
                }
                if abs(self.appState.trafficLightTrailingX - trailingX) > 0.5 {
                    self.appState.trafficLightTrailingX = trailingX
                }
            }
        }

        private func observeTitlebarContainer(in window: NSWindow) {
            if let titlebarObserver {
                NotificationCenter.default.removeObserver(titlebarObserver)
                self.titlebarObserver = nil
            }
            guard let containerView = window.standardWindowButton(.closeButton)?.superview?.superview else { return }
            containerView.postsFrameChangedNotifications = true
            titlebarObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: containerView,
                queue: .main
            ) { [weak self, weak window] _ in
                guard let self, let window else { return }
                self.centerTrafficLights(in: window)
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window else { return }
                    self.centerTrafficLights(in: window)
                }
            }
        }

        func attach(to window: NSWindow) {
            guard configuredWindow !== window else {
                applyAppearance(to: window)
                centerTrafficLights(in: window)
                return
            }
            configuredWindow = window
            window.delegate = delegate
            if let appDelegate = NSApp.delegate as? AppDelegate {
                MainActor.assumeIsolated {
                    appDelegate.appState = appState
                }
            }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = false
            window.minSize = NSSize(width: 1080, height: 680)

            let initialSize = Self.parseWindowSize()
            var frame = window.frame
            let deltaW = initialSize.width - frame.width
            let deltaH = initialSize.height - frame.height
            frame.size = initialSize
            frame.origin.x -= deltaW * 0.5
            frame.origin.y -= deltaH * 0.5
            if let visible = window.screen?.visibleFrame {
                frame.origin.x = max(visible.minX + 16, min(frame.origin.x, visible.maxX - frame.width - 16))
                frame.origin.y = max(visible.minY + 16, min(frame.origin.y, visible.maxY - frame.height - 16))
            }
            window.setFrame(frame, display: true)
            applyAppearance(to: window)
            centerTrafficLights(in: window)
            observeTitlebarContainer(in: window)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.centerTrafficLights(in: window)
            }
            installKeyMonitor()
            startGUIVerifyRunnerIfConfigured(window: window)
        }

        private static var didStartGUIVerifyRunner = false

        private func startGUIVerifyRunnerIfConfigured(window: NSWindow) {
            guard !Self.didStartGUIVerifyRunner,
                  let scriptPath = ProcessInfo.processInfo.environment["MEDDRA_GUI_VERIFY_SCRIPT"],
                  !scriptPath.isEmpty,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: scriptPath)),
                  let steps = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
            Self.didStartGUIVerifyRunner = true

            let state = appState
            let allowNoDict = ProcessInfo.processInfo.environment["MEDDRA_GUI_ALLOW_NO_DICT"] == "1"
            Task { @MainActor in
                // Wait until dictionary reader is active and initial layout renders
                if !allowNoDict {
                    for _ in 0..<240 {
                        if state.activeReader != nil && !state.isBuildingIndex { break }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
                try? await Task.sleep(for: .milliseconds(600))

                @MainActor
                func capture(to path: String, captureSheet: Bool = false) {
                    if captureSheet, let sheet = window.attachedSheet, let frameView = window.contentView?.superview, let sheetView = sheet.contentView?.superview {
                        frameView.layoutSubtreeIfNeeded()
                        sheetView.layoutSubtreeIfNeeded()
                        let bounds = frameView.bounds
                        let sBounds = sheetView.bounds
                        if let winRep = frameView.bitmapImageRepForCachingDisplay(in: bounds),
                           let sheetRep = sheetView.bitmapImageRepForCachingDisplay(in: sBounds) {
                            frameView.cacheDisplay(in: bounds, to: winRep)
                            sheetView.cacheDisplay(in: sBounds, to: sheetRep)
                            let scale = max(1, window.backingScaleFactor)
                            if let composed = NSBitmapImageRep(
                                bitmapDataPlanes: nil,
                                pixelsWide: Int(round(bounds.width * scale)),
                                pixelsHigh: Int(round(bounds.height * scale)),
                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                            ) {
                                composed.size = bounds.size
                                NSGraphicsContext.saveGraphicsState()
                                if let ctx = NSGraphicsContext(bitmapImageRep: composed) {
                                    NSGraphicsContext.current = ctx
                                    winRep.draw(in: bounds)
                                    NSColor.black.withAlphaComponent(0.24).setFill()
                                    bounds.fill()
                                    let rect = NSRect(
                                        x: sheet.frame.origin.x - window.frame.origin.x,
                                        y: sheet.frame.origin.y - window.frame.origin.y,
                                        width: sheet.frame.size.width,
                                        height: sheet.frame.size.height
                                    )
                                    let pathShape = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
                                    NSColor.windowBackgroundColor.setFill()
                                    pathShape.fill()
                                    NSGraphicsContext.saveGraphicsState()
                                    pathShape.addClip()
                                    sheetRep.draw(in: rect)
                                    NSGraphicsContext.restoreGraphicsState()
                                }
                                NSGraphicsContext.restoreGraphicsState()
                                if let data = composed.representation(using: .png, properties: [:]) {
                                    let url = URL(fileURLWithPath: path)
                                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                                    try? data.write(to: url, options: .atomic)
                                    print("VERIFY_CAPTURE status=0 mode=composite path=\(path)")
                                    fflush(stdout)
                                    return
                                }
                            }
                        }
                    }
                    let targetWin: NSWindow = (captureSheet ? (window.attachedSheet ?? window) : window)
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    proc.arguments = ["-x", "-o", "-l", String(targetWin.windowNumber), path]
                    try? proc.run()
                    proc.waitUntilExit()
                    print("VERIFY_CAPTURE status=\(proc.terminationStatus) win=\(targetWin.windowNumber) path=\(path)")
                    fflush(stdout)
                }

                @MainActor
                func findElement(in root: AnyObject, id: String, prefix: Bool = false) -> AnyObject? {
                    if let acc = root as? NSAccessibilityProtocol {
                        if let aid = acc.accessibilityIdentifier(), !aid.isEmpty && (prefix ? aid.hasPrefix(id) : aid == id) { return root }
                        if let children = acc.accessibilityChildren() {
                            for child in children {
                                if let found = findElement(in: child as AnyObject, id: id, prefix: prefix) { return found }
                            }
                        }
                    }
                    if let view = root as? NSView {
                        let aid = view.accessibilityIdentifier()
                        if !aid.isEmpty && (prefix ? aid.hasPrefix(id) : aid == id) {
                            return view
                        }
                        for sub in view.subviews {
                            if let found = findElement(in: sub, id: id, prefix: prefix) { return found }
                        }
                    }
                    return nil
                }

                @MainActor
                func pressByID(_ id: String, prefix: Bool = false) -> Bool {
                    let roots: [AnyObject] = [window.attachedSheet?.contentView, window.contentView, window].compactMap { $0 }
                    for root in roots {
                        if let el = findElement(in: root, id: id, prefix: prefix) {
                            if let acc = el as? NSAccessibilityProtocol, acc.accessibilityPerformPress() {
                                return true
                            }
                            if let btn = el as? NSControl {
                                btn.performClick(nil)
                                return true
                            }
                        }
                    }
                    return false
                }

                @MainActor
                func sendSyntheticClick(x: Double, y: Double, targetWin: NSWindow, clickCount: Int = 1) {
                    let appKitY = targetWin.frame.height - y
                    let pt = NSPoint(x: x, y: appKitY)
                    if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: targetWin.windowNumber, context: nil, eventNumber: clickCount * 2 - 1, clickCount: clickCount, pressure: 1),
                       let up = NSEvent.mouseEvent(with: .leftMouseUp, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: targetWin.windowNumber, context: nil, eventNumber: clickCount * 2, clickCount: clickCount, pressure: 0) {
                        targetWin.sendEvent(down)
                        targetWin.sendEvent(up)
                    }
                }

                @MainActor
                func logState(_ label: String) {
                    let crumb = state.browse.breadcrumb.map { "\($0.level.shortCode):\($0.codeText)" }.joined(separator: ">")
                    let selSMQ = state.browse.selectedSMQ.map { "\($0.codeText)" } ?? "nil"
                    let pathKey = state.browse.selectedTreePathKey ?? "nil"
                    let inspDesc: String = {
                        switch state.inspectorSelection {
                        case .term(let t): return "term:\(t.codeText)"
                        case .smq(let c): return "smq:\(c)"
                        case nil: return "nil"
                        }
                    }()
                    let selRowLLT = state.coding.selectedModel?.displayLLT?.codeText ?? "nil"
                    let sibParent = state.browse.showingLLTSiblingsParentPT?.codeText ?? "nil"
                    let topHitCode = state.search.response?.hits.first?.term.codeText ?? "nil"
                    let topHitName = state.search.response?.hits.first?.term.zh ?? "nil"
                    let ds: String = state.coding.diffSummary.map { "\($0.eligible):\($0.inherited):\($0.added):\($0.modifiedVerbatim):\($0.dictionaryConflict)" } ?? "nil"
                    let domains = state.coding.presentDomains.map(\.rawValue).joined(separator: ",")
                    let matched = state.coding.domainStats[.matched, default: 0]
                    let attention = state.coding.domainStats[.attention, default: 0]
                    let ignored = state.coding.domainStats[.ignored, default: 0]
                    print("VERIFY_STATE [\(label)] isKey=\(window.isKeyWindow) appearance=\(state.appearance.rawValue) tab=\(state.activeTab.rawValue) subMode=\(state.browse.subMode.rawValue) pathKey=\(pathKey) crumb=\(crumb) sibParent=\(sibParent) gridTotal=\(state.browse.gridPage?.total ?? 0) gridOffset=\(state.browse.gridOffset) smq=\(selSMQ) smqQuery='\(state.browse.smqQuery)' insp=\(inspDesc) topHit=\(topHitCode):\(topHitName) backStack=\(state.navigationBackStack.count) embeddedInsp=\(state.coding.showEmbeddedInspector) selRowLLT=\(selRowLLT) checked=\(state.coding.selectedRowIDs.count) hasSheet=\(window.attachedSheet != nil) rows=\(state.coding.pagedRows.count) totalRows=\(state.coding.totalFilteredRows) allFiltered=\(state.coding.allFilteredRowIDs().count) domains=\(domains) matched=\(matched) attention=\(attention) ignored=\(ignored) mapper=\(state.coding.showColumnMapper) pendingDoc='\(state.coding.document?.sourceFilename ?? "nil")' diffFilter=\(state.coding.diffFilter.rawValue) diffSummary=\(ds) toast='\(state.toast?.message ?? "")' winW=\(Int(window.frame.width)) winH=\(Int(window.frame.height))")
                    fflush(stdout)
                }

                for step in steps {
                    let action = step["action"] as? String ?? ""
                    let label = step["label"] as? String ?? action
                    switch action {
                    case "wait":
                        let ms = step["ms"] as? Int ?? 400
                        try? await Task.sleep(for: .milliseconds(ms))
                    case "search":
                        let q = step["query"] as? String ?? ""
                        state.activeTab = .search
                        state.search.mode = .clinical
                        state.search.query = q
                        await state.performSearchImmediate(query: q)
                        try? await Task.sleep(for: .milliseconds(500))
                        logState(label)
                    case "press":
                        let id = step["id"] as? String ?? ""
                        let prefix = step["prefix"] as? Bool ?? false
                        let ok = pressByID(id, prefix: prefix)
                        print("VERIFY_PRESS [\(label)] id=\(id) ok=\(ok)")
                        fflush(stdout)
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "click_xy":
                        let x = step["x"] as? Double ?? 0
                        let y = step["y"] as? Double ?? 0
                        let clicks = max(1, step["clicks"] as? Int ?? 1)
                        let targetWin = window.attachedSheet ?? window
                        for clickIndex in 1...clicks {
                            sendSyntheticClick(x: x, y: y, targetWin: targetWin, clickCount: clickIndex)
                            if clickIndex < clicks {
                                try? await Task.sleep(for: .milliseconds(80))
                            }
                        }
                        print("VERIFY_CLICK_XY [\(label)] x=\(x) y=\(y) clicks=\(clicks)")
                        fflush(stdout)
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "key":
                        let ch = step["char"] as? String ?? ""
                        let keyCode = UInt16(step["keyCode"] as? Int ?? 0)
                        var mods: NSEvent.ModifierFlags = []
                        if step["cmd"] as? Bool == true { mods.insert(.command) }
                        if step["shift"] as? Bool == true { mods.insert(.shift) }
                        if let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: keyCode) {
                            _ = self.handleKeyDown(ev)
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 450))
                        logState(label)
                    case "set_appearance":
                        let mode = (step["mode"] as? String ?? "light") == "dark" ? AppAppearance.dark : .light
                        state.setAppearance(mode)
                        self.applyAppearance(to: window)
                        try? await Task.sleep(for: .milliseconds(450))
                        logState(label)
                    case "expand_paths":
                        NotificationCenter.default.post(name: Notification.Name("MedDRAVerifyExpandPaths"), object: nil)
                        try? await Task.sleep(for: .milliseconds(700))
                        logState(label)
                    case "toggle_appearance":
                        let eff: ColorScheme = state.appearance == .dark ? .dark : .light
                        state.toggleLightDarkAppearance(currentResolvedScheme: eff)
                        self.applyAppearance(to: window)
                        try? await Task.sleep(for: .milliseconds(450))
                        logState(label)
                    case "set_tab":
                        if let raw = step["tab"] as? String, let t = WorkspaceTab(rawValue: raw) {
                            state.switchWorkspace(to: t)
                        }
                        try? await Task.sleep(for: .milliseconds(400))
                        logState(label)
                    case "set_lookup_subtab":
                        if let raw = step["subtab"] as? String, let sub = LookupSubTab(rawValue: raw) {
                            state.activeTab = .search
                            state.setLookupSubTab(sub)
                        }
                        try? await Task.sleep(for: .milliseconds(450))
                        logState(label)
                    case "set_settings_section":
                        if let raw = step["section"] as? String, let sec = SettingsSectionTab(rawValue: raw) {
                            state.activeTab = .settings
                            state.settingsSection = sec
                        }
                        try? await Task.sleep(for: .milliseconds(400))
                        logState(label)
                    case "run_quick":
                        let text = step["text"] as? String ?? ""
                        let domain = (step["domain"] as? String).flatMap(CodingType.init(rawValue:)) ?? .ae
                        state.activeTab = .quickCode
                        state.quickInputText = text
                        state.quickDomain = domain
                        state.isRunningQuick = true
                        if let rows = try? await state.runQuick(text, domain: domain) {
                            state.quickRows = rows
                        }
                        state.isRunningQuick = false
                        try? await Task.sleep(for: .milliseconds(450))
                        logState(label)
                    case "set_coding_domain":
                        if let raw = step["domain"] as? String {
                            state.coding.selectDomain(raw == "ALL" ? nil : CodingType(rawValue: raw))
                        }
                        try? await Task.sleep(for: .milliseconds(350))
                        logState(label)
                    case "toggle_coding_llt":
                        let contains = step["contains"] as? String ?? ""
                        if let row = state.coding.filteredRowSummaries().first(where: { $0.rawTerm.contains(contains) }) ?? state.coding.filteredRowSummaries().first {
                            state.toggleCodingLLTInspector(rowID: row.id)
                        }
                        try? await Task.sleep(for: .milliseconds(450))
                        logState(label)
                    case "double_click_coding_llt":
                        let contains = step["contains"] as? String ?? ""
                        if let row = state.coding.filteredRowSummaries().first(where: { $0.rawTerm.contains(contains) }),
                           let code = row.llt?.code,
                           let term = state.activeReader?.term(code: code, level: .llt) {
                            state.coding.selectedTermID = row.id
                            state.navigate(to: .term(term), from: .locateInTree)
                        }
                        try? await Task.sleep(for: .milliseconds(550))
                        logState(label)
                    case "start_audit_file":
                        if let path = step["path"] as? String {
                            let url = URL(fileURLWithPath: path)
                            if let doc = try? ListingParser.parse(url: url) {
                                state.activeTab = .audit
                                state.auditSourceFilename = doc.sourceFilename
                                try? await state.startAudit(document: doc)
                                if let audit = state.audit {
                                    state.auditResolutions = await audit.resolutions
                                    state.auditConsistencyGroups = await audit.consistency()
                                    state.auditSelectedRowID = audit.rows.first(where: { $0.risk != .ok })?.id ?? audit.rows.first?.id
                                    state.auditRevision &+= 1
                                }
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(550))
                        logState(label)
                    case "set_audit_mode":
                        if let raw = step["mode"] as? String, let mode = AuditViewMode(rawValue: raw) {
                            state.auditViewMode = mode
                            if mode == .consistency, let audit = state.audit {
                                state.auditConsistencyGroups = await audit.consistency()
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(400))
                        logState(label)
                    case "set_browse_view_mode":
                        if let raw = step["mode"] as? String, let mode = BrowseGridViewMode(rawValue: raw) {
                            state.browse.gridViewMode = mode
                        }
                        try? await Task.sleep(for: .milliseconds(350))
                        logState(label)
                    case "locate_large_soc":
                        if let reader = state.activeReader {
                            let targetName = step["nameContains"] as? String ?? "胃肠"
                            if let soc = reader.roots().first(where: { $0.zh.contains(targetName) || $0.en.localizedCaseInsensitiveContains(targetName) }) {
                                state.navigate(to: .term(soc), from: .browseTree)
                                try? await Task.sleep(for: .milliseconds(700))
                            }
                        }
                        logState(label)
                    case "locate_llt":
                        if let reader = state.activeReader,
                           let code = step["code"] as? UInt32,
                           let term = reader.term(code: code, level: .llt) {
                            state.navigate(to: .term(term), from: .locateInTree)
                            try? await Task.sleep(for: .milliseconds(800))
                        }
                        logState(label)
                    case "import_listing":
                        if let path = step["path"] as? String {
                            let openMapper = step["openMapper"] as? Bool ?? false
                            let autoExtract = step["autoExtract"] as? Bool ?? false
                            state.switchWorkspace(to: .coding)
                            await state.importListing(url: URL(fileURLWithPath: path), openMapperIfNeeded: openMapper, autoExtractDemo: autoExtract)
                            if autoExtract && state.coding.session != nil {
                                await state.runBatchSuggestions()
                            }
                            try? await Task.sleep(for: .milliseconds(600))
                        }
                        logState(label)
                    case "check_first_rows":
                        let n = step["count"] as? Int ?? 3
                        state.coding.selectedRowIDs = Set(state.coding.pagedRows.prefix(n).map(\.id))
                        try? await Task.sleep(for: .milliseconds(350))
                        logState(label)
                    case "select_coding_row":
                        let contains = step["contains"] as? String ?? ""
                        if let m = state.coding.pagedRows.first(where: { $0.rawTerm.contains(contains) }) {
                            state.coding.selectedTermID = m.id
                            state.syncCodingInspector()
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                        logState(label)
                    case "open_recode":
                        if let m = state.coding.selectedModel {
                            state.coding.recodeTarget = RecodeTarget(
                                termID: m.id,
                                rawTerm: m.rawTerm,
                                codingType: m.codingType,
                                decision: m.decision,
                                suggestion: m.suggestion
                            )
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "open_batch_note":
                        state.coding.showBatchNoteSheet = true
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "set_coding_filter":
                        if let rawStatus = step["status"] as? String,
                           let status = CodingStatusFilter(rawValue: rawStatus) {
                            state.coding.statusFilter = status
                        }
                        if let rawRisk = step["risk"] as? String,
                           let risk = CodingRiskFilter(rawValue: rawRisk) {
                            state.coding.riskFilter = risk
                        }
                        if let q = step["search"] as? String {
                            state.coding.tableSearch = q
                        }
                        state.coding.currentPage = 0
                        await state.coding.loadCurrentPage(language: state.language)
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 400))
                        logState(label)
                    case "compare_baseline":
                        if let path = step["path"] as? String {
                            do {
                                _ = try await state.compareBaseline(url: URL(fileURLWithPath: path))
                            } catch {
                                state.coding.diagnosticBanner = (title: "导入上轮基线失败", detail: error.localizedDescription, severity: .p1)
                            }
                            try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 500))
                        }
                        logState(label)
                    case "set_diff_filter":
                        if let raw = step["filter"] as? String,
                           let filter = DiffFilter(rawValue: raw) {
                            await state.coding.setDiffFilter(filter, language: state.language)
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 400))
                        logState(label)
                    case "apply_inherited":
                        let termIDs = step["termIDs"] as? [String]
                        do {
                            let count = try await state.applyInheritedDecisions(termIDs: termIDs)
                            state.showToast("已沿用 \(count) 条上轮签核编码，已自动跳过变更与词典冲突项", severity: count > 0 ? .ok : .p2, duration: 3.2)
                        } catch {
                            state.coding.diagnosticBanner = (title: "沿用上轮签核失败", detail: error.localizedDescription, severity: .p1)
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 500))
                        logState(label)
                    case "clear_baseline":
                        state.clearBaselineComparison()
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 350))
                        logState(label)
                    case "open_export_summary":
                        state.coding.showExportSummarySheet = true
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "resize_window":
                        if let w = step["width"] as? Double, let h = step["height"] as? Double {
                            var frame = window.frame
                            frame.size = NSSize(width: w, height: h)
                            window.setFrame(frame, display: true)
                            self.centerTrafficLights(in: window)
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 500))
                        logState(label)
                    case "open_external_url":
                        if let paths = step["paths"] as? [String], !paths.isEmpty {
                            state.enqueueOrOpenExternalURLs(paths.map { URL(fileURLWithPath: $0) })
                        } else if let path = step["path"] as? String {
                            state.enqueueOrOpenExternalURLs([URL(fileURLWithPath: path)])
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "check_window_size":
                        print("VERIFY_WINDOW_SIZE width=\(Int(window.frame.width)) height=\(Int(window.frame.height))")
                        fflush(stdout)
                    case "paginate_browse":
                        if let reader = state.activeReader,
                           let parent = state.browse.showingLLTSiblingsParentPT ?? state.browse.breadcrumb.last {
                            let dir = step["dir"] as? String ?? "next"
                            let size = state.browse.pageSize
                            let nextOffset = dir == "prev" ? max(0, state.browse.gridOffset - size) : (state.browse.gridOffset + size)
                            let preserve = state.browse.showingLLTSiblingsParentPT != nil
                            state.browse.loadGridPage(parent: parent, offset: nextOffset, reader: reader, preservingSiblingContext: preserve)
                            try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        }
                        logState(label)
                    case "set_sheet":
                        let name = step["sheet"] as? String ?? ""
                        if name == "settings" {
                            let sec = (step["section"] as? String).flatMap(SettingsSectionTab.init(rawValue:))
                            state.openRootSheet(.settings, settingsSection: sec)
                        } else if name == "command_palette" {
                            state.openRootSheet(.commandPalette)
                        } else if name == "bin" {
                            state.openRootSheet(.binAndHistory, binTab: .bin)
                        } else if name == "history" {
                            state.openRootSheet(.binAndHistory, binTab: .history)
                        } else if name == "close_all" {
                            state.closeAllSheets()
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "select_smq":
                        if let reader = state.activeReader {
                            if let codeNum = step["code"] as? NSNumber {
                                state.navigate(to: .smq(codeNum.uint32Value), from: .searchSMQ)
                            } else if step["preferChildSMQ"] as? Bool == true {
                                let allSMQs = reader.searchSMQRanked("", includeNonCurrent: false).map(\.smq)
                                if let parent = allSMQs.first(where: { smq in
                                    reader.smqMembers(code: smq.code, offset: 0, limit: 20, scope: 0, category: nil, includeNonCurrent: false).total > 0
                                }) {
                                    state.navigate(to: .smq(parent.code), from: .searchSMQ)
                                }
                            }
                            try? await Task.sleep(for: .milliseconds(700))
                        }
                        logState(label)
                    case "set_smq_query":
                        state.browse.smqQuery = step["query"] as? String ?? ""
                        if let reader = state.activeReader {
                            state.browse.reloadSMQList(reader: reader) { _ in
                                if state.activeTab == .search && state.lookupSubTab == .smq {
                                    state.syncInspectorForActiveWorkspace()
                                }
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(450))
                        logState(label)
                    case "inspect_smq_from_current":
                        if case .term(let t)? = state.inspectorSelection, let reader = state.activeReader {
                            if let s = reader.smqMembershipSummaries(for: t, includeNonCurrent: false).first {
                                state.navigate(to: .smq(s.smq.code), from: .inspectorSMQ)
                                try? await Task.sleep(for: .milliseconds(700))
                            }
                        }
                        logState(label)
                    case "navigate_back":
                        state.navigateBack()
                        try? await Task.sleep(for: .milliseconds(600))
                        logState(label)
                    case "click_secondary_soc_node":
                        if case .term(let t)? = state.inspectorSelection, let reader = state.activeReader {
                            let paths = reader.pathsPage(for: t, offset: 0, limit: 10).items
                            if let sec = paths.first(where: { !$0.isPrimary }) ?? paths.first {
                                print("VERIFY_SECONDARY_SOC found primary=\(paths.contains(where: \.isPrimary)) pickedIsPrimary=\(sec.isPrimary) soc=\(sec.soc.codeText) \(sec.soc.zh) hlt=\(sec.hlt.codeText) \(sec.hlt.zh)")
                                fflush(stdout)
                                state.navigate(to: .term(sec.hlt, preferredPath: sec), from: .inspectorPath)
                                try? await Task.sleep(for: .milliseconds(900))
                            }
                        }
                        logState(label)
                    case "activate_window":
                        NSApp.activate(ignoringOtherApps: true)
                        window.makeKeyAndOrderFront(nil)
                        @MainActor
                        func firstTable(in v: NSView?) -> NSTableView? {
                            guard let v else { return nil }
                            if let tv = v as? NSTableView { return tv }
                            for sub in v.subviews {
                                if let found = firstTable(in: sub) { return found }
                            }
                            return nil
                        }
                        if let tv = firstTable(in: window.contentView) {
                            window.makeFirstResponder(tv)
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 400))
                        logState(label)
                    case "capture_rect":
                        let outPath = step["path"] as? String ?? ""
                        if !outPath.isEmpty {
                            let url = URL(fileURLWithPath: outPath)
                            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                            let screenH = NSScreen.screens.first?.frame.height ?? 1080
                            let f = window.frame
                            let cgY = max(0, screenH - f.maxY)
                            let rectArg = "\(Int(f.minX)),\(Int(cgY)),\(Int(f.width)),\(Int(f.height))"
                            let proc = Process()
                            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                            proc.arguments = ["-x", "-R", rectArg, outPath]
                            try? proc.run()
                            proc.waitUntilExit()
                            print("VERIFY_CAPTURE_RECT status=\(proc.terminationStatus) rect=\(rectArg) path=\(outPath)")
                            fflush(stdout)
                        }
                    case "popup_audit_menu":
                        let outPath = step["path"] as? String ?? ""
                        @MainActor
                        func findAuditTable(in v: NSView?) -> AuditTableRepresentable.AuditNSTableView? {
                            guard let v else { return nil }
                            if let tv = v as? AuditTableRepresentable.AuditNSTableView { return tv }
                            for sub in v.subviews {
                                if let found = findAuditTable(in: sub) { return found }
                            }
                            return nil
                        }
                        if let tv = findAuditTable(in: window.contentView),
                           let coord = tv.coordinator,
                           !coord.rows.isEmpty {
                            let targetRow = max(0, min(tv.selectedRow, coord.rows.count - 1))
                            tv.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
                            let item = coord.rows[targetRow]
                            let res = coord.resolutions[item.id]
                            let menu = coord.buildContextMenu(for: item, resolution: res)
                            let rowRect = tv.rect(ofRow: targetRow)
                            let pt = NSPoint(x: min(rowRect.midX, rowRect.minX + 260), y: rowRect.midY)
                            let screenH = NSScreen.screens.first?.frame.height ?? 1080
                            let f = window.frame
                            let cgY = max(0, screenH - f.maxY)
                            let rectArg = "\(Int(f.minX)),\(Int(cgY)),\(Int(f.width)),\(Int(f.height))"
                            if !outPath.isEmpty {
                                let url = URL(fileURLWithPath: outPath)
                                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.35) {
                                    let proc = Process()
                                    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                                    proc.arguments = ["-x", "-R", rectArg, outPath]
                                    try? proc.run()
                                    proc.waitUntilExit()
                                    print("VERIFY_POPUP_MENU_CAPTURE status=\(proc.terminationStatus) path=\(outPath)")
                                    fflush(stdout)
                                }
                            }
                            let cancelTimer = Timer(timeInterval: 0.70, target: menu, selector: #selector(NSMenu.cancelTracking), userInfo: nil, repeats: false)
                            RunLoop.main.add(cancelTimer, forMode: .common)
                            menu.popUp(positioning: nil, at: pt, in: tv)
                            cancelTimer.invalidate()
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                        logState(label)
                    case "trigger_export_completion":
                        if let dir = step["dir"] as? String {
                            let targetURL = URL(fileURLWithPath: dir)
                            try? FileManager.default.removeItem(at: targetURL)
                            if let receipt = try? await state.exportAndContinue(kind: .coding, to: targetURL) {
                                NotificationCenter.default.post(
                                    name: Notification.Name("MedDRAVerifyShowExportReceipt"),
                                    object: receipt
                                )
                                try? await Task.sleep(for: .milliseconds(700))
                            }
                        }
                        logState(label)
                    case "set_ai_endpoint":
                        if let raw = step["endpoint"] as? String, let ep = EndpointID(rawValue: raw) {
                            state.endpointID = ep
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 350))
                        logState(label)
                    case "trigger_ai_probe":
                        NotificationCenter.default.post(name: Notification.Name("MedDRAVerifyRunAIProbe"), object: nil)
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 3500))
                        logState(label)
                    case "trigger_ai_catalog_refresh":
                        NotificationCenter.default.post(name: Notification.Name("MedDRAVerifyRefreshAICatalog"), object: nil)
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 2500))
                        logState(label)
                    case "seed_demo_catalog_probe":
                        let demoProbe = DisplayModelCatalog(
                            models: ["qwen", "deepseek", "lingsante", "deepseek-x", "glm", "glm:fast", "inkling"],
                            status: [
                                "qwen": .resident,
                                "deepseek": .resident,
                                "lingsante": .onDemandWake,
                                "deepseek-x": .onDemandSwitch,
                                "glm": .onDemandSwitch,
                                "glm:fast": .onDemandSwitch,
                                "inkling": .onDemandSwitch
                            ],
                            elapsedMS: 66
                        )
                        NotificationCenter.default.post(name: Notification.Name("MedDRAVerifySeedCatalogProbe"), object: demoProbe)
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 400))
                        logState(label)
                    case "set_coding_sheet":
                        if let name = step["sheet"] as? String {
                            state.coding.selectedSheetName = name
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 450))
                        logState(label)
                    case "set_coding_unique_mode":
                        let unique = step["unique"] as? Bool ?? false
                        state.coding.showUniqueTerms = unique
                        if unique { state.coding.uniqueSheetScope = nil }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 450))
                        logState(label)
                    case "select_coding_sheet_row":
                        if let sheet = state.coding.selectedTable {
                            let targetRowNum = step["row"] as? Int ?? sheet.rows.first?.originalRowNumber ?? 2
                            state.coding.selectedOriginalRowBySheet[sheet.sheetName] = targetRowNum
                            if let tid = sheet.rows.first(where: { $0.originalRowNumber == targetRowNum })?.coding?.id {
                                state.coding.selectedTermID = tid
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 400))
                        logState(label)
                    case "apply_demo_row_exception":
                        if let sheet = state.coding.selectedTable,
                           let target = sheet.rows.first(where: { ($0.coding?.rawTerm.contains(step["contains"] as? String ?? "头痛") ?? false) }),
                           let tid = target.coding?.id {
                            let code = (step["llt"] as? NSNumber)?.uint32Value ?? 10_019_211
                            try? await state.applyRowDecision(
                                termID: tid,
                                input: DecisionInput(state: .modified, lltCode: code, note: "合成示例单行特例"),
                                scope: .singleRow(sheetName: sheet.sheetName, originalRowNumber: target.originalRowNumber)
                            )
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 500))
                        logState(label)
                    case "apply_coding_col_filter":
                        if let sheet = state.coding.selectedTable,
                           let colKey = step["columnKey"] as? String {
                            let vals = Set(step["values"] as? [String] ?? [])
                            state.coding.setFilter(vals.isEmpty ? nil : ColumnFilterSpec(columnKey: colKey, selectedValues: vals), forColumn: colKey, in: sheet.sheetName)
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 500))
                        logState(label)
                    case "open_col_filter_popover":
                        if let colKey = step["columnKey"] as? String {
                            state.coding.pendingFilterPopoverColumnKey = colKey
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 650))
                        logState(label)
                    case "open_clinical_excel_sheet":
                        state.coding.clinicalExcelExportReceipt = nil
                        state.coding.showClinicalExcelExportSheet = true
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "setup_v25_demo_project":
                        if let reader = state.activeReader,
                           let identity = state.activeIdentity,
                           let engine = state.searchEngine {
                            func findLLT(_ q: String, fallback: Int = 0) -> MedDRATerm? {
                                var opts = SearchOptions()
                                opts.levels = [.llt]
                                opts.includeNonCurrent = false
                                opts.limit = 10
                                let hits = engine.search(q, options: opts).hits.map(\.term).filter { $0.level == .llt && $0.current }
                                guard !hits.isEmpty else { return nil }
                                return hits[min(fallback, hits.count - 1)]
                            }
                            let p1 = StudyProject(
                                studyCode: "SYN-2026-01",
                                name: "合成临床研究项目",
                                dictionary: identity,
                                indication: "特应性皮炎",
                                phaseNotes: "III期 · 多中心双盲",
                                codingPolicy: "脱敏合成演示项目，按方案统一口径执行"
                            )
                            let p2 = StudyProject(
                                studyCode: "SYN-2026-02",
                                name: "二期探索示例",
                                dictionary: identity,
                                indication: "慢性荨麻疹",
                                phaseNotes: "II期"
                            )
                            if let saved1 = try? await state.saveProject(p1) {
                                _ = try? await state.saveProject(p2)
                                try? await state.selectProject(saved1)

                                let demoDir = URL(fileURLWithPath: NSTemporaryDirectory())
                                    .appendingPathComponent("meddra-v25-demo-\(UUID().uuidString)")
                                try? FileManager.default.createDirectory(at: demoDir, withIntermediateDirectories: true)

                                let c1Lines = [
                                    "受试者编号(SUBJID),访视(VISIT),不良事件名称(AETERM),严重程度(AESEV),转归(AEOUT)",
                                    "S001,V2,头痛,轻度,痊愈",
                                    "S002,V2,恶心呕吐,中度,好转",
                                    "S003,V3,血小板升高,轻度,持续",
                                    "S004,V3,皮疹,轻度,痊愈",
                                    "S005,V4,高血压,中度,持续",
                                    "S006,V4,咳嗽,轻度,痊愈",
                                    "S007,V5,发热,中度,好转",
                                    "S008,V5,头晕,轻度,痊愈",
                                    "S009,V6,ALT轻度升高,轻度,持续",
                                    "S010,V6,乏力,轻度,痊愈"
                                ]
                                let csv1 = demoDir.appendingPathComponent("SYN-2026-01-Cut1-Coding.csv")
                                try? c1Lines.joined(separator: "\n").write(to: csv1, atomically: true, encoding: .utf8)
                                if let doc1 = try? ListingParser.parse(url: csv1) {
                                    let d1 = ISO8601DateFormatter().date(from: "2026-03-15T00:00:00Z") ?? Date().addingTimeInterval(-86400 * 17)
                                    try? await state.importWorkbench(doc1, mode: .coding, cutDate: d1, label: "2026-03-15 初次切库")
                                    try? await state.saveActiveBatch()
                                }

                                let h1 = findLLT("头痛", fallback: 0)
                                let h2 = findLLT("紧张性头痛", fallback: 0) ?? findLLT("头痛", fallback: 1) ?? h1
                                let r1 = findLLT("皮疹", fallback: 0)
                                let r2 = findLLT("过敏性皮炎", fallback: 0) ?? findLLT("皮疹", fallback: 1) ?? r1
                                let u1 = findLLT("荨麻疹", fallback: 0) ?? r1
                                let f1 = findLLT("发热", fallback: 0)
                                let k1 = findLLT("咳嗽", fallback: 0)
                                let alt1 = findLLT("丙氨酸氨基转移酶升高", fallback: 0) ?? findLLT("ALT升高", fallback: 0)
                                let dizzy1 = findLLT("头晕", fallback: 0)

                                func ptPair(_ t: MedDRATerm?) -> (String, String, String, String) {
                                    guard let t else { return ("", "", "", "") }
                                    let pt = reader.term(code: t.parentPT, level: .pt)
                                    return (t.codeText, t.zh, pt?.codeText ?? "", pt?.zh ?? "")
                                }
                                let th1 = ptPair(h1), th2 = ptPair(h2), tr1 = ptPair(r1), tf1 = ptPair(f1), tk1 = ptPair(k1), ta1 = ptPair(alt1), td1 = ptPair(dizzy1)
                                let c2Lines = [
                                    "受试者编号(SUBJID),访视(VISIT),不良事件名称(AETERM),LLT编码(LLTCODE),LLT名称(LLTTERM),PT编码(PTCODE),PT名称(PTTERM)",
                                    "S001,V2,头痛,\(th1.0),\(th1.1),\(th1.2),\(th1.3)",
                                    "S002,V2,头痛,\(th2.0),\(th2.1),\(th2.2),\(th2.3)",
                                    "S003,V3,皮疹,\(tr1.0),\(tr1.1),\(tr1.2),\(tr1.3)",
                                    "S004,V3,荨麻疹,\(tr1.0),\(tr1.1),\(tr1.2),\(tr1.3)",
                                    "S005,V4,发热,\(tf1.0),\(tf1.1),\(tf1.2),\(tf1.3)",
                                    "S006,V4,咳嗽,\(tk1.0),\(tk1.1),\(tk1.2),\(tk1.3)",
                                    "S007,V5,ALT轻度升高,\(ta1.0),\(ta1.1),\(ta1.2),\(ta1.3)",
                                    "S008,V5,头晕,\(td1.0),\(td1.1),\(td1.2),\(td1.3)",
                                    "S009,V6,胸闷,99999999,无效测试编码,\(td1.2),\(td1.3)",
                                    "S010,V6,乏力,\(ptPair(findLLT("乏力")).0),\(ptPair(findLLT("乏力")).1),\(ptPair(findLLT("乏力")).2),\(ptPair(findLLT("乏力")).3)"
                                ]
                                let csv2 = demoDir.appendingPathComponent("SYN-2026-01-Cut2-Review.csv")
                                try? c2Lines.joined(separator: "\n").write(to: csv2, atomically: true, encoding: .utf8)
                                if let doc2 = try? ListingParser.parse(url: csv2) {
                                    let d2 = ISO8601DateFormatter().date(from: "2026-04-01T00:00:00Z") ?? Date()
                                    try? await state.importWorkbench(doc2, mode: .review, cutDate: d2, label: "2026-04-01 期中审核切库")
                                    if let token = state.coding.revisionToken,
                                       let queryTarget = state.coding.sheetTables.flatMap({ $0.rows }).compactMap(\.submitted).first(where: { $0.rawTerm == "胸闷" }) {
                                        try? await state.applyReview(ids: [queryTarget.id], lltCode: nil, note: "请核实原始病历中胸闷伴随症状", expected: token)
                                    }
                                    try? await state.saveActiveBatch()
                                }

                                if let gTerm = r1 {
                                    _ = try? await state.globalDecisionStore.save(
                                        domain: .ae,
                                        rawTerm: "皮疹",
                                        lltCode: gTerm.code,
                                        rationale: "全局通用皮肤不良事件标准口径",
                                        reader: reader
                                    )
                                }
                                if let pTerm = r2, let pStore = state.projectDecisionStore {
                                    _ = try? await pStore.save(
                                        domain: .ae,
                                        rawTerm: "皮疹",
                                        lltCode: pTerm.code,
                                        rationale: "本项目特应性皮炎方案统一归类口径",
                                        reader: reader
                                    )
                                    if let altTerm = alt1 {
                                        _ = try? await pStore.save(
                                            domain: .ae,
                                            rawTerm: "ALT轻度升高",
                                            lltCode: altTerm.code,
                                            rationale: "本项目肝酶轻度升高统一映射",
                                            reader: reader
                                        )
                                    }
                                }
                                if let u = u1, u.code != r1?.code {
                                    _ = try? await state.globalDecisionStore.save(
                                        domain: .ae,
                                        rawTerm: "荨麻疹",
                                        lltCode: u.code,
                                        rationale: "全局通用荨麻疹映射",
                                        reader: reader
                                    )
                                }
                                state.notifyDecisionStoreChanged()
                                state.showingProjectOverview = true
                                state.projectOverviewTab = .batches
                                state.activeTab = .coding
                            }
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "show_project_overview":
                        state.activeTab = .coding
                        state.showingProjectOverview = true
                        if let raw = step["tab"] as? String, let t = ProjectOverviewTab(rawValue: raw) {
                            state.projectOverviewTab = t
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 450))
                        logState(label)
                    case "open_demo_batch":
                        let wantedMode = (step["mode"] as? String).flatMap(WorkbenchMode.init(rawValue:))
                        let labelPart = step["labelContains"] as? String
                        let matched = state.projectBatches.first { b in
                            if let wantedMode, b.mode != wantedMode { return false }
                            if let labelPart, !b.label.contains(labelPart) { return false }
                            return true
                        }
                        if let matched {
                            await state.switchToProjectBatch(matched)
                            state.showingProjectOverview = false
                            state.activeTab = .coding
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 600))
                        logState(label)
                    case "set_consistency_drawer":
                        state.coding.showConsistencyDrawer = step["open"] as? Bool ?? true
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 450))
                        logState(label)
                    case "open_new_project_sheet":
                        state.showNewProjectSheet = step["open"] as? Bool ?? true
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 550))
                        logState(label)
                    case "set_decision_scope":
                        state.activeTab = .decisions
                        if let s = step["scope"] as? String {
                            state.decisionLibraryScope = (s == "global") ? .global : .project
                        }
                        try? await Task.sleep(for: .milliseconds(step["waitMs"] as? Int ?? 500))
                        logState(label)
                    case "capture":
                        let outPath = step["path"] as? String ?? ""
                        let sheet = step["sheet"] as? Bool ?? false
                        if !outPath.isEmpty { capture(to: outPath, captureSheet: sheet) }
                    case "exit":
                        print("VERIFY_DONE")
                        fflush(stdout)
                        exit(0)
                    default:
                        break
                    }
                }
            }
        }

        func applyAppearance(to window: NSWindow) {
            let appearance = MainActor.assumeIsolated { appState.appearance }
            let target: NSAppearance?
            switch appearance {
            case .system: target = nil
            case .light: target = NSAppearance(named: .aqua)
            case .dark: target = NSAppearance(named: .darkAqua)
            }
            if window.appearance?.name != target?.name {
                window.appearance = target
            }
            if NSApp.appearance?.name != target?.name {
                NSApp.appearance = target
            }
            centerTrafficLights(in: window)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.centerTrafficLights(in: window)
            }
        }

        private func installKeyMonitor() {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        private func hasActiveMarkedText() -> Bool {
            guard let responder = NSApp.keyWindow?.firstResponder else { return false }
            if let client = responder as? NSTextInputClient, client.hasMarkedText() {
                return true
            }
            if let tv = responder as? NSTextView, tv.hasMarkedText() {
                return true
            }
            return false
        }

        private func hasActiveTextSelection() -> Bool {
            guard let responder = NSApp.keyWindow?.firstResponder else { return false }
            if let tv = responder as? NSTextView {
                return tv.selectedRange().length > 0
            }
            if let client = responder as? NSTextInputClient {
                let range = client.selectedRange()
                return range.location != NSNotFound && range.length > 0
            }
            // Non-text SwiftUI selection (.textSelection(.enabled)) validated accurately via responder chain.
            let copySel = NSSelectorFromString("copy:")
            if let target = NSApp.target(forAction: copySel), !(responder is NSTextField) {
                let dummy = NSMenuItem(title: "Copy", action: copySel, keyEquivalent: "c")
                if let validator = target as? NSMenuItemValidation {
                    return validator.validateMenuItem(dummy)
                }
                if let validator = target as? NSUserInterfaceValidations {
                    return validator.validateUserInterfaceItem(dummy)
                }
            }
            return false
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            // P0 Chinese IME safety: never swallow keys while composing pinyin/candidates.
            if hasActiveMarkedText() {
                return event
            }

            let flags = event.modifierFlags.intersection([.command, .control, .option])
            let isEditingText = (NSApp.keyWindow?.firstResponder is NSTextView) || (NSApp.keyWindow?.firstResponder is NSTextField)

            // Esc closes top overlay first; otherwise clears non-empty clinical search query.
            if event.keyCode == 53 {
                let handled = MainActor.assumeIsolated { () -> Bool in
                    if appState.activeRootSheet != nil { appState.activeRootSheet = nil; return true }
                    if appState.coding.recodeTarget != nil { appState.coding.recodeTarget = nil; return true }
                    if appState.quickRecodeTarget != nil { appState.quickRecodeTarget = nil; return true }
                    if appState.auditRecodeTarget != nil { appState.auditRecodeTarget = nil; return true }
                    if appState.pendingGlobalConflict != nil { appState.pendingGlobalConflict = nil; return true }
                    if appState.showNewProjectSheet { appState.showNewProjectSheet = false; return true }
                    if appState.editingProject != nil { appState.editingProject = nil; return true }
                    if appState.showArchiveTempBatchSheet { appState.showArchiveTempBatchSheet = false; return true }
                    if appState.coding.showBatchAcceptSheet { appState.coding.showBatchAcceptSheet = false; return true }
                    if appState.coding.showBatchNoteSheet { appState.coding.showBatchNoteSheet = false; return true }
                    if appState.coding.showExportSummarySheet { appState.coding.showExportSummarySheet = false; return true }
                    if appState.coding.showTermMatchInheritSheet { appState.coding.showTermMatchInheritSheet = false; return true }
                    if appState.coding.showColumnMapper { appState.coding.cancelColumnMapper(); return true }
                    if appState.coding.draftMismatch != nil { appState.coding.draftMismatch = nil; return true }
                    if appState.activeTab == .coding, appState.coding.showConsistencyDrawer {
                        withAnimation(.easeOut(duration: 0.16)) { appState.coding.showConsistencyDrawer = false }
                        return true
                    }
                    if appState.activeTab == .coding, appState.coding.showEmbeddedInspector {
                        withAnimation(.easeOut(duration: 0.14)) { appState.coding.showEmbeddedInspector = false }
                        appState.coding.inspectorOwnerTermID = nil
                        appState.coding.cancelDetail()
                        return true
                    }
                    if appState.activeTab == .audit, appState.auditSelectedRowID != nil {
                        appState.auditSelectedRowID = nil
                        return true
                    }
                    if appState.activeTab == .search, appState.lookupSubTab == .search, appState.search.mode == .clinical, !appState.search.query.isEmpty {
                        appState.clearClinicalSearch()
                        return true
                    }
                    return false
                }
                return handled ? nil : event
            }

            // Cmd+C: let native copy win whenever text is selected or inside a modal sheet;
            // otherwise copy active 8-digit MedDRA code even when search field is focused with empty selection.
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
                let inSheet = (NSApp.keyWindow?.isSheet == true) || MainActor.assumeIsolated { appState.hasAnyOverlayOpen }
                if inSheet || hasActiveTextSelection() {
                    return event
                }
                MainActor.assumeIsolated { appState.copyActiveCode() }
                return nil
            }

            // ArrowDown/Up walks clinical results ONLY when the main clinical search field itself is focused.
            if flags.isEmpty && (event.keyCode == 125 || event.keyCode == 126) {
                let canStepSearchFromInput = MainActor.assumeIsolated {
                    appState.activeTab == .search &&
                    appState.search.mode == .clinical &&
                    appState.search.isClinicalSearchFocused &&
                    !appState.hasAnyOverlayOpen &&
                    !appState.search.displayedTerms.isEmpty
                }
                if isEditingText && canStepSearchFromInput {
                    let delta = event.keyCode == 125 ? 1 : -1
                    MainActor.assumeIsolated { appState.moveSelection(delta: delta) }
                    return nil
                }
            }

            // Plain keys only when not typing in a text field and no modal overlay open
            guard flags.isEmpty, !isEditingText else { return event }
            let hasOverlay = MainActor.assumeIsolated { appState.hasAnyOverlayOpen }
            guard !hasOverlay else { return event }

            switch event.keyCode {
            case 126: // Up Arrow
                MainActor.assumeIsolated { appState.moveSelection(delta: -1) }
                return nil
            case 125: // Down Arrow
                MainActor.assumeIsolated { appState.moveSelection(delta: 1) }
                return nil
            case 124: // Right Arrow (expand/enter in Browse tree)
                let inBrowseTree = MainActor.assumeIsolated { appState.activeTab == .search && appState.lookupSubTab == .tree }
                if inBrowseTree {
                    MainActor.assumeIsolated { appState.handleBrowseArrowHorizontal(expand: true) }
                    return nil
                }
            case 123: // Left Arrow (collapse/parent in Browse tree)
                let inBrowseTree = MainActor.assumeIsolated { appState.activeTab == .search && appState.lookupSubTab == .tree }
                if inBrowseTree {
                    MainActor.assumeIsolated { appState.handleBrowseArrowHorizontal(expand: false) }
                    return nil
                }
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers, chars.count == 1 else { return event }
            switch chars.lowercased() {
            case "/":
                MainActor.assumeIsolated {
                    appState.switchWorkspace(to: .search)
                    appState.setLookupSubTab(.search)
                    appState.focusSearchToken += 1
                }
                return nil
            case "j":
                MainActor.assumeIsolated { appState.moveSelection(delta: 1) }
                return nil
            case "k":
                MainActor.assumeIsolated { appState.moveSelection(delta: -1) }
                return nil
            case "a", "e", "r", "u", "d", "o":
                let inCoding = MainActor.assumeIsolated { appState.activeTab == .coding && appState.coding.selectedModel != nil }
                if inCoding {
                    MainActor.assumeIsolated { appState.handleCodingShortcut(chars) }
                    return nil
                }
            default:
                break
            }
            return event
        }

        private static func parseWindowSize() -> NSSize {
            if let raw = ProcessInfo.processInfo.environment["MEDDRA_WINDOW_SIZE"] {
                let parts = raw.lowercased().split(separator: "x").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                if parts.count == 2, parts[0] >= 1080, parts[1] >= 680 {
                    return NSSize(width: parts[0], height: parts[1])
                }
            }
            return NSSize(width: 1380, height: 860)
        }
    }
}
