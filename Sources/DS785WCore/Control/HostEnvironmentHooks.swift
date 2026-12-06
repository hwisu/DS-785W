import DocumentScanPipeline
import Foundation
import ScannerDriverKit

/// Decouples headless `DS785WCore` workflow orchestration from `AppKit` / desktop GUI APIs.
/// Desktop apps (`DS785WStudio`) inject `NSWorkspace` & `NSRunningApplication` hooks;
/// CLI tools and background `LaunchAgent` daemons run with pure `Foundation` defaults.
public struct HostEnvironmentHooks: Sendable {
    /// Returns PIDs of running apps matching a macOS bundle identifier (used for Epson Monitor coexistence).
    public var runningProcessIDsForBundleID: @Sendable (String) -> [pid_t]
    /// Reveals completed scan files in the desktop file manager (e.g., Finder).
    public var revealFilesInDesktop: @Sendable ([URL]) -> Void

    public init(
        runningProcessIDsForBundleID: @escaping @Sendable (String) -> [pid_t],
        revealFilesInDesktop: @escaping @Sendable ([URL]) -> Void
    ) {
        self.runningProcessIDsForBundleID = runningProcessIDsForBundleID
        self.revealFilesInDesktop = revealFilesInDesktop
    }

    public static let defaultHeadless = HostEnvironmentHooks(
        runningProcessIDsForBundleID: { _ in [] },
        revealFilesInDesktop: { urls in
            guard let first = urls.first else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-R", first.path]
            try? proc.run()
        }
    )

    public static let noOp = HostEnvironmentHooks(
        runningProcessIDsForBundleID: { _ in [] },
        revealFilesInDesktop: { _ in }
    )
}

/// Manages a user-level macOS `LaunchAgent` (`~/Library/LaunchAgents/com.local.ds785w.agent.plist`)
/// so the scanner can listen for Push Scan buttons and Auto-Paper triggers in the background at login
/// without requiring a visible Studio window.
public enum LaunchAgentManager {
    public static let label = "com.local.ds785w.agent"
    public static let plistFileName = "\(label).plist"

    public static func defaultAgentsDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
    }

    public static func plistURL(in directory: URL? = nil) -> URL {
        (directory ?? defaultAgentsDirectory()).appendingPathComponent(plistFileName)
    }

    public static func isInstalled(in directory: URL? = nil) -> Bool {
        FileManager.default.fileExists(atPath: plistURL(in: directory).path)
    }

    public static func plistData(
        executablePath: String,
        arguments: [String] = ["watch", "--auto-scan"]
    ) throws -> Data {
        let payload: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executablePath] + arguments,
            "RunAtLoad": true,
            "KeepAlive": [
                "SuccessfulExit": false
            ],
            "ProcessType": "Background",
            "StandardOutPath": "/tmp/ds785w-agent.log",
            "StandardErrorPath": "/tmp/ds785w-agent.err"
        ]
        return try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
    }

    @discardableResult
    public static func install(
        executablePath: String,
        arguments: [String] = ["watch", "--auto-scan"],
        in directory: URL? = nil,
        loadWithLaunchctl: Bool = true
    ) throws -> URL {
        let dir = directory ?? defaultAgentsDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = plistURL(in: dir)
        let data = try plistData(executablePath: executablePath, arguments: arguments)
        try data.write(to: url, options: .atomic)
        if loadWithLaunchctl && directory == nil {
            runLaunchctl(["unload", url.path])
            runLaunchctl(["load", "-w", url.path])
        }
        return url
    }

    public static func uninstall(
        in directory: URL? = nil,
        unloadWithLaunchctl: Bool = true
    ) throws {
        let url = plistURL(in: directory)
        if unloadWithLaunchctl && directory == nil && FileManager.default.fileExists(atPath: url.path) {
            runLaunchctl(["unload", "-w", url.path])
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private static func runLaunchctl(_ args: [String]) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }
}
