import AppKit
import Foundation

@MainActor enum FlowflowAutoStart {
    static func registrationURL(for bundle: URL) -> URL? {
        guard bundle.isFileURL else { return nil }
        let app = bundle.standardizedFileURL.resolvingSymlinksInPath()
        // Foundation can return either spelling of macOS's /private aliases.
        let transientRoots = ["/Volumes", "/tmp", "/private/tmp", "/var/folders", "/private/var/folders"]
        let temporaryDirectory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        guard app.pathExtension == "app",
              !transientRoots.contains(where: { app.path.hasPrefix($0 + "/") }),
              !app.pathComponents.starts(with: temporaryDirectory.pathComponents) else { return nil }
        return app
    }

    static func install() {
        // Previews and disk images disappear after use. Preserve the installed job.
        guard let app = registrationURL(for: Bundle.main.bundleURL) else { return }
        let monitor = app.appendingPathComponent("Contents/MacOS/FlowflowMonitor")
        guard FileManager.default.isExecutableFile(atPath: monitor.path) else { return }
        let label = "local.flowflow.monitor"
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        let plist = folder.appendingPathComponent(label + ".plist")
        let payload: [String: Any] = ["Label": label, "ProgramArguments": [monitor.path, app.path],
                                      "RunAtLoad": true, "KeepAlive": true, "ProcessType": "Background"]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
            let domain = "gui/\(getuid())"
            func launchctl(_ arguments: [String]) -> Bool {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                task.arguments = arguments
                task.standardOutput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                guard (try? task.run()) != nil else { return false }
                task.waitUntilExit()
                return task.terminationStatus == 0
            }
            if let current = try? Data(contentsOf: plist),
               let existing = try? PropertyListSerialization.propertyList(from: current, format: nil) as? NSDictionary,
               existing.isEqual(to: payload) {
                if !launchctl(["print", domain + "/" + label]) {
                    _ = launchctl(["bootstrap", domain, plist.path])
                }
                return
            }
            try data.write(to: plist, options: .atomic)
            _ = launchctl(["bootout", domain + "/" + label])
            _ = launchctl(["bootstrap", domain, plist.path])
        } catch { NSLog("Flowflow automatic launch setup failed: %@", error.localizedDescription) }
    }
}
