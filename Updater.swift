// Updates for the self-contained app, from GitHub Releases: finds a newer version, downloads its disk
// image, checks that it's signed by the same developer, and swaps the app. Homebrew and source
// installs update through teamswatcher-setup instead (updateScript in main.swift).

import AppKit
import Security
import SwiftUI

struct AppRelease {
    let version: String
    let download: URL
    let size: Int64
}

enum AppUpdater {
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Only an app with this identifier, signed with this team's Developer ID, is ever installed.
    private static let requirement = """
        anchor apple generic and identifier "net.barcio.teamswatcher" \
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
        and certificate leaf[subject.OU] = "UQ64V3W3TT"
        """

    /// TW_UPDATE_URL tries an update from somewhere else. What it offers is checked the same way.
    private static var feed: URL {
        if let other = ProcessInfo.processInfo.environment["TW_UPDATE_URL"], let url = URL(string: other) { return url }
        return URL(string: "https://api.github.com/repos/pbarcio/homebrew-teamswatcher/releases/latest")!
    }

    static var installed: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Whether the folder the app is in (usually Applications) can be changed. Not on a standard account.
    private static var canChangeFolder: Bool {
        FileManager.default.isWritableFile(atPath: Bundle.main.bundleURL.deletingLastPathComponent().path)
    }

    /// Without that, an app this account owns can still have its contents replaced.
    static var canInstall: Bool {
        let app = Bundle.main.bundleURL
        return canChangeFolder || [app, app.appendingPathComponent("Contents")].allSatisfy {
            FileManager.default.isWritableFile(atPath: $0.path)
        }
    }

    static func isNewer(_ version: String, than other: String) -> Bool {
        version.compare(other, options: .numeric) == .orderedDescending
    }

