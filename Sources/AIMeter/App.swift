import AppKit
import Combine
import SwiftUI

final class MeterWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = Store()
    var window: MeterWindow!
    var statusItem: NSStatusItem!
    private var iconUpdates: AnyCancellable?
    /// Top-right corner the window is held to, in screen coordinates.
    private var anchor: NSPoint?
    private var pinning = false
    private let padding: CGFloat = 12

    private func pinToAnchor() {
        guard let anchor else { return }
        let f = window.frame
        let origin = NSPoint(x: anchor.x - f.width, y: anchor.y - f.height)
        guard origin != f.origin else { return }
        pinning = true
        window.setFrameOrigin(origin)
        pinning = false
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let host = NSHostingController(rootView: MeterView().environmentObject(store))
        host.sizingOptions = .preferredContentSize

        window = MeterWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.contentViewController = host
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(b)?.isHidden = true
        }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.level = UserDefaults.standard.object(forKey: "pinned") as? Bool ?? true ? .floating : .normal
        window.isReleasedWhenClosed = false
        // Start in the top-right corner of the screen, inset by `padding`.
        if let v = NSScreen.main?.visibleFrame {
            anchor = NSPoint(x: v.maxX - padding, y: v.maxY - padding)
        }
        pinToAnchor()
        // Content height changes as cards load; macOS keeps the bottom edge fixed, so re-pin the top.
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pinToAnchor() }
        }
        // A drag moves the anchor, so the window stays where the user put it until quit.
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.pinning else { return }
                self.anchor = NSPoint(x: self.window.frame.maxX, y: self.window.frame.maxY)
            }
        }
        window.makeKeyAndOrderFront(nil)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuIcon.image(used: nil)
        statusItem.button?.setAccessibilityLabel("AI Meter")
        iconUpdates = store.$results.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            self.statusItem.button?.image = MenuIcon.image(used: self.store.highestUsed)
        }
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        store.start()
    }

    @objc func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(withTitle: "Refresh", action: #selector(refresh), keyEquivalent: "r").target = self
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Show"))
            for kind in ProviderKind.allCases {
                let installed = kind.isInstalled
                let item = NSMenuItem(title: installed ? kind.title : "\(kind.title) (not installed)",
                                      action: installed ? #selector(toggleProvider(_:)) : nil, keyEquivalent: "")
                item.target = self
                item.representedObject = kind.rawValue
                item.state = installed && store.isVisible(kind) ? .on : .off
                item.isEnabled = installed
                menu.addItem(item)
            }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit AI Meter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        // Hide when the window is on screen, otherwise bring it up. Not NSApp.isActive or
        // window.isKeyWindow: macOS does not activate this accessory app on a menu bar click
        // (the app in front stays in front), so a focus check never passes and the click never hides.
        // occlusionState still lets a click raise an unpinned window hidden behind other apps.
        if window.isVisible && window.occlusionState.contains(.visible) {
            window.orderOut(nil)
        } else {
            store.refresh()
            NSApp.activate()
            // An accessory app is not always made active, so bring the window up regardless.
            window.orderFrontRegardless()
            window.makeKey()
        }
    }

    @objc func refresh() { store.refresh() }

    @objc func toggleProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let kind = ProviderKind(rawValue: raw) else { return }
        store.setVisible(kind, !store.isVisible(kind))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--dump") { return dump() }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    /// Prints every provider's result to stdout, for checking data sources without the UI.
    static func dump() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            for kind in ProviderKind.installed {
                print("== \(kind.title)")
                switch await kind.fetch() {
                case .failure(let e): print("  error: \(e.localizedDescription)")
                case .success(let s):
                    for m in s.meters { print("  \(m.label): \(Int((m.used * 100).rounded()))% resets \(Fmt.until(m.resetsAt) ?? "-")") }
                    for st in s.stats { print("  \(st.label): \(st.value)") }
                    if let n = s.note { print("  note: \(n)") }
                }
            }
            done.signal()
        }
        done.wait()
    }
}
