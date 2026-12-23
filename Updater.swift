// Updates for the self-contained app, from GitHub Releases: finds a newer version, downloads its disk
// image, checks that it's signed by the same developer, and swaps the app. Homebrew and source
// installs update through teamswatcher-setup instead (updateScript in main.swift).

import AppKit
import Security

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

    /// Downloads and checks *release*, and puts it next to the installed app. Nothing is replaced yet.
    static func prepare(_ release: AppRelease, done: @escaping (Result<URL, Error>) -> Void) {
        URLSession.shared.downloadTask(with: release.download) { file, response, error in
            let result = Result<URL, Error> {
                if let error { throw error }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 200
                guard let file, status == 200 else { throw Problem("The download failed (\(status)).") }
                return try stage(file, release)
            }
            DispatchQueue.main.async { done(result) }
        }.resume()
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

        let place = Bundle.main.bundleURL.deletingLastPathComponent()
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
            old="$(dirname "$APP")/.TeamsWatcher-old-$PID.app"
            if mv "$APP" "$old"; then
              if mv "$NEW" "$APP"; then rm -rf "$old"; else mv "$old" "$APP"; rm -rf "$NEW"; fi
            else rm -rf "$NEW"; fi
            open "$APP"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
                               "PID": String(ProcessInfo.processInfo.processIdentifier),
                               "APP": Bundle.main.bundlePath, "NEW": staged.path]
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