    /// The newest release when it's newer than this one, or nil. Calls back on the main thread.
    static func check(_ done: @escaping (Result<AppRelease?, Error>) -> Void) {
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let result = Result<AppRelease?, Error> {
                if let error { throw error }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                if status == 404 { return nil }  // no releases yet
                guard status == 200, let data,
                      let release = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = release["tag_name"] as? String else { throw Problem("GitHub answered \(status).") }
                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                guard isNewer(version, than: installed) else { return nil }
                let assets = release["assets"] as? [[String: Any]] ?? []
                guard let asset = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
                      let link = asset["browser_download_url"] as? String, let url = URL(string: link) else {
                    return nil  // still being published, or only for Homebrew
                }
                return AppRelease(version: version, download: url, size: (asset["size"] as? NSNumber)?.int64Value ?? 0)
            }
            DispatchQueue.main.async { done(result) }
        }.resume()
    }

    /// Downloads and checks *release*, and puts it next to the installed app, or in a temporary folder
    /// when that can't be changed. Nothing is replaced yet.
    /// *checking* is called on the main thread once it's downloaded. Cancel the task to stop the download.
    static func prepare(_ release: AppRelease, checking: @escaping () -> Void,
                        done: @escaping (Result<URL, Error>) -> Void) -> URLSessionDownloadTask {
        let task = URLSession.shared.downloadTask(with: release.download) { file, response, error in
            let result = Result<URL, Error> {
                if let error { throw error }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                guard let file, status == 200 else { throw Problem("The download failed (\(status)).") }
                DispatchQueue.main.async(execute: checking)
                return try stage(file, release)
            }
            DispatchQueue.main.async { done(result) }
        }
        task.resume()
        return task
    }

    private static func stage(_ file: URL, _ release: AppRelease) throws -> URL {
        let manager = FileManager.default
        let work = manager.temporaryDirectory.appendingPathComponent("teamswatcher-update-\(UUID().uuidString)")
        let mount = work.appendingPathComponent("mount")
        try manager.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }
        let image = work.appendingPathComponent("update.dmg")
        try manager.moveItem(at: file, to: image)
        guard run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path])
        else { throw Problem("The downloaded file couldn't be opened.") }
        defer { _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        let place = canChangeFolder ? Bundle.main.bundleURL.deletingLastPathComponent() : manager.temporaryDirectory
        let staged = place.appendingPathComponent(".TeamsWatcher-\(UUID().uuidString).app")
        do {
            try manager.copyItem(at: mount.appendingPathComponent("TeamsWatcher.app"), to: staged)
            // The copy is what's checked: it's the one that will run.
            try verify(staged)
            let found = NSDictionary(contentsOf: staged.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
            guard found == release.version, isNewer(release.version, than: installed) else {
                throw Problem("The download holds version \(found ?? "?"), not \(release.version).")
            }
        } catch {
            try? manager.removeItem(at: staged)
            throw error
        }
        return staged
    }

    static func verify(_ app: URL) throws {
        var code: SecStaticCode?
        var rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule
        else { throw Problem("The update's signature couldn't be read.") }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidity(code, flags, rule)
        guard status == errSecSuccess else {
            throw Problem("The update isn't signed by TeamsWatcher's developer, so it wasn't installed (\(status)).")
        }
    }

    /// Swaps in *staged* once this app has quit, and opens it. The old one comes back if that fails.
    static func swap(_ staged: URL) throws {
        let script = """
            for i in $(seq 1 150); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
            if kill -0 "$PID" 2>/dev/null; then rm -rf "$NEW"; exit 1; fi
            old="$(dirname "$NEW")/.TeamsWatcher-old-$PID.app"
            if [ -n "$INSIDE" ]; then
              if mv "$APP/Contents" "$old"; then
                if mv "$NEW/Contents" "$APP/Contents"; then rm -rf "$old"
                else rm -rf "$APP/Contents"; mv "$old" "$APP/Contents"; fi
              fi
              rm -rf "$NEW"
            elif mv "$APP" "$old"; then
              if mv "$NEW" "$APP"; then rm -rf "$old"; else mv "$old" "$APP"; rm -rf "$NEW"; fi
            else rm -rf "$NEW"; fi
            open "$APP"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
                               "PID": String(ProcessInfo.processInfo.processIdentifier),
                               "APP": Bundle.main.bundlePath, "NEW": staged.path,
                               "INSIDE": canChangeFolder ? "" : "1"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

// MARK: - Progress window

final class UpdateProgress: ObservableObject {
    enum Phase { case downloading, checking, restarting }
    @Published var phase = Phase.downloading
    @Published var received: Int64 = 0
    @Published var total: Int64 = 0
}

private struct UpdateProgressView: View {
    @ObservedObject var progress: UpdateProgress
    let version: String
    let cancel: () -> Void

    private var detail: String {
        switch progress.phase {
        case .downloading:
            guard progress.total > 0 else { return "Downloading…" }
            return "Downloading: \(SetupModel.size(progress.received)) of \(SetupModel.size(progress.total))"
        case .checking: return "Unpacking and checking it. This can take half a minute."
        case .restarting: return "Restarting TeamsWatcher…"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Updating to TeamsWatcher \(version)").font(.ui(.headline))
                if progress.phase == .downloading, progress.total > 0 {
                    ProgressView(value: min(1, Double(progress.received) / Double(progress.total)))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Text(detail).font(.callout).monospacedDigit().foregroundColor(.secondary)
                HStack(alignment: .bottom) {
                    Text("TeamsWatcher closes and reopens by itself when it's ready.")
                        .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                        .disabled(progress.phase != .downloading)
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 34)
        .padding(.bottom, 20)
        .frame(width: 460)
    }
}

/// Shows an update being downloaded, checked and installed.
final class UpdateWindow {
    let progress = UpdateProgress()
    private var window: NSWindow?
    private var watch: NSKeyValueObservation?

    func show(_ release: AppRelease, cancel: @escaping () -> Void) {
        progress.total = release.size
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Updating TeamsWatcher"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        let content = NSHostingView(rootView: UpdateProgressView(progress: progress, version: release.version, cancel: cancel).themed())
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func follow(_ task: URLSessionDownloadTask) {
        watch = task.observe(\.countOfBytesReceived) { [weak self] task, _ in
            let received = task.countOfBytesReceived, expected = task.countOfBytesExpectedToReceive
            DispatchQueue.main.async {
                guard let self else { return }
                self.progress.received = received
                if expected > 0 { self.progress.total = expected }
            }
        }
    }

    func close() {
        watch = nil
        window?.close()
        window = nil
    }
}
