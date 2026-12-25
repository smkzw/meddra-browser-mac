import AppKit
import MedDRACore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var pendingFiles = [String]()
    weak var appState: AppState? {
        didSet {
            guard let appState else { return }
            for file in pendingFiles { appState.handleDroppedFile(url: URL(fileURLWithPath: file)) }
            pendingFiles.removeAll()
        }
    }
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        if let appState {
            for file in filenames { appState.handleDroppedFile(url: URL(fileURLWithPath: file)) }
        } else { pendingFiles += filenames }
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
        guard let state = appState, MainActor.assumeIsolated({ state.coding.hasUnsavedHumanEdits }) else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "仍有未保存的批量编码人工修改"
        alert.informativeText = "关闭应用将丢失当前会话的人工审阅决定。建议先导出正式编码清单或保存 .meddra-draft.json 草稿包。"
        alert.addButton(withTitle: "返回保存")
        alert.addButton(withTitle: "直接退出")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

final class MainWindowDelegate: NSObject, NSWindowDelegate {
    weak var appState: AppState?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let state = appState, MainActor.assumeIsolated({ state.coding.hasUnsavedHumanEdits }) else {
            return true
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "关闭窗口前请确认编码决定"
        alert.informativeText = "当前批量编码会话包含尚未导出或保存草稿的人工修改，直接关闭后不会自动保留。"
        alert.addButton(withTitle: "返回继续")
        alert.addButton(withTitle: "放弃修改并关闭")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        MainWindowDelegate.alignTrafficLights(in: window)
    }

    static func alignTrafficLights(in window: NSWindow) {
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let targetMidY = AppPalette.toolbarHeight * 0.5
        for type in buttons {
            guard let btn = window.standardWindowButton(type), let parent = btn.superview else { continue }
            var frame = btn.frame
            let windowPoint = NSPoint(x: frame.midX, y: window.frame.height - targetMidY)
            let localMidY = parent.convert(windowPoint, from: nil).y
            frame.origin.y = round(localMidY - frame.height * 0.5)
            btn.setFrameOrigin(frame.origin)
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

        init(appState: AppState) {
            self.appState = appState
            self.delegate.appState = appState
        }

        deinit {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
        }

        func attach(to window: NSWindow) {
            guard configuredWindow !== window else {
                applyAppearance(to: window)
                return
            }
            configuredWindow = window
            window.delegate = delegate
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = false
            window.minSize = NSSize(width: 1080, height: 680)
            window.toolbarStyle = .unifiedCompact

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
            MainWindowDelegate.alignTrafficLights(in: window)
            applyAppearance(to: window)
            installKeyMonitor()
        }

        func applyAppearance(to window: NSWindow) {
            let appearance = MainActor.assumeIsolated { appState.appearance }
            switch appearance {
            case .system:
                window.appearance = nil
                NSApp.appearance = nil
            case .light:
                let aq = NSAppearance(named: .aqua)
                window.appearance = aq
                NSApp.appearance = aq
            case .dark:
                let da = NSAppearance(named: .darkAqua)
                window.appearance = da
                NSApp.appearance = da
            }
        }

        private func installKeyMonitor() {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            let flags = event.modifierFlags.intersection([.command, .control, .option])
            let isEditingText = (NSApp.keyWindow?.firstResponder is NSTextView) || (NSApp.keyWindow?.firstResponder is NSTextField)

            // Esc closes top overlay first
            if event.keyCode == 53 {
                let handled = MainActor.assumeIsolated { () -> Bool in
                    if appState.showCommandPalette { appState.showCommandPalette = false; return true }
                    if appState.coding.recodeTarget != nil { appState.coding.recodeTarget = nil; return true }
                    if appState.coding.showBatchAcceptSheet { appState.coding.showBatchAcceptSheet = false; return true }
                    if appState.coding.showColumnMapper { appState.coding.showColumnMapper = false; return true }
                    if appState.coding.draftMismatch != nil { appState.coding.draftMismatch = nil; return true }
                    if appState.showBinAndHistory { appState.showBinAndHistory = false; return true }
                    if appState.showSettings { appState.showSettings = false; return true }
                    return false
                }
                return handled ? nil : event
            }

            // Cmd+C copies selected term 8-digit code when not selecting text in an editor
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
                if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.selectedRange().length > 0 {
                    return event
                }
                if !isEditingText {
                    MainActor.assumeIsolated { appState.copyActiveCode() }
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
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers, chars.count == 1 else { return event }
            switch chars.lowercased() {
            case "/":
                MainActor.assumeIsolated {
                    appState.activeTab = .search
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
                let inCoding = MainActor.assumeIsolated { appState.activeTab == .coding && appState.coding.selectedItem != nil }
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
