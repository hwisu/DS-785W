import AppKit
import DS785WCore
import Foundation

/// App-layer desktop bridge that injects `AppKit` capabilities (`NSWorkspace`, `NSRunningApplication`,
/// `NSApplication` lifecycle, and Dock activation policy) into headless `DS785WCore` / `ScannerDriverKit`.
@MainActor
final class AppKitHostBridge {
    static let shared = AppKitHostBridge()

    private var installedController: ObjectIdentifier?
    private var observers: [NSObjectProtocol] = []
    private var hideDockWhenClosed: Bool = false

    private init() {}

    func install(into controller: DS785WController, hideDockWhenClosed: Bool) {
        self.hideDockWhenClosed = hideDockWhenClosed
        let id = ObjectIdentifier(controller)
        guard installedController != id else { return }
        installedController = id

        controller.configureHostEnvironment(
            HostEnvironmentHooks(
                runningProcessIDsForBundleID: { bundleID in
                    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier)
                },
                revealFilesInDesktop: { urls in
                    guard !urls.isEmpty else { return }
                    DispatchQueue.main.async {
                        NSWorkspace.shared.activateFileViewerSelecting(urls)
                    }
                }
            )
        )

        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak controller] _ in
                controller?.notifyHostDidResignActive()
            }
        )
        observers.append(
            nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak controller] _ in
                controller?.notifyHostWillTerminate()
            }
        )
        observers.append(
            nc.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
                Task { @MainActor in
                    self?.handleWindowClosed(note.object as? NSWindow)
                }
            }
        )
    }

    func updateHideDockWhenClosed(_ hide: Bool) {
        hideDockWhenClosed = hide
        guard let app = NSApp else { return }
        if !hide {
            if app.activationPolicy() != .regular {
                app.setActivationPolicy(.regular)
            }
        } else {
            let hasVisibleMain = app.windows.contains { $0.isVisible && $0.canBecomeMain }
            if !hasVisibleMain {
                app.setActivationPolicy(.accessory)
            }
        }
    }

    func activateAndShowMainWindow() {
        guard let app = NSApp else { return }
        if app.activationPolicy() != .regular {
            app.setActivationPolicy(.regular)
        }
        if let main = app.windows.first(where: { $0.canBecomeMain }) {
            main.makeKeyAndOrderFront(nil)
        }
        app.activate(ignoringOtherApps: true)
    }

    private func handleWindowClosed(_ closingWindow: NSWindow?) {
        guard hideDockWhenClosed, let app = NSApp else { return }
        let remainingVisible = app.windows.contains { win in
            win !== closingWindow && win.isVisible && win.canBecomeMain
        }
        if !remainingVisible {
            app.setActivationPolicy(.accessory)
        }
    }
}
