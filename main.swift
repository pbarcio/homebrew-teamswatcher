// TeamsWatcher — menu bar app that auto-starts ownscribe when a meeting app (Teams, Zoom,
// Webex, ...) opens the microphone, and stops it (Ctrl+C equivalent) when the app releases it.
//
// Everything stays local: this app only watches Core Audio and launches ownscribe.
// Requires macOS 14.2+ (Core Audio process objects). Build with ./build.sh.

import AppKit
import Carbon.HIToolbox
import CoreAudio
import Darwin
import NaturalLanguage
import SwiftUI
import UserNotifications

// MARK: - Paths, formatting, logging

let home = FileManager.default.homeDirectoryForCurrentUser.path
let configPath = expand("~/.config/teamswatcher/config.json")
let ownscribeConfigPath = expand("~/.config/ownscribe/config.toml")
var logDirectory = expand("~/Library/Logs/TeamsWatcher")

/// The ownscribe inside this app, in the self-contained version (tools/bundle-app.sh). Nil in one
/// installed with Homebrew or from source, which uses the copy setup installed.
let bundledOwnscribe: String? = {
    guard let path = Bundle.main.resourceURL?.appendingPathComponent("runtime/bin/ownscribe").path,
          FileManager.default.isExecutableFile(atPath: path) else { return nil }
    return path
}()

func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }

let stampFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f
}()

let logFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f
}()

let clockFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "h:mm a"
    return f
}()

var logFileURL: URL { URL(fileURLWithPath: logDirectory).appendingPathComponent("teamswatcher.log") }

/// Main-thread only (call sites on other threads hop to main first).
func log(_ message: String) {
    let line = "\(logFormatter.string(from: Date())) \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    try? FileManager.default.createDirectory(atPath: logDirectory, withIntermediateDirectories: true)
    if let handle = try? FileHandle(forWritingTo: logFileURL) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: logFileURL)
    }
}

/// Keeps the log folder from growing for ever: the main log starts again at 5 MB (the last one is kept),
/// and a call's own log goes after 90 days.
func tidyLogs() {
    let fm = FileManager.default
    if let size = (try? fm.attributesOfItem(atPath: logFileURL.path))?[.size] as? Int, size > 5_000_000 {
        let last = logFileURL.deletingLastPathComponent().appendingPathComponent("teamswatcher.old.log")
        try? fm.removeItem(at: last)
        try? fm.moveItem(at: logFileURL, to: last)
    }
    let folder = URL(fileURLWithPath: logDirectory)
    let cutoff = Date().addingTimeInterval(-90 * 86400)
    DispatchQueue.global(qos: .utility).async {
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            // Only names TeamsWatcher gives them.
            guard file.lastPathComponent.range(of: #"^(ownscribe|update|result|options)-\d{8}-\d{6}\.(log|json)$"#,
                                               options: .regularExpression) != nil,
                  let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  changed < cutoff else { continue }
            try? fm.removeItem(at: file)
        }
    }
}

// MARK: - Config (~/.config/teamswatcher/config.json, created on first run)

/// A meeting app whose microphone use starts a recording.
struct MeetingApp: Codable, Equatable {
    var name: String
    var enabled: Bool = true
    /// Audio processes whose bundle ID starts with one of these belong to the app.
    /// Also passed to ownscribe (--app) so only this app's audio is captured.
    var bundlePrefixes: [String] = []
    /// Fallback match on executable path (helpers without a bundle ID).
    var pathMarkers: [String] = []

    init(name: String, enabled: Bool, bundlePrefixes: [String], pathMarkers: [String]) {
        self.name = name
        self.enabled = enabled
        self.bundlePrefixes = bundlePrefixes
        self.pathMarkers = pathMarkers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Meeting app"
        if let v = try c.decodeIfPresent(Bool.self, forKey: .enabled) { enabled = v }
        if let v = try c.decodeIfPresent([String].self, forKey: .bundlePrefixes) { bundlePrefixes = v }
        if let v = try c.decodeIfPresent([String].self, forKey: .pathMarkers) { pathMarkers = v }
    }

    func matches(_ p: AudioProc) -> Bool {
        if !p.bundleID.isEmpty, bundlePrefixes.contains(where: { p.bundleID.hasPrefix($0) }) {
            return true
        }
        return !p.path.isEmpty && pathMarkers.contains(where: { p.path.contains($0) })
    }

    static let defaults: [MeetingApp] = [
        MeetingApp(name: "Microsoft Teams", enabled: true,
                   bundlePrefixes: ["com.microsoft.teams"], pathMarkers: ["Microsoft Teams"]),
        MeetingApp(name: "Zoom", enabled: true,
                   bundlePrefixes: ["us.zoom."], pathMarkers: ["zoom.us.app"]),
        MeetingApp(name: "Webex", enabled: true,
                   bundlePrefixes: ["Cisco-Systems.Spark", "com.webex.", "com.cisco.webex"],
                   pathMarkers: ["Webex.app", "Cisco Webex Meetings.app"]),
        MeetingApp(name: "Slack huddles", enabled: false,
                   bundlePrefixes: ["com.tinyspeck.slackmacgap"], pathMarkers: ["Slack.app"]),
        // Browsers: any site that uses the mic (Google Meet, Teams on the web, ...) starts a recording.
        MeetingApp(name: "Google Chrome", enabled: false,
                   bundlePrefixes: ["com.google.Chrome"], pathMarkers: ["Google Chrome.app"]),
        MeetingApp(name: "Microsoft Edge", enabled: false,
                   bundlePrefixes: ["com.microsoft.edgemac"], pathMarkers: ["Microsoft Edge.app"]),
        MeetingApp(name: "Safari", enabled: false,
                   bundlePrefixes: ["com.apple.Safari", "com.apple.WebKit"], pathMarkers: ["Safari.app"]),
    ]
}

struct Config: Codable, Equatable {
    /// Where `uv tool install ownscribe` puts the command.
    static let defaultOwnscribePath = "~/.local/bin/ownscribe"
    var ownscribePath = Config.defaultOwnscribePath
    /// What to run: the copy inside the app, unless the config names another one.
    var ownscribeCommand: String {
        if ownscribePath == Config.defaultOwnscribePath, let bundledOwnscribe { return bundledOwnscribe }
        return expand(ownscribePath)
    }
    /// Extra ownscribe flags, e.g. ["--template", "meeting"].
    var extraArgs: [String] = []
    /// Apps that trigger recording. Set "enabled" to turn one on or off.
    var meetingApps: [MeetingApp] = MeetingApp.defaults
    /// The app must hold the mic this long before recording starts (skips device tests / pre-join).
    var startDebounceSeconds = 10.0
    /// After the app releases the mic, wait this long before stopping (covers brief drops).
    var stopGraceSeconds = 30.0
    var pollIntervalSeconds = 2.0
    /// true = record only the meeting app's audio (plus your mic); false = all system audio.
    var captureAppAudioOnly = true
    /// ownscribe's flag for limiting capture to an app's bundle ID.
    var appFlag = "--app"
    /// Keep the audio files after transcription (menu: Save Recording).
    var saveRecording = false
    /// Create an AI summary with the local model (menu: Create Summary).
    /// Summary, action items, chapters and follow-up email after each call (on by default).
    var createSummary = true
    /// Set once Create Summary has been turned on by default, so turning it off afterwards sticks.
    var summaryOnByDefault = true
    var notifications = true
    /// Name recordings after the meeting app's window title (e.g. the Teams meeting name).
    var useWindowTitles = true
    /// ⌃⌥B marks the current moment of a recording as important.
    var bookmarkShortcut = true
    /// Open the Live Captions window when a recording starts (macOS 26+).
    var liveCaptions = false
    /// Language spoken, for live captions ("en-US"), and the language to translate into ("" = off).
    var liveLanguage = "en-US"
    var liveTranslateTo = ""
    /// Keep live captions running for the whole call (questions for you, catch-ups, recall).
    var liveListenAllCall = true
    /// Show earlier meetings about what's being discussed during a call.
    var liveRecall = true
    /// ⌃⌥A opens Ask My Meetings from any app.
    var quickAskShortcut = true
    /// ⌃⇧Space searches every meeting from any app.
    var quickSearchShortcut = true
    /// ⌃⇧W drafts a reply to the selected text from your meetings (or rewrites it).
    var draftShortcut = true
    /// ⌃⌥T adds a commitment (something you owe, or someone owes you) from any app.
    var quickAddShortcut = true
    /// Hold ⌃⌥D and speak: the words are typed where the cursor is.
    var dictationShortcut = true
    /// When a call with a known title starts, show what happened last time in that meeting.
    var briefAtCallStart = true
    /// On Friday afternoon, save the week's digest and send a notification.
    var weeklyDigest = true
    /// Every 15 minutes, file new emails from Apple Mail under their projects (needs Full Disk Access).
    var mailSync = false
    /// Only emails sent in the last this many days; 0 = every email Mail has (that can take days).
    var mailDays = 30
    /// Read the Mac's Calendar app: meeting names, who's invited, the Today page. Off by default:
    /// it needs full calendar access, and Outlook calendars only show there via Internet Accounts.
    var useCalendar = false
    /// Set once the calendar has been turned off by default, so turning it on afterwards sticks.
    var calendarOffByDefault = true
    /// A couple of minutes before a meeting you've had before, show what happened last time.
    var meetingReminders = true
    var transcriptsDir = "~/ownscribe"
    var logDir = "~/Library/Logs/TeamsWatcher"
    /// Show how long the call has been recording beside the menu bar icon (off: it shows
    /// up in screen sharing).
    var menuBarTimer = false
    /// While recording, keep the ordinary icon instead of the red, moving one (for screen sharing).
    var quietMenuIcon = false
    /// "system" follows macOS; "light" or "dark" keeps TeamsWatcher that way.
    var appearance = "light"
    /// Set once the appearance has been switched to light by default (0.10), so choosing
    /// "system" or "dark" afterwards sticks.
    var lightByDefault = true
    /// The Live Captions panel stays dark (readable over a meeting) whatever the appearance.
    var liveCaptionsDark = true
    /// Keep captions, notes and the window during a call out of screen sharing (and so screenshots).
    var hideFromSharing = true
    /// In the Dock and ⌘Tab: "whileOpen" (while a TeamsWatcher window is open), "always" or "never".
    var dockIcon = "whileOpen"

    init() {}

    // Tolerant decoding: any key missing from the file keeps its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(String.self, forKey: .ownscribePath) { ownscribePath = v }
        if let v = try c.decodeIfPresent([String].self, forKey: .extraArgs) { extraArgs = v }
        if let v = try c.decodeIfPresent([MeetingApp].self, forKey: .meetingApps) { meetingApps = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .startDebounceSeconds) { startDebounceSeconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .stopGraceSeconds) { stopGraceSeconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .pollIntervalSeconds) { pollIntervalSeconds = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .captureAppAudioOnly) { captureAppAudioOnly = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .appFlag) { appFlag = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .saveRecording) { saveRecording = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .createSummary) { createSummary = v }
        // Create Summary used to be off by default: turn it on once for configs from then.
        if try c.decodeIfPresent(Bool.self, forKey: .summaryOnByDefault) == nil { createSummary = true }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .notifications) { notifications = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .useWindowTitles) { useWindowTitles = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .bookmarkShortcut) { bookmarkShortcut = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .liveCaptions) { liveCaptions = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .liveLanguage) { liveLanguage = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .liveTranslateTo) { liveTranslateTo = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .liveListenAllCall) { liveListenAllCall = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .liveRecall) { liveRecall = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .quickAskShortcut) { quickAskShortcut = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .quickSearchShortcut) { quickSearchShortcut = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .draftShortcut) { draftShortcut = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .quickAddShortcut) { quickAddShortcut = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .dictationShortcut) { dictationShortcut = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .briefAtCallStart) { briefAtCallStart = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .weeklyDigest) { weeklyDigest = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .mailSync) { mailSync = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .mailDays) { mailDays = max(0, v) }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .useCalendar) { useCalendar = v }
        // The calendar used to be on by default: turn it off once for configs from then.
        if try c.decodeIfPresent(Bool.self, forKey: .calendarOffByDefault) == nil { useCalendar = false }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .meetingReminders) { meetingReminders = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .transcriptsDir) { transcriptsDir = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .logDir) { logDir = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .appearance) { appearance = v }
        // Light became the default in 0.10: switch "system" to light once for configs from before.
        if try c.decodeIfPresent(Bool.self, forKey: .lightByDefault) == nil, appearance == "system" { appearance = "light" }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .menuBarTimer) { menuBarTimer = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .quietMenuIcon) { quietMenuIcon = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .liveCaptionsDark) { liveCaptionsDark = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .hideFromSharing) { hideFromSharing = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .dockIcon) { dockIcon = v }
        // Settings from the Teams-only version.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        if !c.contains(.captureAppAudioOnly),
           let v = try legacy.decodeIfPresent(Bool.self, forKey: .captureTeamsAudioOnly) {
            captureAppAudioOnly = v
        }
    }

    private enum LegacyKeys: String, CodingKey {
        case captureTeamsAudioOnly
    }
}

func encodeConfig(_ cfg: Config) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try? encoder.encode(cfg)
}

func saveConfig(_ cfg: Config) {
    guard let data = encodeConfig(cfg) else { return }
    try? FileManager.default.createDirectory(atPath: (configPath as NSString).deletingLastPathComponent,
                                             withIntermediateDirectories: true)
    SafeFile.write(data, to: URL(fileURLWithPath: configPath))
}

/// What was wrong with the settings file when it was last read, to tell you.
var configProblem: String?

func loadConfig() -> Config {
    let url = URL(fileURLWithPath: configPath)
    configProblem = nil
    if FileManager.default.fileExists(atPath: url.path) {
        guard let data = try? Data(contentsOf: url) else {
            log("Can't open \(url.path), using defaults")
            configProblem = "config.json can't be opened."
            return Config()
        }
        do {
            let cfg = try JSONDecoder().decode(Config.self, from: data)
            // Rewrite configs from older versions so new settings (like meetingApps) appear in the file.
            let existingKeys = Set(((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?.keys.map { $0 } ?? [])
            if let encoded = encodeConfig(cfg),
               let currentKeys = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any],
               Set(currentKeys.keys) != existingKeys {
                SafeFile.write(data, to: url.appendingPathExtension("bak"))
                SafeFile.write(encoded, to: url)
            }
            return cfg
        } catch {
            // The next change in Settings writes the file again: what you had is kept beside it.
            log("Config parse error, using defaults: \(error)")
            let copy = SafeFile.keepDamaged(url)
            configProblem = "config.json has a mistake in it." + (copy.map { " It's kept as \($0.lastPathComponent)." } ?? "")
            return Config()
        }
    }
    let cfg = Config()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = encodeConfig(cfg) { SafeFile.write(data, to: url) }
    return cfg
}

// MARK: - Core Audio process objects (macOS 14+)

struct AudioProc {
    let pid: pid_t
    let bundleID: String
    let path: String
    let runningInput: Bool
    let runningOutput: Bool
}

func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector,
                               mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

func audioProcessObjectIDs() -> [AudioObjectID] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var address = globalAddress(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    let status = ids.withUnsafeMutableBytes { buffer in
        AudioObjectGetPropertyData(system, &address, 0, nil, &size, buffer.baseAddress!)
    }
    guard status == noErr else { return [] }
    return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
}

func audioUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var address = globalAddress(selector)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
    return value
}

func audioPID(_ object: AudioObjectID) -> pid_t? {
    var address = globalAddress(kAudioProcessPropertyPID)
    var value: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
    return value
}

func audioBundleID(_ object: AudioObjectID) -> String {
    var address = globalAddress(kAudioProcessPropertyBundleID)
    var value: Unmanaged<CFString>? = nil
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = withUnsafeMutablePointer(to: &value) { pointer in
        AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
    }
    guard status == noErr, let cf = value?.takeRetainedValue() else { return "" }
    return cf as String
}

func executablePath(of pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)) // PROC_PIDPATHINFO_MAXSIZE
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    return length > 0 ? String(cString: buffer) : ""
}

func audioProcesses() -> [AudioProc] {
    audioProcessObjectIDs().compactMap { id in
        guard let pid = audioPID(id) else { return nil }
        return AudioProc(pid: pid,
                         bundleID: audioBundleID(id),
                         path: executablePath(of: pid),
                         runningInput: (audioUInt32(id, kAudioProcessPropertyIsRunningInput) ?? 0) != 0,
                         runningOutput: (audioUInt32(id, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0)
    }
}

func childPIDs(of pid: pid_t) -> [pid_t] {
    var buffer = [pid_t](repeating: 0, count: 64)
    let count = proc_listchildpids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
    guard count > 0 else { return [] }
    return Array(buffer.prefix(Int(count)))
}

// MARK: - Notifications

func appleScriptEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
}

/// Fallback when macOS notification permission isn't available (not clickable).
func notifyViaAppleScript(_ title: String, _ body: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", "display notification \"\(appleScriptEscape(body))\" with title \"\(appleScriptEscape(title))\""]
    try? process.run()
}

/// Opens a file, folder or URL (e.g. a System Settings pane). With `reveal`, opens the
/// file's folder in Finder with the file selected.
func openOrReveal(_ path: String, reveal: Bool) {
    guard path.hasPrefix("/") else {
        if let url = URL(string: path) { NSWorkspace.shared.open(url) }
        return
    }
    let url = URL(fileURLWithPath: path)
    if reveal, FileManager.default.fileExists(atPath: path) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    } else {
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: path) ? url : url.deletingLastPathComponent())
    }
}

func openInTextEditor(_ path: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = ["-t", path]
    try? process.run()
}

// MARK: - Shell commands (updates)

let shellPath = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

/// How TeamsWatcher was installed, as recorded by teamswatcher-setup.
struct InstallInfo {
    var mode: String   // "brew" or "source"
    var dir: String?   // git checkout for "source"

    static func load() -> InstallInfo {
        if bundledOwnscribe != nil { return InstallInfo(mode: "app", dir: nil) }
        let url = URL(fileURLWithPath: expand("~/.config/teamswatcher/install.json"))
        if let data = try? Data(contentsOf: url),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           let mode = object["mode"] {
            return InstallInfo(mode: mode, dir: object["dir"])
        }
        return InstallInfo(mode: "brew", dir: nil)
    }
}

/// Runs a bash script in the background and reports its exit status and output on the main thread.
/// Output goes through a temporary file, so long output can never block the script.
func runShell(_ script: String, env extra: [String: String] = [:],
              completion: @escaping (Int32, String) -> Void) {
    let outputURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("teamswatcher-\(UUID().uuidString).log")
    FileManager.default.createFile(atPath: outputURL.path, contents: nil)
    guard let output = try? FileHandle(forWritingTo: outputURL) else {
        completion(-1, "Couldn't create a temporary file")
        return
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = ["-c", script]
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = shellPath
    env["HOMEBREW_NO_ENV_HINTS"] = "1"
    env["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
    for (key, value) in extra { env[key] = value }
    process.environment = env
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = output
    process.terminationHandler = { proc in
        try? output.close()
        let text = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: outputURL)
        let status = proc.terminationStatus
        DispatchQueue.main.async { completion(status, text) }
    }
    do {
        try process.run()
    } catch {
        try? output.close()
        completion(-1, "\(error)")
    }
}

/// Prints CURRENT=..., and LATEST=<version in the tap's formula> (Homebrew) or
/// BEHIND=<commits> (git checkout). UNTRUSTED=1 when Homebrew refuses to use the tap.
///
/// The latest version is read from the tap's formula on GitHub (via git) rather than from
/// `brew outdated`, which prints nothing at all when it can't load the formula, and that
/// used to look like "up to date".
let updateCheckScript = """
if [ "$TW_MODE" = source ]; then
  cd "$TW_DIR" || { echo "ERROR=Can't open $TW_DIR"; exit 3; }
  git fetch --quiet || { echo "ERROR=git fetch failed"; exit 4; }
  echo "CURRENT=$(git rev-parse --short HEAD)"
  echo "BEHIND=$(git rev-list --count HEAD..@{u} 2>/dev/null || echo 0)"
else
  command -v brew >/dev/null || { echo "ERROR=Homebrew not found"; exit 3; }
  tap="$(brew --repo pbarcio/teamswatcher 2>/dev/null)"
  [ -d "$tap/.git" ] || { echo "ERROR=The pbarcio/teamswatcher tap isn't installed. Run: brew tap pbarcio/teamswatcher"; exit 5; }
  git -C "$tap" fetch --quiet origin 2>/dev/null || { echo "ERROR=Couldn't reach GitHub to check for updates."; exit 4; }
  formula="$(git -C "$tap" show origin/HEAD:Formula/teamswatcher.rb 2>/dev/null \\
    || git -C "$tap" show origin/main:Formula/teamswatcher.rb 2>/dev/null || cat "$tap/Formula/teamswatcher.rb")"
  # url ".../refs/tags/v0.8.0.tar.gz" -> 0.8.0
  echo "LATEST=$(printf '%s' "$formula" | grep -Eo 'refs/tags/v[0-9][0-9.]*' | head -1 | sed -e 's|refs/tags/v||' -e 's|\\.$||')"
  echo "CURRENT=$(brew list --versions teamswatcher 2>/dev/null | tr ' ' '\\n' | tail -n +2 | sort -V | tail -1)"
  case "$(brew info pbarcio/teamswatcher/teamswatcher 2>&1)" in *ntrusted*) echo "UNTRUSTED=1";; esac
fi
"""

/// Pulls the latest release and re-runs setup. Runs on its own: setup may quit and
/// relaunch TeamsWatcher, so the result is reported with a notification.
let updateScript = """
{
  echo "== $(date) updating TeamsWatcher ($TW_MODE)"
  if [ "$TW_MODE" = source ]; then
    git -C "$TW_DIR" pull --ff-only && "$TW_DIR/teamswatcher-setup"
  else
    # Pull the tap first: Homebrew only refreshes taps about once a day on its own.
    git -C "$(brew --repo pbarcio/teamswatcher)" pull --ff-only --quiet || true
    brew upgrade pbarcio/teamswatcher/teamswatcher && teamswatcher-setup
  fi
} >> "$TW_LOG" 2>&1
status=$?
if [ $status -eq 0 ]; then
  osascript -e 'display notification "Update installed. If macOS asks, allow Microphone and Screen Recording again." with title "TeamsWatcher"'
else
  osascript -e 'display notification "Update failed. Opening the log." with title "TeamsWatcher"'
  open "$TW_LOG"
fi
exit $status
"""

/// Whether windows that show what's said in a call can be seen in screen sharing. macOS can't tell a
/// screenshot from sharing, so they're missing from those too.
enum Privacy {
    static var hide = true
    static var sharing: NSWindow.SharingType { hide ? .none : .readOnly }

    /// Changes windows that are open already.
    static func apply(hide: Bool) {
        guard hide != self.hide else { return }
        let before = sharing
        self.hide = hide
        for window in NSApp.windows where window.sharingType == before && (window is NSPanel || window === delegate.libraryWindow) {
            if window === delegate.libraryWindow, delegate.current == nil { continue }
            window.sharingType = sharing
        }
    }
}

// MARK: - Meeting titles from window titles

/// Titles of the visible, normal windows of running apps whose bundle ID starts with one
/// of *bundlePrefixes*. Reading other apps' window titles needs the Screen & System Audio
/// Recording permission, which TeamsWatcher already has for capturing call audio.
func windowTitles(bundlePrefixes: [String]) -> [String] {
    let pids = Set(NSWorkspace.shared.runningApplications.compactMap { app -> pid_t? in
        guard let id = app.bundleIdentifier, bundlePrefixes.contains(where: { id.hasPrefix($0) }) else { return nil }
        return app.processIdentifier
    })
    guard !pids.isEmpty,
          let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [] }
    return windows.compactMap { window in
        guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
              (window[kCGWindowLayer as String] as? Int) == 0,
              let name = window[kCGWindowName as String] as? String,
              !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return name
    }
}

/// Words in window titles that name the app or a part of it, never a meeting.
let genericTitleParts: Set<String> = [
    "microsoft teams", "microsoft teams (work or school)", "microsoft teams classic", "teams",
    "zoom", "zoom meeting", "zoom workplace", "zoom.us", "webex", "cisco webex meetings", "webex meetings",
    "window", "meeting", "meeting compact view", "call", "calling", "sharing control bar", "screen sharing",
    "teams nrc", "microsoft teams nrc",  // a background window of Teams', open during any call
    "notification", "microsoft teams notification", "slack", "huddle", "lobby", "pre-join",
]

/// Sections of the Teams main window ("Chat | Alex | Microsoft Teams" is not a meeting).
let teamsSections: Set<String> = [
    "chat", "activity", "calendar", "calls", "files", "apps", "onedrive", "copilot", "assignments",
    "approvals", "planner", "notifications", "communities", "search", "settings", "people", "help",
    "home", "teams and channels", "viva engage", "shifts", "tasks", "loop", "store",
]

/// The meeting's name from one window title, or nil if the window isn't a meeting.
func meetingTitle(fromWindowTitle raw: String, appName: String) -> String? {
    let parts = raw.components(separatedBy: " | ")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    guard let first = parts.first else { return nil }
    if teamsSections.contains(first.lowercased()) { return nil }
    let generic = genericTitleParts.union([appName.lowercased()])
    guard let title = parts.first(where: { !generic.contains($0.lowercased()) }) else { return nil }
    if title.lowercased().contains("notification") || title.count < 2 { return nil }
    return String(title.prefix(80))
}

/// Whether a window's title is just someone's name, as in a direct Teams call ("Alex Morgan", "Morgan, Alex").
func isPersonName(_ title: String) -> Bool {
    let bare = title.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
    let parts = bare.components(separatedBy: ", ")
    let name = parts.count == 2 ? "\(parts[1]) \(parts[0])" : bare
    let words = name.split(separator: " ")
    guard (2...4).contains(words.count), parts.count <= 2,
          words.allSatisfy({ $0.first?.isUppercase == true && $0.allSatisfy { $0.isLetter || "-'’.".contains($0) } })
    else { return false }
    let text = "I spoke with \(name) yesterday."
    let tagger = NLTagger(tagSchemes: [.nameType])
    tagger.string = text
    guard let range = text.range(of: name) else { return false }
    let tags = tagger.tags(in: range, unit: .word, scheme: .nameType, options: [.omitWhitespace, .omitPunctuation, .joinNames])
    return !tags.isEmpty && tags.allSatisfy { $0.0 == .personalName }
}

// MARK: - Global shortcut (Carbon hot key: works in any app, needs no extra permission)

final class HotKey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    let action: () -> Void
    /// Called when the keys are let go (for hold-to-talk); nil: only presses matter.
    let released: (() -> Void)?
    let id: UInt32

    /// *id* tells this shortcut from the app's others (each must have its own).
    init?(keyCode: Int, modifiers: Int, id: UInt32 = 1, released: (() -> Void)? = nil,
          action: @escaping () -> Void) {
        self.action = action
        self.released = released
        self.id = id
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            var pressed = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            // Another of the app's shortcuts: let its own handler have it.
            guard status == noErr, pressed.id == hotKey.id else { return OSStatus(eventNotHandledErr) }
            if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
                if let released = hotKey.released { DispatchQueue.main.async { released() } }
            } else {
                DispatchQueue.main.async { hotKey.action() }
            }
            return noErr
        }, 2, &specs, context, &handlerRef)
        guard installed == noErr else { return nil }
        let hotKeyID = EventHotKeyID(signature: OSType(0x5457_424B), id: id) // "TWBK"
        let registered = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID,
                                             GetApplicationEventTarget(), 0, &hotKeyRef)
        guard registered == noErr else { return nil } // deinit removes the handler
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}

let bookmarkShortcutLabel = "⌃⌥B"
let quickAskShortcutLabel = "⌃⌥A"
let quickSearchShortcutLabel = "⌃⇧Space"
let draftShortcutLabel = "⌃⇧W"
let quickAddShortcutLabel = "⌃⌥T"
let dictationShortcutLabel = "⌃⌥D"
let polishShortcutLabel = "⌃⌥⇧D"

// MARK: - Recording session

final class Session {
    let process: Process
    let stdinPipe: Pipe
    let logURL: URL
    let resultURL: URL
    /// Save Recording / Create Summary choices, re-read by ownscribe when recording stops.
    let optionsURL: URL
    let started = Date()
    let automatic: Bool
    let appName: String
    let appOnly: Bool
    /// Bundle ID prefixes of the meeting app, for reading its window titles.
    var appBundlePrefixes: [String] = []
    /// How often each candidate meeting title was seen; the most frequent one wins.
    var titleVotes: [String: Int] = [:]
    var lastTitleSample = Date.distantPast
    var bookmarks: [Date] = []
    /// Notes typed in Live Captions during the call: when typing started, and the text.
    var notes: [(Date, String)] = []
    /// Who you said was talking, and when (named in the live captions).
    var namedMoments: [(from: Date, to: Date, name: String)] = []
    /// Receives live audio from the helper for Live Captions.
    var liveServer: LiveAudioServer?
    /// "call", "room" (an in-person meeting) or "memo" (a voice memo).
    var kind = "call"
    /// "Last time in this meeting" was looked up for the title.
    var briefChecked = false
    /// The calendar meetings this call could be, likeliest first (from when recording started).
    var calendarCandidates: [CalendarMeeting] = []

    /// The calendar meeting this call is: the one a window is named after, else the likeliest.
    var calendarMeeting: CalendarMeeting? { namedMeeting ?? (directCaller == nil ? calendarCandidates.first : nil) }

    /// The calendar meeting that one of the call's windows is named after.
    private var namedMeeting: CalendarMeeting? {
        let windows = titleVotes.keys.map(Self.plain).filter { $0.count >= 4 }
        return calendarCandidates.first { event in
            let name = Self.plain(event.title)
            return name.count >= 4 && windows.contains { $0.contains(name) || name.contains($0) }
        }
    }

    /// Someone called directly while a meeting is in the calendar: a window has stayed named after a
    /// person, and none after the meeting. Not when the meeting is with just that person.
    private var directCaller: String? {
        guard namedMeeting == nil, let event = calendarCandidates.first,
              let caller = titleVotes.filter({ $0.value >= 3 && isPersonName($0.key) })
                .max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key else { return nil }
        let words = Set(Self.plain(caller).split(separator: " "))
        if event.attendees.count == 1, !words.isDisjoint(with: Self.plain(event.attendees[0]).split(separator: " ")) { return nil }
        return caller
    }

    /// Letters and digits only, so "ACWM – SAP to AIF…" matches "ACWM - SAP to AIF API".
    private static func plain(_ title: String) -> String {
        title.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    var attendees: [String] { directCaller.map { [$0] } ?? calendarMeeting?.attendees ?? [] }
    /// The calendar invite's text (agenda), for the summary.
    var invite: String { calendarMeeting?.notes ?? "" }
    /// Discard This Call: ownscribe deletes the recording instead of transcribing it.
    var discard = false

    /// The meeting's name: from the calendar when an online meeting is on (or about to start), since the
    /// meeting app has other windows too; else from its window; else any calendar event.
    var meetingTitle: String? {
        if let directCaller { return directCaller }
        let event = calendarMeeting
        if let event, event.isOnline, event.start.timeIntervalSince(started) <= 5 * 60 { return event.title }
        return titleVotes.max { a, b in a.value == b.value ? a.key.count < b.key.count : a.value < b.value }?.key
            ?? event?.title
    }

    init(process: Process, stdinPipe: Pipe, logURL: URL, resultURL: URL, optionsURL: URL,
         automatic: Bool, appName: String, appOnly: Bool) {
        self.process = process
        self.stdinPipe = stdinPipe
        self.logURL = logURL
        self.resultURL = resultURL
        self.optionsURL = optionsURL
        self.automatic = automatic
        self.appName = appName
        self.appOnly = appOnly
    }

    func writeOptions(saveRecording: Bool, createSummary: Bool) {
        var options: [String: Any] = ["keep_recording": saveRecording, "summarize": createSummary]
        if discard { options["discard"] = true }
        if let title = meetingTitle { options["title"] = title }
        if !attendees.isEmpty { options["attendees"] = attendees }
        if !invite.isEmpty { options["invite"] = invite }
        if !bookmarks.isEmpty { options["bookmarks"] = bookmarks.map { $0.timeIntervalSince1970 } }
        if !notes.isEmpty {
            options["notes"] = notes.map { ["at": $0.0.timeIntervalSince1970, "text": $0.1] as [String: Any] }
        }
        if !namedMoments.isEmpty {
            options["named"] = namedMoments.map {
                ["from": $0.from.timeIntervalSince1970, "to": $0.to.timeIntervalSince1970, "name": $0.name] as [String: Any]
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: options) {
            SafeFile.write(data, to: optionsURL)  // ownscribe reads it during the call too
        }
    }

    /// Paths ownscribe reported when it finished (output_dir, transcript, summary, export).
    func results() -> [String: String] {
        guard let data = try? Data(contentsOf: resultURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        return object
    }
}

// MARK: - App

/// The top of the menu: a coloured dot with what TeamsWatcher is doing, and a detail line.
final class MenuHeaderModel: ObservableObject {
    @Published var dot: Color = .green
    @Published var title = "Starting…"
    @Published var detail = ""
    /// A third line when idle: what's due, and the next meeting.
    @Published var facts: [(symbol: String, text: String, color: Color)] = []
}

struct MenuHeaderView: View {
    @ObservedObject var model: MenuHeaderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Circle().fill(model.dot).frame(width: 8, height: 8)
                Text(model.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            if !model.detail.isEmpty {
                Text(model.detail).font(.system(size: 12)).foregroundColor(.secondary).lineLimit(1)
                    .padding(.leading, 15)
            }
            if !model.facts.isEmpty {
                HStack(spacing: 10) {
                    ForEach(Array(model.facts.enumerated()), id: \.offset) { _, fact in
                        Label(fact.text, systemImage: fact.symbol)
                            .foregroundColor(fact.color)
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 11))
                .padding(.leading, 15)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .frame(width: 300, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSMenuDelegate {
    var config = Config()
    var statusItem: NSStatusItem!
    private var iconPlayer: MenuIconPlayer?
    var timer: Timer?

    /// The two lines at the top of the menu: what TeamsWatcher is doing, and a detail.
    let menuHeader = MenuHeaderModel()
    var headerItem: NSMenuItem!
    var libraryItem: NSMenuItem!
    var startItem: NSMenuItem!
    var roomItem: NSMenuItem!
    var memoItem: NSMenuItem!
    var stopItem: NSMenuItem!
    var discardItem: NSMenuItem!
    var pauseItem: NSMenuItem!
    var resumeItem: NSMenuItem!
    var pauseCallItem: NSMenuItem!
    var idleSeparator: NSMenuItem!
    var callSeparator: NSMenuItem!
    var saveRecordingItem: NSMenuItem!
    var createSummaryItem: NSMenuItem!
    var bookmarkItem: NSMenuItem!
    /// Auto-start comes back on by itself then (nil = until turned back on).
    var pausedUntil: Date?
    /// Updates the menu bar's call timer every second.
    var clockTimer: Timer?
    /// For the menu: voices to name and open action items across all meetings, and the last call.
    var reviewCounts = (voices: 0, actions: 0)
    /// Open action items due today or earlier.
    var dueCounts = (overdue: 0, today: 0)
    var headerView: NSView?
    var lastCall: MeetingItem?
    var hotKey: HotKey?
    var askHotKey: HotKey?
    var searchHotKey: HotKey?
    var draftHotKey: HotKey?
    var dictationHotKey: HotKey?
    let welcome = WelcomeController()
    let setup = SetupController()
    var polishHotKey: HotKey?
    var quickAddHotKey: HotKey?
    lazy var quickAdd = QuickAddController()
    lazy var quickSearch = QuickSearchController()
    lazy var drafter = DraftController()
    /// DictationController (macOS 26+), kept untyped so the app still runs on macOS 14.
    var dictationController: AnyObject?
    var lastDigestCheck = Date.distantPast
    var lastMailSync = Date.distantPast
    var mailSyncRunning = false
    var mailRun: Process?
    /// The check under way was stopped for a call: it carries on right after.
    var mailStoppedForCall = false
    /// Filed so far while catching up over several runs, by project: one notification at the end.
    var mailFiled: [String: Int] = [:]
    /// When to look for calls that were cut off (`ownscribe recover`): a minute after opening, and after a
    /// recording went wrong. Waits for a quiet moment.
    var recoverAt: Date? = Date().addingTimeInterval(60)
    var recoverStarted: Date?
    var recovery: Process?
    /// When to prepare new calls and emails for searching by meaning (`ownscribe meaning`), in a quiet moment.
    var meaningAt = Date().addingTimeInterval(180)
    var meaningRunning = false
    var meaningRun: Process?
    var reportWindow: NSWindow?
    let reportModel = ReportModel()
    let reference = ReferenceController()
    var lastCalendarCheck = Date.distantPast
    /// Calendar meetings already announced ("starts in 2 minutes").
    var announcedMeetings: Set<String> = []
    /// Meetings announced today, for when their notification is clicked.
    var upcoming: [String: CalendarMeeting] = [:]
    let eventKit = CalendarLink()
    /// The menu bar icon shows a bookmark until then, confirming a bookmark.
    var bookmarkFlashUntil = Date.distantPast
    var askWindow: NSWindow?
    var libraryWindow: NSWindow?
    var libraryModel: LibraryModel?
    /// LiveCaptionsController (macOS 26+), kept untyped so the app still runs on macOS 14.
    var liveCaptionsController: AnyObject?
    var liveCaptionsItem: NSMenuItem!
    var askModel: AskModel?
    var speakersWindow: NSWindow?
    var speakersModel: SpeakersModel?
    /// The latest recording whose speakers can be named.
    var latestSpeakersFolder: String?
    var callNamesWindow: NSWindow?
    let settingsModel = SettingsModel()
    private var settingsReads = 0
    var checkingForUpdates = false
    /// Catching up older meetings (Settings › Notes › Review Older Meetings).
    lazy var backfill: BackfillRunner = {
        let runner = BackfillRunner()
        runner.callBusy = { [weak self] in self?.current != nil || !(self?.processing.isEmpty ?? true) }
        runner.onProgress = { [weak self] in
            self?.reloadLibraryIfOpen()
            self?.refreshReviewCounts()
        }
        runner.onFinished = { [weak self] done, failed in
            guard done + failed > 0 else { return }
            let more = failed > 0 ? " \(failed) couldn't be written; run it again to retry them." : ""
            self?.notify("Older meetings reviewed", "\(done) summaries, action item lists and chapters written.\(more)",
                         openToday: false)
        }
        return runner
    }()
    var lastUpdateCheck: Date = {
        if let date = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date { return date }
        UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")  // or each launch would start the week again
        return Date()
    }()

    var current: Session?
    /// Set once Quit was confirmed, so the system quit goes ahead.
    var confirmedQuit = false
    var processing: [Session] = []
    var paused = false
    /// Recordings in a row that stopped as soon as they started: each one makes auto-start wait longer.
    var failuresInARow = 0
    /// An update is being installed: no background jobs until it's done.
    var updating = false
    var skipCurrentCall = false
    /// The meeting app currently holding the mic, and since when.
    var activeApp: MeetingApp?
    var micActiveSince: Date?
    var micLastSeen: Date?
    var clickableNotifications = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Theme.registerFonts()
        BundledConfig.writeIfNeeded()
        applyConfig(loadConfig())
        watchWindowsForDock()
        buildMenu()
        registerHotKey()
        setUpNotifications()
        MyName.refresh(config.ownscribeCommand)
        if config.useCalendar { eventKit.requestCalendar() }
        NotificationCenter.default.addObserver(forName: .twVocabularyChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            MyName.refresh(self.config.ownscribeCommand)
            // Settings shows (and would save) the new list, not the old one.
            if self.settingsModel.transcriptionLoaded { self.loadTranscriptionSettings() }
        }
        NotificationCenter.default.addObserver(forName: .twShowWelcome, object: nil, queue: .main) { [weak self] _ in
            self?.welcome.show { self?.openLibrary() }
        }
        let busy = { [weak self] in self.map { $0.current != nil || !$0.processing.isEmpty } ?? false }
        NotificationCenter.default.addObserver(forName: .twShowSetup, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.setup.show(self.config.ownscribeCommand, isBusy: busy) {}
        }
        // A call that was recorded meanwhile is written up as soon as it can be.
        NotificationCenter.default.addObserver(forName: .twModelReady, object: nil, queue: .main) { [weak self] _ in
            self?.recoverAt = Date()
        }
        NotificationCenter.default.addObserver(forName: .twReportProblem, object: nil, queue: .main) { [weak self] _ in
            self?.reportProblem()
        }
        NotificationCenter.default.addObserver(forName: .twShowReference, object: nil, queue: .main) { [weak self] _ in
            self?.showReference()
        }
        BackupModel.shared.ownscribe = { [weak self] in self?.config.ownscribeCommand ?? "" }
        BackupModel.shared.isBusy = { [weak self] in
            guard let self else { return true }
            return self.current != nil || !self.processing.isEmpty || self.recoverStarted != nil || self.backfill.running
        }
        BackupModel.shared.restored = { [weak self] in self?.backupRestored() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            let tour = { self.welcome.showOnce { self.openLibrary() } }
            if self.warnedAboutLocation() { return }
            if SetupController.needed { self.setup.show(self.config.ownscribeCommand, isBusy: busy, done: tour) } else { tour() }
        }
        log("TeamsWatcher started. Config: \(configPath)")
        if let version = UserDefaults.standard.string(forKey: "updatedTo") {
            UserDefaults.standard.removeObject(forKey: "updatedTo")
            if version == AppUpdater.installed { notify("TeamsWatcher is up to date", "Version \(version) is installed and running.") }
        }
        let watched = config.meetingApps.filter { $0.enabled }.map { $0.name }
        log("Watching: \(watched.joined(separator: ", "))")
        tidyLogs()
        if let configProblem {
            notify("TeamsWatcher is using its standard settings", configProblem, open: configPath, reveal: true)
        }
        let exe = config.ownscribeCommand
        if !FileManager.default.isExecutableFile(atPath: exe) {
            notify("TeamsWatcher", "ownscribe not found at \(exe). Edit the config.")
        }
        updateUI()
    }

    func applyConfig(_ cfg: Config) {
        config = cfg
        logDirectory = expand(cfg.logDir)
        applyAppearance()
        timer?.invalidate()
        timer = Timer.scheduledTimer(timeInterval: max(0.5, cfg.pollIntervalSeconds),
                                     target: self, selector: #selector(tick),
                                     userInfo: nil, repeats: true)
    }

    // MARK: Notifications

    /// Light, dark or the Mac's own appearance, for every TeamsWatcher window and the menu.
    func applyAppearance() {
        updateDockIcon()
        switch config.appearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
        Privacy.apply(hide: config.hideFromSharing)
        if #available(macOS 26, *), let controller = liveCaptionsController as? LiveCaptionsController {
            controller.keepDark = config.liveCaptionsDark
        }
    }

    func setUpNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let open = UNNotificationAction(identifier: "openNotes", title: "Open Notes", options: [.foreground])
        let followUp = UNNotificationAction(identifier: "followUp", title: "Open Follow-up Email", options: [.foreground])
        let name = UNNotificationAction(identifier: "nameSpeakers", title: "Name Speakers", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "meetingReady", actions: [open, followUp], intentIdentifiers: []),
            UNNotificationCategory(identifier: "meetingReadyVoices", actions: [name, followUp, open], intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            DispatchQueue.main.async {
                self.clickableNotifications = granted
                if let error {
                    log("Notification permission unavailable (\(error.localizedDescription)); using basic notifications")
                } else if !granted {
                    log("Notifications not allowed for TeamsWatcher; using basic notifications")
                }
            }
        }
    }

    /// Shows a notification. With `open`, clicking it opens that file, folder or URL;
    /// with `reveal`, it shows the file selected in its Finder folder instead.
    func notify(_ title: String, _ body: String, open path: String? = nil, reveal: Bool = false,
                nameSpeakersIn speakersFolder: String? = nil, openLive: Bool = false, openDigest: Bool = false,
                openToday: Bool = false, meeting: String? = nil, prepare: String? = nil) {
        guard config.notifications else { return }
        guard clickableNotifications else {
            notifyViaAppleScript(title, body)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let path { content.userInfo = ["path": path, "reveal": reveal] }
        if let speakersFolder { content.userInfo["speakers"] = speakersFolder }
        if openLive { content.userInfo["live"] = true }
        if openDigest { content.userInfo["digest"] = true }
        if openToday { content.userInfo["today"] = true }
        if let prepare { content.userInfo["prepare"] = prepare }
        if let meeting {
            // Buttons on the notification: Open Follow-up Email, and Name Speakers when voices are left.
            content.userInfo["meeting"] = meeting
            content.categoryIdentifier = speakersFolder == nil ? "meetingReady" : "meetingReadyVoices"
        }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            guard let error else { return }
            DispatchQueue.main.async {
                log("Notification failed (\(error.localizedDescription)); using basic notification")
                notifyViaAppleScript(title, body)
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let meeting = info["meeting"] as? String,
           ["openNotes", "followUp", "nameSpeakers"].contains(response.actionIdentifier) {
            let action = response.actionIdentifier
            DispatchQueue.main.async {
                self.openLibrary()
                guard let model = self.libraryModel else { return }
                model.reload { [weak model] in
                    guard let model else { return }
                    switch action {
                    case "nameSpeakers": model.nameSpeakers(meetingID: info["speakers"] as? String ?? meeting)
                    case "followUp":
                        model.selection = meeting
                        model.tab = .followup
                    default:
                        model.selection = meeting
                        model.tab = .summary
                    }
                }
            }
            completionHandler()
            return
        }
        if info["live"] as? Bool == true {
            DispatchQueue.main.async { self.openLiveInLibrary() }
        } else if info["digest"] as? Bool == true {
            DispatchQueue.main.async { self.openDigest() }
        } else if let id = info["prepare"] as? String {
            DispatchQueue.main.async {
                self.openLibrary()
                if let meeting = self.upcoming[id] {
                    self.libraryModel?.prepare(meeting)
                } else {  // from before the app was last started
                    self.libraryModel?.selection = LibraryModel.homeID
                }
            }
        } else if info["today"] as? Bool == true {
            DispatchQueue.main.async {
                self.openLibrary()
                self.libraryModel?.selection = LibraryModel.homeID
            }
        } else if let folder = info["speakers"] as? String {
            DispatchQueue.main.async {
                self.openLibrary()
                self.libraryModel?.reload { [weak self] in self?.libraryModel?.nameSpeakers(meetingID: folder) }
            }
        } else if let path = info["path"] as? String {
            let reveal = info["reveal"] as? Bool ?? false
            DispatchQueue.main.async { openOrReveal(path, reveal: reveal) }
        }
        completionHandler()
    }

    // MARK: Menu

    /// The menu, as in the redesign: waiting for a call it has 7 commands; during a call the
    /// call's own controls replace Start and Pause. Everything else is in the window or Settings.
    func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageTrailing
        iconPlayer = statusItem.button.map(MenuIconPlayer.init)
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        headerItem = NSMenuItem()
        let header = NSHostingView(rootView: MenuHeaderView(model: menuHeader))
        header.frame = NSRect(x: 0, y: 0, width: 300, height: menuHeader.facts.isEmpty ? 44 : 62)
        headerItem.view = header
        headerView = header
        menu.addItem(headerItem)
        menu.addItem(.separator())

        // During a call.
        liveCaptionsItem = item("Live Captions", #selector(toggleLiveCaptions))
        liveCaptionsItem.keyEquivalent = "l"
        liveCaptionsItem.keyEquivalentModifierMask = [.command, .option]
        liveCaptionsItem.toolTip = "Captions, notes and questions about the call, on this Mac. "
            + "Option-click to open the call in the TeamsWatcher window."
        bookmarkItem = item("Bookmark This Moment", #selector(bookmarkMoment))
        bookmarkItem.keyEquivalent = "b"
        bookmarkItem.keyEquivalentModifierMask = [.control, .option]
        bookmarkItem.toolTip = "Mark this moment of the call as important (\(bookmarkShortcutLabel) works in any app)."
        stopItem = item("Stop and Transcribe", #selector(manualStop))
        discardItem = item("Discard This Call…", #selector(discardCall))
        discardItem.toolTip = "Stop recording and delete it. Nothing is transcribed or saved."
        callSeparator = .separator()
        [liveCaptionsItem, bookmarkItem, stopItem, discardItem, callSeparator].forEach { menu.addItem($0) }

        libraryItem = item("Open TeamsWatcher", #selector(openLibrary))
        libraryItem.keyEquivalent = "o"
        libraryItem.toolTip = "All your meetings: summaries, transcripts, action items, speakers and questions."
        menu.addItem(libraryItem)
        menu.addItem(.separator())

        // Waiting for a call.
        startItem = item("Start Recording", #selector(manualStart))
        startItem.keyEquivalent = "r"
        roomItem = item("Start In-Person Meeting", #selector(recordRoom))
        roomItem.keyEquivalent = "r"
        roomItem.keyEquivalentModifierMask = [.command, .shift]
        roomItem.toolTip = "Record a meeting in the room with you on the Mac's mic. Voices are told apart after."
        memoItem = item("Record Voice Memo", #selector(recordMemo))
        memoItem.keyEquivalent = "r"
        memoItem.keyEquivalentModifierMask = [.command, .option]
        memoItem.toolTip = "Talk through an idea or a to-do list; it's written up as notes and to-dos."
        pauseItem = NSMenuItem(title: "Pause Auto-Start", action: nil, keyEquivalent: "")
        let pauseMenu = NSMenu()
        pauseMenu.autoenablesItems = false
        resumeItem = item("Resume Auto-Start", #selector(resumeAutoStart))
        pauseCallItem = item("Until This Call Ends", #selector(skipCall))
        pauseMenu.addItem(resumeItem)
        pauseMenu.addItem(pauseCallItem)
        let hour = item("For 1 Hour", #selector(pauseForPeriod(_:)))
        hour.tag = 1
        let tomorrow = item("Until Tomorrow", #selector(pauseForPeriod(_:)))
        tomorrow.tag = 2
        let always = item("Until I Turn It Back On", #selector(pauseForPeriod(_:)))
        always.tag = 3
        [hour, tomorrow, always].forEach { pauseMenu.addItem($0) }
        pauseItem.submenu = pauseMenu
        idleSeparator = .separator()
        [startItem, roomItem, memoItem, pauseItem, idleSeparator].forEach { menu.addItem($0) }

        createSummaryItem = item("Create Summary", #selector(toggleCreateSummary))
        createSummaryItem.toolTip = "After each call, write the summary, action items, chapters and follow-up email "
            + "with the local model. Choose which in Settings."
        saveRecordingItem = item("Keep Audio", #selector(toggleSaveRecording))
        saveRecordingItem.toolTip = "Keep the audio after transcription. Otherwise it's deleted once transcribed."
        menu.addItem(createSummaryItem)
        menu.addItem(saveRecordingItem)
        menu.addItem(.separator())

        let settingsItem = item("Settings…", #selector(openSettings))
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        let quitItem = item("Quit", #selector(quit))
        quitItem.keyEquivalent = "q"
        menu.addItem(quitItem)

        statusItem.menu = menu
        clockTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateClock() }
        RunLoop.main.add(clockTimer!, forMode: .common)
        refreshReviewCounts()
    }

    func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        return menuItem
    }

    /// "12:34" since the recording started.
    func elapsed(_ session: Session) -> String {
        let total = Int(Date().timeIntervalSince(session.started))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// The timer beside the menu bar icon, and the header while the menu is open.
    func updateClock() {
        guard let button = statusItem?.button else { return }
        if let session = current {
            let time = config.menuBarTimer ? elapsed(session) : ""
            if button.title != time { button.title = time }
            updateHeader()
        } else if !button.title.isEmpty {
            button.title = ""
        }
        iconPlayer?.place()
    }

    /// "Teams, Zoom and Webex"
    func watchedAppsList() -> String {
        let names = config.meetingApps.filter { $0.enabled }.map { $0.name }
        guard names.count > 1 else { return names.first ?? "no apps" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }

    func updateHeader() {
        if let s = current {
            menuHeader.dot = .red
            menuHeader.title = "Recording · \(elapsed(s))"
            if s.kind == "call" {
                menuHeader.detail = [s.meetingTitle, s.appName].compactMap { $0 }.joined(separator: " · ")
            } else {
                menuHeader.detail = s.appName
            }
        } else if let s = processing.last {
            menuHeader.dot = .orange
            menuHeader.title = "Transcribing \(s.meetingTitle ?? s.appName.lowercased())…"
            menuHeader.detail = processing.count > 1 ? "\(processing.count) recordings in the queue" : "On this Mac"
        } else if paused {
            menuHeader.dot = .gray
            menuHeader.title = "Auto-start paused"
            if let until = pausedUntil {
                let day = Calendar.current.isDateInToday(until) ? "" : "tomorrow "
                menuHeader.detail = "Back on \(day)at \(clockFormatter.string(from: until))"
            } else {
                menuHeader.detail = "Until you turn it back on"
            }
        } else if skipCurrentCall {
            menuHeader.dot = .gray
            menuHeader.title = "Paused until this call ends"
            menuHeader.detail = activeApp?.name ?? ""
        } else {
            menuHeader.dot = .green
            menuHeader.title = "Watching \(watchedAppsList())"
            if let since = recoverStarted, Date().timeIntervalSince(since) > 10 {
                menuHeader.detail = "Writing up a call that was cut off"
            } else if backfill.running {
                menuHeader.detail = "Reviewing older meetings · \(backfill.position) of \(backfill.total)"
            } else if let last = lastCall {
                let time = String(format: "%02d.%02d", Calendar.current.component(.hour, from: last.started),
                                  Calendar.current.component(.minute, from: last.started))
                let day = Calendar.current.isDateInToday(last.started) ? ""
                    : DateFormatter.localizedString(from: last.started, dateStyle: .short, timeStyle: .none) + " "
                menuHeader.detail = "Last call: \(last.title), \(day)\(time)"
            } else {
                menuHeader.detail = ""
            }
        }
        var facts: [(symbol: String, text: String, color: Color)] = []
        if current == nil && processing.isEmpty {
            if dueCounts.overdue > 0 {
                facts.append(("exclamationmark.circle", "\(dueCounts.overdue) overdue", .red))
            }
            if dueCounts.today > 0 {
                facts.append(("calendar", "\(dueCounts.today) due today", .orange))
            }
            if config.useCalendar, let next = eventKit.meetings(from: Date(), to: Calendar.current.date(
                bySettingHour: 23, minute: 59, second: 0, of: Date()) ?? Date()).first(where: { $0.start > Date() }) {
                facts.append(("clock", "Next: \(next.title) \(clockFormatter.string(from: next.start))", .secondary))
            }
        }
        if facts.map(\.text) != menuHeader.facts.map(\.text) {
            menuHeader.facts = facts
            headerView?.frame.size.height = facts.isEmpty ? 44 : 62
        }
    }

    /// Recounts voices to name and open action items, for the line under Open TeamsWatcher.
    func refreshReviewCounts() {
        let root = URL(fileURLWithPath: expand(config.transcriptsDir))
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let meetings = LibraryModel.scan(root)
            let voices = meetings.reduce(0) { $0 + $1.unnamed }
            let actions = meetings.reduce(0) { $0 + $1.openActions }
            let today = DigestModel.dayString(Date())
            let fresh = UserDefaults.standard.string(forKey: "freshStart") ?? ""
            // Snoozed items and those set aside before the fresh-start date aren't counted.
            let open = LibraryModel.loadActions(meetings, root: root).filter { entry in
                !entry.done && (entry.snoozedUntil ?? "") <= today
                    && (fresh.isEmpty || entry.isTyped || entry.kept || DigestModel.dayString(entry.started) >= fresh
                        || (entry.touched ?? "") >= fresh)
            }
            let overdue = open.filter { ($0.dueDate ?? "9999") < today }.count
            let dueToday = open.filter { $0.dueDate == today }.count
            DispatchQueue.main.async {
                guard let self else { return }
                self.reviewCounts = (voices, actions)
                self.dueCounts = (overdue, dueToday)
                self.lastCall = meetings.first
                self.updateUI()
            }
        }
    }

    func updateUI() {
        guard let button = statusItem?.button else { return }
        func symbol(_ name: String) -> NSImage? { NSImage(systemSymbolName: name, accessibilityDescription: "TeamsWatcher") }
        var icon = MenuIcon.idle as NSImage?
        var tint: NSColor? = nil
        var frames: [NSImage]? = nil
        let still = config.quietMenuIcon || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if current != nil, bookmarkFlashUntil > Date() {
            icon = symbol("bookmark.fill")
            tint = .systemOrange
        } else if current != nil {
            if !config.quietMenuIcon {
                tint = .systemRed
                frames = still ? nil : MenuIcon.recording
            }
        } else if !processing.isEmpty {
            icon = symbol("hourglass")
            frames = still ? nil : MenuIcon.writing
        } else if paused || skipCurrentCall {
            icon = MenuIcon.paused
        }
        button.image = frames == nil ? icon : MenuIcon.blank
        iconPlayer?.play(frames, tint: tint)
        button.contentTintColor = tint
        updateClock()
        updateHeader()
        button.toolTip = "TeamsWatcher: " + [menuHeader.title, menuHeader.detail].filter { !$0.isEmpty }
            .joined(separator: " · ")

        let recording = current != nil
        // Call controls appear only during a call, never greyed out.
        let liveAvailable: Bool
        if #available(macOS 26, *) { liveAvailable = true } else { liveAvailable = false }
        liveCaptionsItem.isHidden = !recording || !liveAvailable
        if #available(macOS 26, *), let controller = liveCaptionsController as? LiveCaptionsController {
            liveCaptionsItem.state = controller.isOpen ? .on : .off
        } else {
            liveCaptionsItem.state = .off
        }
        bookmarkItem.isHidden = !recording
        let marks = current?.bookmarks.count ?? 0
        bookmarkItem.title = marks > 0 ? "Bookmark This Moment (\(marks))" : "Bookmark This Moment"
        stopItem.isHidden = !recording
        stopItem.title = current?.kind == "call" || current == nil ? "Stop and Transcribe" : "Stop and Write Up"
        discardItem.isHidden = !recording
        callSeparator.isHidden = !recording

        startItem.isHidden = recording
        roomItem.isHidden = recording
        memoItem.isHidden = recording
        pauseItem.isHidden = recording
        idleSeparator.isHidden = recording
        pauseItem.title = paused || skipCurrentCall ? "Auto-Start Paused" : "Pause Auto-Start"
        resumeItem.isHidden = !(paused || skipCurrentCall)
        pauseCallItem.isHidden = paused || skipCurrentCall || micActiveSince == nil

        var review: [String] = []
        if reviewCounts.voices > 0 {
            review.append(reviewCounts.voices == 1 ? "1 voice to name" : "\(reviewCounts.voices) voices to name")
        }
        if reviewCounts.actions > 0 {
            review.append(reviewCounts.actions == 1 ? "1 action item" : "\(reviewCounts.actions) action items")
        }
        if #available(macOS 14.4, *) {
            libraryItem.subtitle = review.isEmpty || recording ? nil : review.joined(separator: " · ")
        }

        saveRecordingItem.state = config.saveRecording ? .on : .off
        createSummaryItem.state = config.createSummary ? .on : .off
    }

    // MARK: Watch loop

    /// The first enabled meeting app that has the mic open, with its audio processes.
    func meetingAppUsingMic(_ procs: [AudioProc]) -> (app: MeetingApp, procs: [AudioProc])? {
        for app in config.meetingApps where app.enabled {
            let mine = procs.filter(app.matches)
            if mine.contains(where: { $0.runningInput }) {
                return (app, mine)
            }
        }
        return nil
    }

    @objc func tick() {
        let now = Date()
        if paused, let until = pausedUntil, now >= until {
            paused = false
            pausedUntil = nil
            log("Auto-start is back on")
        }
        if now.timeIntervalSince(lastUpdateCheck) >= 7 * 86400, current == nil, processing.isEmpty {
            lastUpdateCheck = now
            checkForUpdates(quietly: true)
        }
        if now.timeIntervalSince(lastDigestCheck) >= 600 {
            lastDigestCheck = now
            checkWeeklyDigest()
        }
        if let at = recoverAt, now >= at, current == nil, processing.isEmpty, !backfill.running, !mailSyncRunning,
           !updating, BackupModel.shared.working == nil {
            recoverAt = nil
            recoverUnfinished()
        }
        if now >= meaningAt, current == nil, processing.isEmpty, recoverStarted == nil, !backfill.running, !mailSyncRunning,
           !updating, !setup.downloading, BackupModel.shared.working == nil {
            prepareMeaning()
        }
        if config.mailSync, recoverStarted == nil, !updating, BackupModel.shared.working == nil, now.timeIntervalSince(lastMailSync) >= 900, current == nil, processing.isEmpty {
            lastMailSync = now
            syncMail()
        }
        if now.timeIntervalSince(lastCalendarCheck) >= 60 {
            lastCalendarCheck = now
            announceUpcomingMeetings()
        }
        let inUse = meetingAppUsingMic(audioProcesses())

        if let inUse {
            if micActiveSince == nil {
                micActiveSince = now
                log("\(inUse.app.name) opened the microphone")
            }
            activeApp = inUse.app
            micLastSeen = now
        } else if micActiveSince != nil {
            micActiveSince = nil
            log("\(activeApp?.name ?? "Meeting app") released the microphone")
        }
        let micActive = inUse != nil

        let releasedLongEnough: Bool = {
            guard !micActive, let last = micLastSeen else { return !micActive }
            return now.timeIntervalSince(last) >= config.stopGraceSeconds
        }()

        if let session = current {
            if config.useWindowTitles, now.timeIntervalSince(session.lastTitleSample) >= 15 {
                sampleMeetingTitle(session)
            }
            if session.automatic && releasedLongEnough {
                stopRecording(reason: "\(session.appName) released the mic for \(Int(config.stopGraceSeconds))s")
            }
        } else {
            if releasedLongEnough, skipCurrentCall {
                skipCurrentCall = false
                log("Call ended; auto-start is back on")
            }
            if let inUse, !paused, !skipCurrentCall, let since = micActiveSince,
               now.timeIntervalSince(since) >= config.startDebounceSeconds {
                startRecording(app: inUse.app, automatic: true)
            }
        }
        updateUI()
    }

    // MARK: Start / stop

    func startRecording(app: MeetingApp?, automatic: Bool, kind: String = "call") {
        guard current == nil else { return }
        let exe = config.ownscribeCommand
        guard FileManager.default.isExecutableFile(atPath: exe) else {
            log("ownscribe not found at \(exe)")
            notify("TeamsWatcher", "ownscribe not found at \(exe). \(pauseAfterFailure())")
            updateUI()
            return
        }

        var args = config.extraArgs
        args.append(config.saveRecording ? "--keep-recording" : "--no-keep-recording")
        args.append(config.createSummary ? "--summarize" : "--no-summarize")
        if kind != "call" { args += ["--kind", kind] }
        let appOnly = kind == "call" && config.captureAppAudioOnly && !(app?.bundlePrefixes.isEmpty ?? true)
        if appOnly, let app {
            for prefix in app.bundlePrefixes { args += [config.appFlag, prefix] }
        }
        let appName = kind == "room" ? "In-person meeting" : kind == "memo" ? "Voice memo" : app?.name ?? "Meeting"

        try? FileManager.default.createDirectory(atPath: logDirectory, withIntermediateDirectories: true)
        let stamp = stampFormatter.string(from: Date())
        let sessionLog = URL(fileURLWithPath: logDirectory).appendingPathComponent("ownscribe-\(stamp).log")
        let resultURL = URL(fileURLWithPath: logDirectory).appendingPathComponent("result-\(stamp).json")
        let optionsURL = URL(fileURLWithPath: logDirectory).appendingPathComponent("options-\(stamp).json")

        // `script` gives ownscribe a pseudo-terminal so its TUI and Ctrl+C handling behave
        // exactly as in Terminal, and records the session output to a log file.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        process.arguments = ["-q", sessionLog.path, exe] + args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["TERM"] = "xterm-256color"
        env["OWNSCRIBE_RESULT_FILE"] = resultURL.path
        env["OWNSCRIBE_SOURCE_APP"] = appName
        env["OWNSCRIBE_OPTIONS_FILE"] = optionsURL.path
        // If TeamsWatcher goes away, the recording stops and is written up instead of running on.
        env["OWNSCRIBE_WATCH_PID"] = String(ProcessInfo.processInfo.processIdentifier)
        var liveServer: LiveAudioServer?
        if #available(macOS 26, *), let server = LiveAudioServer() {
            let controller = live
            server.onAudio = { source, samples in controller.feed(source: source, samples: samples) }
            env["OWNSCRIBE_LIVE_SOCKET"] = server.path
            liveServer = server
        }
        process.environment = env
        let stdinPipe = Pipe() // held open so `script` never sends EOF to ownscribe
        process.standardInput = stdinPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let session = Session(process: process, stdinPipe: stdinPipe, logURL: sessionLog, resultURL: resultURL,
                              optionsURL: optionsURL, automatic: automatic, appName: appName, appOnly: appOnly)
        session.appBundlePrefixes = kind == "call" ? app?.bundlePrefixes ?? [] : []
        session.liveServer = liveServer
        session.kind = kind
        if kind == "call", config.useCalendar {
            session.calendarCandidates = eventKit.candidates(at: session.started)
            if session.calendarCandidates.isEmpty { log("Calendar: no meeting around now") }
            for event in session.calendarCandidates {
                log("Calendar: \(event.title) with \(event.attendees.count) invited\(event.isOnline ? "" : ", no online link")")
            }
        }
        session.writeOptions(saveRecording: config.saveRecording, createSummary: config.createSummary)
        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            DispatchQueue.main.async { self?.sessionEnded(session, status: status) }
        }

        do {
            try process.run()
        } catch {
            liveServer?.stop()
            log("Failed to launch ownscribe: \(error)")
            notify("TeamsWatcher", "Couldn't launch ownscribe. See the log.")
            return
        }

        current = session
        backfill.pauseForCall()
        makeWayForCall()
        stopMailForCall()
        if #available(macOS 26, *) {
            live.recordingStarted(at: session.started)
            if config.liveCaptions { live.show() }
        }
        libraryModel?.liveTitle = session.meetingTitle
        libraryModel?.liveStarted = session.started
        libraryModel?.liveActive = true
        // Live captions and notes stay out of screen sharing while a call is recorded.
        libraryWindow?.sharingType = Privacy.sharing
        if #available(macOS 26, *) { live.model.meetingTitle = session.meetingTitle }
        sampleMeetingTitle(session)
        showBriefIfAny(session)
        log("Started ownscribe (\(automatic ? "auto" : "manual"), \(appName)) args=\(args) log=\(sessionLog.lastPathComponent)")
        if kind == "room" {
            notify("Recording in-person meeting", "Listening on the Mac's mic. Stop from the menu bar when you're done.")
        } else if kind == "memo" {
            notify("Recording voice memo", "Go ahead. Stop from the menu bar when you're done.")
        } else {
            notify("Recording \(appName) call",
                   appOnly ? "Capturing \(appName) audio + your mic." : "Capturing all system audio + your mic.")
        }
        updateUI()
    }

    func stopRecording(reason: String) {
        guard let session = current else { return }
        // Last look at the meeting window; ownscribe reads the options once recording stops.
        sampleMeetingTitle(session)
        writeOptions(session)
        let scriptPID = session.process.processIdentifier
        // ownscribe runs as the session leader of the pty, so signalling its process
        // group is the same as pressing Ctrl+C in Terminal.
        if let child = childPIDs(of: scriptPID).first {
            if killpg(child, SIGINT) != 0 { kill(child, SIGINT) }
        } else {
            kill(scriptPID, SIGINT)
        }
        current = nil
        endLiveCaptions(session)
        processing.append(session)
        log("Stop requested: \(reason)")
        if session.discard {
            notify("Call discarded", "Nothing was saved.")
        } else if skipCurrentCall {
            notify("Recording stopped",
                   "Transcribing what was recorded. Auto-start resumes after this call ends.")
        } else {
            notify(session.kind == "call" ? "\(session.appName) call ended" : "\(session.appName) stopped",
                   "Transcribing and summarizing locally…")
        }
        updateUI()
    }

    func sessionEnded(_ session: Session, status: Int32) {
        try? session.stdinPipe.fileHandleForWriting.close()
        let runtime = Date().timeIntervalSince(session.started)

        if current === session {
            // ownscribe stopped by itself (silence timeout or error).
            current = nil
            endLiveCaptions(session)
            if runtime < 60 {
                try? FileManager.default.removeItem(at: session.optionsURL)
                try? FileManager.default.removeItem(at: session.resultURL)
                recoverSoon()
                resumeBackfillSoon()
                log("ownscribe exited after \(Int(runtime))s with status \(status)")
                notify("ownscribe stopped unexpectedly",
                       "\(pauseAfterFailure()) Click to see the log.", open: session.logURL.path)
                updateUI()
                return
            }
            log("ownscribe stopped on its own after \(Int(runtime))s (status \(status))")
        }

        processing.removeAll { $0 === session }
        if runtime >= 60 { failuresInARow = 0 }
        let results = session.results()
        try? FileManager.default.removeItem(at: session.resultURL)
        try? FileManager.default.removeItem(at: session.optionsURL)
        log("ownscribe finished with status \(status); results=\(results); log=\(session.logURL.lastPathComponent)")
        reloadLibraryIfOpen()
        refreshReviewCounts()
        if status != 0 { recoverSoon() }  // whatever was recorded is still there
        if current == nil && processing.isEmpty { resumeBackfillSoon() }
        meaningAt = min(meaningAt, Date().addingTimeInterval(60))
        if results["waiting"] == "models" {
            log("Waiting for the AI models before writing up a call")
            if setup.downloading {
                notify("Call saved", "It's written up as soon as the AI models are downloaded.", openToday: false)
            } else {
                notify("Call saved", "To write it up, download the AI models in Setup.", openToday: false)
                NotificationCenter.default.post(name: .twShowSetup, object: nil)
            }
            updateUI()
            return
        }
        if session.discard || results["discarded"] == "1" {
            updateUI()
            return
        }
        if results["discarded"] == "short" {
            log("Short call with almost nothing said: moved to the Trash")
            updateUI()
            return
        }

        // The recording's folder, with its notes file selected (or the next best file).
        let notes = results["notes"] ?? results["summary"] ?? results["transcript"] ?? results["output_dir"]
        if status == 0, results["system_audio"] == "silent", results["speech"] == "none" {
            notify("No audio was captured",
                   "Nothing from the call reached the recorder. Check Screen & System Audio Recording permission for TeamsWatcher.",
                   open: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        } else if status == 0, results["speech"] == "none" {
            notify("No speech was detected", "Nothing was transcribed. Click to see the log.", open: session.logURL.path)
        } else if status == 0, let notes {
            // The folder carries the date, time and title; the file is just Notes.md.
            let folder = (notes as NSString).deletingLastPathComponent
            let name = (folder as NSString).lastPathComponent
            let speakersFolder = results["speakers"].map { ($0 as NSString).deletingLastPathComponent }
            if let speakersFolder { latestSpeakersFolder = speakersFolder }
            let unnamed = Int(results["unnamed_speakers"] ?? "") ?? 0
            if results["system_audio"] == "silent" {
                notify("Meeting notes ready (your mic only)",
                       "No call audio was captured; check Screen & System Audio Recording permission. Click to show \(name)",
                       open: notes, reveal: true)
            } else if unnamed > 0, let speakersFolder {
                let voices = unnamed == 1 ? "1 voice" : "\(unnamed) voices"
                notify("Meeting notes ready", "\(name): \(voices) to name. Click to name them.",
                       open: notes, reveal: true, nameSpeakersIn: speakersFolder, meeting: folder)
            } else {
                notify("Meeting notes ready", "Click to show \(name) in Finder", open: notes, reveal: true,
                       meeting: folder)
            }
        } else if status == 0 {
            notify("Meeting notes ready", "Saved in \(config.transcriptsDir)", open: expand(config.transcriptsDir))
        } else {
            notify("ownscribe exited with an error", "Click to see the log.", open: session.logURL.path)
        }
        updateUI()
    }

    /// Holds auto-start for 2, then 10, then 30 minutes, so a recorder that won't start isn't tried over and
    /// over, and one bad start doesn't cost you every later call. Returns what to say about it.
    private func pauseAfterFailure() -> String {
        failuresInARow += 1
        if paused && pausedUntil == nil { return "Auto-start is paused." }  // you paused it: that stays
        let until = Date().addingTimeInterval([120, 600, 1800][min(failuresInARow, 3) - 1])
        paused = true
        pausedUntil = max(until, pausedUntil ?? until)
        let back = clockFormatter.string(from: pausedUntil ?? until)
        log("Auto-start waits until \(back)")
        return "Auto-start tries again at \(back)."
    }

    private func resumeBackfillSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.backfill.resumeAfterCall() }
    }

    // MARK: Calls that were cut off

    private func recoverSoon() {
        recoverAt = Date().addingTimeInterval(60)
    }

    /// A call started: finishing an earlier one waits until it's processed.
    private func makeWayForCall() {
        if let meaningRun, meaningRun.isRunning { meaningRun.terminate() }  // carries on from there afterwards
        guard recoverStarted != nil else { return }
        recoverSoon()
        if let recovery, recovery.isRunning { recovery.terminate() }
    }

    /// Reads new calls and emails for searching by meaning in Ask, and gets its model the first time.
    /// Done in a second when there's nothing new.
    func prepareMeaning() {
        guard !meaningRunning else { return }
        meaningAt = Date().addingTimeInterval(6 * 3600)  // sooner after a call
        // Not before the models that calls need.
        guard bundledOwnscribe == nil || SetupModelFile.forThisMac.allSatisfy({ $0.ready }) else { return }
        meaningRunning = true
        OwnscribeJSON.run(config.ownscribeCommand, ["meaning", "--download", "--json"], started: { [weak self] process in
            guard let self else { return }
            self.meaningRun = process
            if self.current != nil { process.terminate() }
        }) { [weak self] data in
            guard let self else { return }
            self.meaningRunning = false
            self.meaningRun = nil
            let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            if let read = object?["read"] as? Int {
                if read > 0 { log("Search by meaning: \(read) new passages read") }
            } else {
                log("Search by meaning: stopped before it was done")
                self.meaningAt = min(self.meaningAt, Date().addingTimeInterval(1800))
            }
        }
    }

    /// A backup was put back: everything on screen comes from what's on disk now.
    func backupRestored() {
        reloadConfig()
        settingsModel.revert(to: config)
        loadTranscriptionSettings()
        libraryModel?.rootPath = expand(config.transcriptsDir)
        reloadLibraryIfOpen()
        refreshReviewCounts()
        MyName.refresh(config.ownscribeCommand)
        meaningAt = Date().addingTimeInterval(30)
    }

    /// Writes up recordings that were cut off (the Mac restarted, something crashed): `ownscribe recover`.
    /// Done in a second when there are none.
    func recoverUnfinished() {
        let exe = config.ownscribeCommand
        guard recoverStarted == nil, FileManager.default.isExecutableFile(atPath: exe) else { return }
        recoverStarted = Date()
        OwnscribeJSON.run(exe, ["recover", "--json"], started: { [weak self] process in
            guard let self else { return }
            self.recovery = process
            if self.current != nil { self.makeWayForCall() }  // it started in the meantime
        }) { [weak self] data in
            guard let self else { return }
            self.recoverStarted = nil
            self.recovery = nil
            self.meaningAt = min(self.meaningAt, Date().addingTimeInterval(60))
            let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let rows = object?["recordings"] as? [[String: Any]] ?? []
            if data == nil { log("Looking for calls that were cut off: stopped before it was done") }
            guard data == nil || !rows.isEmpty else { return }
            self.reloadLibraryIfOpen()
            self.refreshReviewCounts()
            self.tellRecovered(rows)
        }
    }

    /// One notification for what was finished and one for what couldn't be; the rest only goes in the log.
    private func tellRecovered(_ rows: [[String: Any]]) {
        for row in rows {
            log("Cut-off call \(row["status"] as? String ?? "?"): \(row["folder"] as? String ?? "") \(row["error"] as? String ?? "")")
        }
        func folders(_ status: String) -> [String] {
            rows.filter { $0["status"] as? String == status }.compactMap { $0["folder"] as? String }
        }
        func title(_ folder: String) -> String {
            let name = (folder as NSString).lastPathComponent
            return FolderNames.parse(name)?.1 ?? name
        }
        let finished = folders("finished"), failed = folders("failed")
        if let first = finished.first {
            notify(finished.count == 1 ? "A call that was cut off is written up"
                                       : "\(finished.count) calls that were cut off are written up",
                   finished.map(title).joined(separator: ", "), open: first, reveal: true,
                   meeting: finished.count == 1 ? first : nil)
        }
        if let first = failed.first {
            notify(failed.count == 1 ? "A call that was cut off couldn't be written up"
                                     : "\(failed.count) calls that were cut off couldn't be written up",
                   failed.map(title).joined(separator: ", ")
                       + ". The recording is kept, and it's tried again when TeamsWatcher next opens.",
                   open: first, reveal: true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // What it was on is picked up again next time.
        if let recovery, recovery.isRunning { recovery.terminate() }
        if let meaningRun, meaningRun.isRunning { meaningRun.terminate() }
    }

    // MARK: Menu actions

    @objc func manualStart() {
        let inUse = meetingAppUsingMic(audioProcesses())
        // Started during a call (for example after stopping it earlier): it still stops by
        // itself when the call ends. With no call, it records until you stop it.
        startRecording(app: inUse?.app, automatic: inUse != nil)
    }

    @objc func recordRoom() {
        startRecording(app: nil, automatic: false, kind: "room")
    }

    @objc func recordMemo() {
        startRecording(app: nil, automatic: false, kind: "memo")
    }

    /// Stopping by hand during a call means "enough for this call": auto-start waits until
    /// the meeting app releases the mic. Start Recording Now still works in the meantime.
    @objc func manualStop() {
        // A recording the call started counts as "during the call" even if the app has
        // briefly let go of the mic (some apps do while you're muted).
        let duringCall = current?.kind == "call" && (micActiveSince != nil || current?.automatic == true)
        if duringCall { skipCurrentCall = true }
        stopRecording(reason: duringCall ? "stopped from menu; not restarting until this call ends" : "stopped from menu")
    }

    @objc func skipCall() {
        skipCurrentCall = true
        if current != nil { stopRecording(reason: "skip this call") }
        log("Skipping current call until the app releases the mic")
        updateUI()
    }

    /// Stops the call and deletes it: nothing is transcribed or kept.
    @objc func discardCall() {
        guard let session = current else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Discard this call?"
        alert.informativeText = "Recording stops and what was recorded is deleted. Nothing is transcribed or saved."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn, current === session else { return }
        session.discard = true
        if session.kind == "call" && (micActiveSince != nil || session.automatic) { skipCurrentCall = true }
        stopRecording(reason: "discarded from menu")
    }

    /// Pause Auto-Start › For 1 Hour (1), Until Tomorrow (2), Until I Turn It Back On (3).
    @objc func pauseForPeriod(_ sender: NSMenuItem) {
        paused = true
        switch sender.tag {
        case 1: pausedUntil = Date().addingTimeInterval(3600)
        case 2: pausedUntil = Calendar.current.startOfDay(for: Date().addingTimeInterval(86400)).addingTimeInterval(7 * 3600)
        default: pausedUntil = nil
        }
        log("Auto-start paused" + (pausedUntil.map { " until \($0)" } ?? ""))
        updateUI()
    }

    @objc func resumeAutoStart() {
        paused = false
        pausedUntil = nil
        skipCurrentCall = false
        log("Auto-start resumed")
        updateUI()
    }

    func menuWillOpen(_ menu: NSMenu) {
        updateUI()
        if current == nil { refreshReviewCounts() }
    }

    @objc func toggleSaveRecording() {
        config.saveRecording.toggle()
        optionsChanged()
    }

    @objc func toggleCreateSummary() {
        config.createSummary.toggle()
        optionsChanged()
    }

    /// Saves the toggles; a call still being recorded picks them up when it stops.
    func optionsChanged() {
        saveConfig(config)
        if let current { writeOptions(current) }
        settingsModel.load(from: config)
        log("Save Recording \(config.saveRecording ? "on" : "off"), Create Summary \(config.createSummary ? "on" : "off")")
        updateUI()
    }

    func writeOptions(_ session: Session) {
        session.writeOptions(saveRecording: config.saveRecording, createSummary: config.createSummary)
    }

    // MARK: Meeting title and bookmarks

    /// Reads the meeting app's window titles and counts the meeting names found.
    func sampleMeetingTitle(_ session: Session) {
        session.lastTitleSample = Date()
        guard config.useWindowTitles, !session.appBundlePrefixes.isEmpty else { return }
        let titles = windowTitles(bundlePrefixes: session.appBundlePrefixes)
        let candidates = Set(titles.compactMap { meetingTitle(fromWindowTitle: $0, appName: session.appName) })
        let before = session.meetingTitle
        for candidate in candidates { session.titleVotes[candidate, default: 0] += 1 }
        if session.meetingTitle != before {
            libraryModel?.liveTitle = session.meetingTitle
            if #available(macOS 26, *) { live.model.meetingTitle = session.meetingTitle }
            log("Meeting title: \(session.meetingTitle ?? "-") (\(session.appName) windows: \(titles))")
            writeOptions(session)
            updateUI()
            showBriefIfAny(session)
        }
    }

    /// The first time a call's title is known: a notification with what happened last time
    /// in a meeting of that name (the live page shows it all).
    func showBriefIfAny(_ session: Session) {
        guard config.briefAtCallStart, !session.briefChecked, let title = session.meetingTitle else { return }
        session.briefChecked = true
        Brief.load(config.ownscribeCommand, title: title, before: session.started) { [weak self] brief in
            guard let self, let brief, self.current === session else { return }
            log("Brief for \(title): last time \(brief.last.started)")
            self.notify("Before \(title)", brief.oneLine, openLive: true)
        }
    }

    func registerHotKey() {
        hotKey = nil
        askHotKey = nil
        if config.bookmarkShortcut {
            hotKey = HotKey(keyCode: kVK_ANSI_B, modifiers: controlKey | optionKey, id: 1) { [weak self] in
                self?.bookmarkMoment()
            }
            if hotKey == nil { log("Couldn't register the \(bookmarkShortcutLabel) bookmark shortcut (another app may use it)") }
        }
        if config.quickAskShortcut {
            askHotKey = HotKey(keyCode: kVK_ANSI_A, modifiers: controlKey | optionKey, id: 2) { [weak self] in
                self?.openAsk()
            }
            if askHotKey == nil { log("Couldn't register the \(quickAskShortcutLabel) Ask shortcut (another app may use it)") }
        }
        searchHotKey = nil
        draftHotKey = nil
        dictationHotKey = nil
        polishHotKey = nil
        quickAddHotKey = nil
        if config.quickAddShortcut {
            quickAddHotKey = HotKey(keyCode: kVK_ANSI_T, modifiers: controlKey | optionKey, id: 7) { [weak self] in
                self?.openQuickAdd()
            }
            if quickAddHotKey == nil { log("Couldn't register the \(quickAddShortcutLabel) quick add shortcut (another app may use it)") }
        }
        if config.quickSearchShortcut {
            searchHotKey = HotKey(keyCode: kVK_Space, modifiers: controlKey | shiftKey, id: 3) { [weak self] in
                self?.toggleQuickSearch()
            }
            if searchHotKey == nil { log("Couldn't register the \(quickSearchShortcutLabel) search shortcut (another app may use it)") }
        }
        if config.draftShortcut {
            draftHotKey = HotKey(keyCode: kVK_ANSI_W, modifiers: controlKey | shiftKey, id: 4) { [weak self] in
                self?.openDrafter()
            }
            if draftHotKey == nil { log("Couldn't register the \(draftShortcutLabel) draft shortcut (another app may use it)") }
        }
        if #available(macOS 26, *), config.dictationShortcut {
            dictationHotKey = HotKey(keyCode: kVK_ANSI_D, modifiers: controlKey | optionKey, id: 5,
                                     released: { [weak self] in self?.dictation.keyUp() }) { [weak self] in
                self?.dictation.keyDown(polish: false)
            }
            if dictationHotKey == nil { log("Couldn't register the \(dictationShortcutLabel) dictation shortcut (another app may use it)") }
            polishHotKey = HotKey(keyCode: kVK_ANSI_D, modifiers: controlKey | optionKey | shiftKey, id: 6,
                                  released: { [weak self] in self?.dictation.keyUp() }) { [weak self] in
                self?.dictation.keyDown(polish: true)
            }
            if polishHotKey == nil { log("Couldn't register the \(polishShortcutLabel) dictate-and-polish shortcut") }
        }
    }

    @available(macOS 26, *)
    var dictation: DictationController {
        if let existing = dictationController as? DictationController {
            existing.language = config.liveLanguage
            existing.ownscribePath = config.ownscribeCommand
            return existing
        }
        let controller = DictationController()
        controller.language = config.liveLanguage
        controller.ownscribePath = config.ownscribeCommand
        dictationController = controller
        return controller
    }

    // MARK: Search, drafts

    @objc func toggleQuickSearch() {
        let search = quickSearch
        search.rootPath = expand(config.transcriptsDir)
        search.commands = { [weak self] in self?.quickCommands() ?? [] }
        search.openMeeting = { [weak self] id, at, summary in
            guard let self else { return }
            self.openLibrary()
            guard let model = self.libraryModel else { return }
            let show = {
                if summary { model.selection = id; model.tab = .summary } else { model.show(meetingID: id, at: at) }
            }
            // A meeting newer than the window's list needs the list reloaded first.
            if model.meetings.contains(where: { $0.id == id }) { show() } else { model.reload(then: show) }
        }
        search.ask = { [weak self] question in self?.openAsk(question: question) }
        search.model.projects = { [weak self] in
            Dictionary((self?.libraryModel?.insights.entries ?? []).map { ($0.folder, $0.project ?? "") },
                       uniquingKeysWith: { a, _ in a })
        }
        search.toggle()
    }

    /// The commands ⌃⇧Space offers, for what's possible right now.
    func quickCommands() -> [QuickCommand] {
        var list: [QuickCommand] = []
        if current == nil {
            list.append(QuickCommand(title: "Start Recording", symbol: "record.circle", keywords: "record now start call meeting") {
                [weak self] in self?.manualStart()
            })
            list.append(QuickCommand(title: "Record Voice Memo", symbol: "mic", keywords: "memo voice note dictate") {
                [weak self] in self?.recordMemo()
            })
        } else {
            list.append(QuickCommand(title: "Stop and Transcribe", symbol: "stop.circle", keywords: "stop end finish recording") {
                [weak self] in self?.manualStop()
            })
            list.append(QuickCommand(title: "Bookmark This Moment", symbol: "bookmark", keywords: "bookmark mark flag important") {
                [weak self] in self?.bookmarkMoment()
            })
            if #available(macOS 26, *) {
                list.append(QuickCommand(title: "Live Captions", symbol: "captions.bubble", keywords: "live captions subtitles") {
                    [weak self] in self?.live.show()
                })
            }
        }
        list += [
            QuickCommand(title: "Home", symbol: "house", keywords: "home today calendar next due projects overview") { [weak self] in
                self?.openLibrary()
                self?.libraryModel?.selection = LibraryModel.homeID
            },
            QuickCommand(title: "I Owe", symbol: "checklist", keywords: "i owe action items tasks todo commitments") {
                [weak self] in
                self?.openLibrary()
                self?.libraryModel?.selection = LibraryModel.actionsID
            },
            QuickCommand(title: "Waiting On", symbol: "hourglass", keywords: "waiting on owed to me others commitments") {
                [weak self] in
                self?.openLibrary()
                self?.libraryModel?.selection = LibraryModel.waitingID
            },
            QuickCommand(title: "Add a Commitment", symbol: "plus.circle", keywords: "add commitment task todo owe quick") {
                [weak self] in self?.openQuickAdd()
            },
            QuickCommand(title: "Open TeamsWatcher", symbol: "macwindow", keywords: "open window library meetings") {
                [weak self] in self?.openLibrary()
            },
            QuickCommand(title: "Weekly Update", symbol: "calendar", keywords: "weekly update digest week summary status") {
                [weak self] in self?.openDigest()
            },
            QuickCommand(title: "Draft a Reply", symbol: "square.and.pencil", keywords: "draft reply email write rewrite") {
                [weak self] in self?.openDrafter(useClipboard: true)
            },
            QuickCommand(title: "Settings", symbol: "gearshape", keywords: "settings preferences options") {
                [weak self] in self?.openSettings()
            },
        ]
        return list
    }

    /// ⌃⌥T: add a commitment from any app.
    func openQuickAdd() {
        let quickAdd = self.quickAdd
        quickAdd.rootPath = expand(config.transcriptsDir)
        quickAdd.projects = { [weak self] in self?.libraryModel?.knownProjects ?? ProjectsFile.names.sorted() }
        quickAdd.myName = { LibraryModel.myName }
        quickAdd.added = { [weak self] in self?.libraryModel?.reload() }
        quickAdd.toggle()
    }

    /// ⌃⇧W: the selected text (or, when TeamsWatcher may not read it, what was copied) goes
    /// into the draft panel, which drafts a reply from your meetings.
    func openDrafter(useClipboard: Bool = false) {
        let drafter = self.drafter
        drafter.ownscribePath = config.ownscribeCommand
        drafter.openMeeting = { [weak self] folder, at in
            guard let self else { return }
            self.openLibrary()
            guard let model = self.libraryModel else { return }
            let show = { model.show(meetingID: folder, at: at) }
            if model.meetings.contains(where: { $0.id == folder }) { show() } else { model.reload(then: show) }
        }
        drafter.open(useClipboard: useClipboard)
    }

    @objc func bookmarkMoment() {
        guard let session = current else {
            NSSound.beep()
            return
        }
        let now = Date()
        if let last = session.bookmarks.last, now.timeIntervalSince(last) < 3 { return } // double press
        session.bookmarks.append(now)
        writeOptions(session)
        let offset = Int(now.timeIntervalSince(session.started))
        log("Bookmark \(session.bookmarks.count) at \(offset / 60):\(String(format: "%02d", offset % 60))")
        NSSound(named: "Tink")?.play()
        bookmarkFlashUntil = now.addingTimeInterval(1.5)
        updateUI()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.updateUI() }
    }

    // MARK: Meetings window

    @objc func openLibrary() {
        let model = libraryModel ?? LibraryModel()
        model.rootPath = expand(config.transcriptsDir)
        model.ownscribePath = config.ownscribeCommand
        model.openNotes = { [weak self] folder in self?.openNotes(in: folder) }
        model.notify = { [weak self] title, body in self?.notify(title, body, openToday: true) }
        model.openSettings = { [weak self] in
            UserDefaults.standard.set(SettingsPage.notes.rawValue, forKey: "settingsPage")
            self?.openSettings()
        }
        settingsModel.load(from: config)
        model.settings = settingsModel
        if model.settingsView == nil {
            model.settingsView = { [weak self] in self?.settingsPage() ?? AnyView(EmptyView()) }
        }
        if #available(macOS 26, *), model.liveView == nil {
            model.liveView = { [weak self] in
                guard let self else { return AnyView(EmptyView()) }
                let controller = self.live
                return AnyView(LiveCallPage(
                    model: controller.model,
                    companion: controller.companion,
                    popOut: { [weak self] in self?.live.show() },
                    bookmark: { [weak self] in self?.bookmarkMoment() },
                    onVisible: { [weak self] visible in self?.live.setPageVisible(visible) }))
            }
        }
        model.liveActive = current != nil
        model.liveTitle = current?.meetingTitle
        model.liveStarted = current?.started
        model.eventKit = eventKit
        model.calendarEnabled = config.useCalendar
        libraryModel = model
        model.reload()
        let window = libraryWindow ?? {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            let content = DropHostingView(rootView: LibraryView(model: model).themed())
            content.sceneBridgingOptions = .all  // the toolbar and title, as with a hosting controller
            content.onEmails = { [weak model] urls in model?.fileEmails(urls) }
            content.onMedia = { [weak model] urls in model?.importFiles(urls) }
            w.contentView = content
            w.title = "TeamsWatcher"
            w.isReleasedWhenClosed = false
            w.collectionBehavior.insert(.fullScreenPrimary)
            w.setContentSize(NSSize(width: 1080, height: 720))
            w.setFrameAutosaveName("TeamsWatcherLibrary")
            if !w.setFrameUsingName("TeamsWatcherLibrary") { w.center() }
            return w
        }()
        window.sharingType = current != nil ? Privacy.sharing : .readOnly
        libraryWindow = window
        bringForward(window)
    }

    /// Shows *window* in front of other apps' windows. A click in the menu bar icon's menu doesn't make
    /// this the active app, and macOS may turn down a menu bar app that asks, leaving the window behind.
    func bringForward(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        updateDockIcon()  // an app in the Dock may come forward
        NSApp.activate()
        DispatchQueue.main.async {  // once the menu has closed
            guard !NSApp.isActive, window.isVisible else { return }
            NSRunningApplication.current.activate(options: .activateAllWindows)
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Opens the TeamsWatcher window on the live call page.
    func openLiveInLibrary() {
        openLibrary()
        if current != nil { libraryModel?.selection = LibraryModel.liveID }
    }

    /// Opens the TeamsWatcher window on the week across all meetings (Project Status › Weekly Update).
    func openDigest() {
        openLibrary()
        UserDefaults.standard.set("Weekly Update", forKey: "statusTab")
        UserDefaults.standard.set("all", forKey: "updateScope")
        libraryModel?.selection = LibraryModel.projectID
    }

    /// A call started: a Mail check under way stops, so the local model is free for the call. What it
    /// filed is saved as it goes, and the rest waits until the call is processed.
    private func stopMailForCall() {
        guard mailSyncRunning else { return }
        mailStoppedForCall = true
        guard let run = mailRun, run.isRunning else { return }  // not started yet: stopped when it is
        run.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {  // busy in the model, and didn't notice
            if run.isRunning { run.terminate() }
        }
    }

    /// Files new emails from Apple Mail under their projects (ownscribe email sync). Quiet unless
    /// something was filed, or Full Disk Access is missing (said once a day).
    func syncMail() {
        guard !mailSyncRunning else { return }
        mailSyncRunning = true
        OwnscribeJSON.run(config.ownscribeCommand, ["email", "sync", "--days", String(config.mailDays), "--json"],
                          timeout: 3600, started: { [weak self] process in
            guard let self else { return }
            self.mailRun = process
            if self.current != nil { self.stopMailForCall() }  // a call started in the meantime
        }) { [weak self] data in
            guard let self else { return }
            self.mailSyncRunning = false
            self.mailRun = nil
            let stopped = self.mailStoppedForCall
            self.mailStoppedForCall = false
            if data == nil, stopped {
                log("Mail check stopped for the call; it carries on afterwards")
                self.lastMailSync = .distantPast
                return
            }
            guard let data, let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                log("Mail sync failed")
                return
            }
            if result["error"] as? String == "full_disk_access" {
                let key = "mailAccessWarned"
                let today = DigestModel.dayString(Date())
                if UserDefaults.standard.string(forKey: key) != today {
                    UserDefaults.standard.set(today, forKey: key)
                    self.notify("Can't read Mail yet",
                                "Allow TeamsWatcher in System Settings › Privacy & Security › Full Disk Access to file your emails.")
                }
                return
            }
            let filed = result["filed"] as? [[String: Any]] ?? []
            for row in filed {
                let project = (row["project"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "No project"
                self.mailFiled[project, default: 0] += 1
            }
            let left = result["left"] as? Int ?? 0
            if !filed.isEmpty || left > 0 { log("Mail sync filed \(filed.count), \(left) left to look at") }
            if filed.isEmpty { self.libraryModel?.reloadUnsorted() } else { self.libraryModel?.reload() }
            if left > 0 {  // more in a minute, or at once with a new limit
                if self.lastMailSync != .distantPast { self.lastMailSync = Date().addingTimeInterval(-840) }
                return
            }
            let total = self.mailFiled.values.reduce(0, +)
            guard total > 0 else { return }
            let parts = self.mailFiled.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }
            self.mailFiled = [:]
            self.notify(total == 1 ? "Filed 1 email" : "Filed \(total) emails", parts.joined(separator: " · "))
        }
    }

    /// Friday from 4 pm: saves the week's digest (with highlights from the local model when
    /// summaries are on) and sends a notification, once a week. Waits while a call is recorded.
    func checkWeeklyDigest() {
        guard config.weeklyDigest, current == nil, processing.isEmpty else { return }
        let now = Date()
        let calendar = Calendar.current
        guard calendar.component(.weekday, from: now) == 6, calendar.component(.hour, from: now) >= 16 else { return }
        let week = DigestModel.dayString(DigestModel.monday(of: now))
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "lastWeeklyDigest") != week else { return }
        defaults.set(week, forKey: "lastWeeklyDigest")
        var args = ["digest", "--week", week, "--save", "--json"]
        if config.createSummary { args.insert("--highlights", at: 3) }
        log("Writing the weekly digest for \(week)")
        OwnscribeJSON.run(config.ownscribeCommand, args) { [weak self] data in
            guard let self else { return }
            guard let digest = OwnscribeJSON.decode(Digest.self, data) else {
                log("Couldn't write the weekly digest")
                return
            }
            guard !digest.meetings.isEmpty else { return }
            let count = digest.meetings.count
            var parts = ["\(count) meeting\(count == 1 ? "" : "s")"]
            if !digest.decisions.isEmpty { parts.append("\(digest.decisions.count) decisions") }
            if !digest.actions_open.isEmpty { parts.append("\(digest.actions_open.count) open items") }
            self.notify("Your week", parts.joined(separator: " · ") + ". Click to read it.", openDigest: true)
        }
    }

    /// About ten minutes before a calendar meeting: what's between you and the people in it, if anything.
    func announceUpcomingMeetings() {
        guard config.useCalendar, config.meetingReminders, current == nil else { return }
        let now = Date()
        upcoming = upcoming.filter { $0.value.end > now }
        for meeting in eventKit.meetings(from: now.addingTimeInterval(30), to: now.addingTimeInterval(10 * 60 + 30))
        where meeting.start > now.addingTimeInterval(30) && !announcedMeetings.contains(meeting.id) {
            announcedMeetings.insert(meeting.id)
            guard !meeting.attendees.isEmpty || meeting.isOnline else { continue }  // focus time, reminders to yourself
            Prep.load(config.ownscribeCommand, meeting) { [weak self] prep in
                guard let self, let prep else { return }
                let time = clockFormatter.string(from: meeting.start)
                self.upcoming[meeting.id] = meeting
                self.notify("\(meeting.title) at \(time)", prep.oneLine + ". Click to prepare.", prepare: meeting.id)
            }
        }
    }

    @objc func importRecording() {
        openLibrary()
        libraryModel?.chooseFilesToImport(memo: false)
    }

    /// Refreshes the meetings window after a recording is processed.
    func reloadLibraryIfOpen() {
        if let window = libraryWindow, window.isVisible { libraryModel?.reload() }
    }

    // MARK: Ask my meetings

    @objc func openAsk() { openAsk(question: nil) }

    /// Opens Ask My Meetings, asking *question* straight away when given.
    func openAsk(question: String?) {
        if let window = askWindow, window.isVisible {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            if let question { askModel?.ask(question) }
            return
        }
        let model = askModel ?? AskModel()
        model.ownscribePath = config.ownscribeCommand
        model.openSource = { [weak self] source in
            guard let self else { return }
            self.openLibrary()
            self.libraryModel?.reload { [weak self] in self?.libraryModel?.open(source) }
        }
        askModel = model
        let window = askWindow ?? {
            let w = NSWindow(contentViewController: NSHostingController(rootView: AskView(model: model).themed()))
            w.title = "Ask"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 620, height: 640))
            w.center()
            return w
        }()
        askWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if let question { model.ask(question) }
    }

    // MARK: Name speakers

    func chooseSpeakersRecording() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Name Speakers"
        panel.message = "Choose a recording's folder."
        panel.directoryURL = URL(fileURLWithPath: latestSpeakersFolder.map { ($0 as NSString).deletingLastPathComponent }
                                 ?? expand(config.transcriptsDir))
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openSpeakers(folder: url.path)
    }

    func openSpeakers(folder: String) {
        let model = speakersModel ?? SpeakersModel()
        model.ownscribePath = config.ownscribeCommand
        model.onSaved = { [weak self] folder in
            self?.latestSpeakersFolder = folder
            self?.updateUI()
        }
        model.load(folder: folder)
        speakersModel = model
        let window = speakersWindow ?? {
            let view = SpeakersView(
                model: model,
                openNotes: { [weak self] in self?.openNotes(in: model.folder) },
                chooseRecording: { [weak self] in self?.chooseSpeakersRecording() },
                close: { [weak self] in self?.speakersWindow?.close() })
            let w = NSWindow(contentViewController: NSHostingController(rootView: view.themed()))
            w.title = "Name Speakers"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 600, height: 620))
            w.center()
            return w
        }()
        speakersWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: Live Captions

    @available(macOS 26, *)
    var live: LiveCaptionsController {
        if let controller = liveCaptionsController as? LiveCaptionsController { return controller }
        let controller = LiveCaptionsController(language: config.liveLanguage, translateTo: config.liveTranslateTo)
        controller.onSettingsChanged = { [weak self] language, translateTo in
            guard let self else { return }
            self.config.liveLanguage = language
            self.config.liveTranslateTo = translateTo
            saveConfig(self.config)
            self.settingsModel.load(from: self.config)
        }
        controller.companion.ownscribePath = config.ownscribeCommand
        controller.keepDark = config.liveCaptionsDark
        controller.listenAllCall = config.liveListenAllCall
        controller.recallEnabled = config.liveRecall
        let firstName = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        controller.model.myNames = [firstName, NSUserName()].filter { $0.count > 1 }
        controller.model.onAsk = { [weak self, weak controller] ask in
            guard let self, let controller, !controller.pageVisible || !NSApp.isActive else { return }
            self.notify("Asked of you", ask.text, openLive: true)
        }
        controller.companion.onOpenMeeting = { [weak self] folder, seconds in
            self?.openLibrary()
            self?.libraryModel?.show(meetingID: folder, at: seconds)
        }
        controller.onOpenFull = { [weak self] in self?.openLiveInLibrary() }
        controller.onBookmark = { [weak self] in self?.bookmarkMoment() }
        controller.model.meetingTitle = current?.meetingTitle
        controller.model.invited = { [weak self] in self?.current?.attendees ?? [] }
        controller.model.onName = { [weak self] from, to, name in
            guard let self, let session = self.current else { return false }
            session.namedMoments.append((from, to, name))
            self.writeOptions(session)
            return true
        }
        controller.companion.onNote = { [weak self] at, text in
            guard let self, let session = self.current else { return false }
            session.notes.append((at, text))
            self.writeOptions(session)
            log("Note \(session.notes.count) at \(Int(at.timeIntervalSince(session.started)))s")
            return true
        }
        liveCaptionsController = controller
        return controller
    }

    /// Shows or hides the Live Captions panel; with Option held, opens the call in the
    /// TeamsWatcher window instead.
    @objc func toggleLiveCaptions() {
        guard #available(macOS 26, *) else { return }
        if current != nil, NSEvent.modifierFlags.contains(.option) {
            openLiveInLibrary()
        } else {
            live.toggle()
        }
        updateUI()
    }

    func endLiveCaptions(_ session: Session) {
        session.liveServer?.stop()
        session.liveServer = nil
        libraryModel?.liveActive = false
        libraryWindow?.sharingType = .readOnly
        if #available(macOS 26, *), let controller = liveCaptionsController as? LiveCaptionsController {
            controller.recordingEnded()
        }
    }

    func forgetAllVoices() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Forget all remembered voices?"
        alert.informativeText = "Later calls won't recognize anyone until you name them again. "
            + "Names already in your transcripts stay."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runShell("\"$TW_OWNSCRIBE\" voices forget --all", env: ["TW_OWNSCRIBE": config.ownscribeCommand]) { status, output in
            log("Forgot all voices (status \(status))")
            if status != 0 {
                self.showAlert("Couldn't forget the voices", output.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                self.showAlert("Remembered voices forgotten", "")
            }
        }
    }

    func openNotes(in folder: String) {
        let notes = ["Notes.md", "\((folder as NSString).lastPathComponent).md", "Transcript.md", "transcript.md"]
            .map { (folder as NSString).appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0) }
        if let notes { openInTextEditor(notes) } else { openOrReveal(folder, reveal: false) }
    }

    // MARK: Updates

    @objc func checkForUpdatesNow() { checkForUpdates(quietly: false) }

    /// With *quietly* (the weekly check), says nothing unless an update is available.
    func checkForUpdates(quietly: Bool = false) {
        guard !checkingForUpdates else { return }
        if InstallInfo.load().mode == "app" { return checkForRelease(quietly: quietly) }
        UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
        checkingForUpdates = true
        updateUI()
        let install = InstallInfo.load()
        runShell(updateCheckScript, env: ["TW_MODE": install.mode, "TW_DIR": install.dir ?? ""]) { status, output in
            self.checkingForUpdates = false
            self.updateUI()
            var values: [String: String] = [:]
            for line in output.split(separator: "\n") {
                if let eq = line.firstIndex(of: "=") {
                    values[String(line[..<eq])] = String(line[line.index(after: eq)...])
                        .trimmingCharacters(in: .whitespaces)
                }
            }
            if let error = values["ERROR"] ?? (status != 0 ? output.trimmingCharacters(in: .whitespacesAndNewlines) : nil) {
                log("Update check failed: \(error)")
                if quietly { return }
                self.showAlert("Couldn't check for updates", error.isEmpty ? "Unknown error (\(status))." : error)
                return
            }
            let installedVersion = values["CURRENT"].flatMap { $0.isEmpty ? nil : $0 }
            let latestVersion = values["LATEST"].flatMap { $0.isEmpty ? nil : $0 }
            if values["UNTRUSTED"] == "1" {
                if quietly { return }
                self.showTrustAlert()
                return
            }
            let available: String?
            if install.mode == "source" {
                let behind = Int(values["BEHIND"] ?? "0") ?? 0
                available = behind > 0 ? "\(behind) new commit\(behind == 1 ? "" : "s") on the remote" : nil
            } else {
                guard let latestVersion else {
                    if quietly { return }
                    self.showAlert("Couldn't check for updates", "The latest version couldn't be read from the tap.")
                    return
                }
                let newer = installedVersion.map { latestVersion.compare($0, options: .numeric) == .orderedDescending } ?? true
                available = newer ? "Version \(latestVersion) is available (installed: \(installedVersion ?? "none"))." : nil
            }
            guard let available else {
                if quietly { return }
                self.showAlert("TeamsWatcher is up to date", installedVersion.map { "Installed version: \($0)" } ?? "")
                return
            }
            self.offerUpdate(details: available, install: install)
        }
    }

    /// Opened from the disk image, or from where macOS runs a fresh download: says to move it first.
    private func warnedAboutLocation() -> Bool {
        let path = Bundle.main.bundlePath
        guard bundledOwnscribe != nil, path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") else { return false }
        showAlert("Move TeamsWatcher to Applications", "Drag it to your Applications folder, then open it from there.")
        NSApp.terminate(nil)
        return true
    }

    /// The self-contained app: looks for a newer version on GitHub Releases.
    private func checkForRelease(quietly: Bool) {
        UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
        checkingForUpdates = true
        updateUI()
        AppUpdater.check { [weak self] result in
            guard let self else { return }
            self.checkingForUpdates = false
            self.updateUI()
            switch result {
            case .failure(let error):
                log("Update check failed: \(error.localizedDescription)")
                if !quietly { self.showAlert("Couldn't check for updates", error.localizedDescription) }
            case .success(nil):
                if !quietly { self.showAlert("TeamsWatcher is up to date", "Installed version: \(AppUpdater.installed)") }
            case .success(let release?):
                self.offerRelease(release)
            }
        }
    }

    private func offerRelease(_ release: AppRelease) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "TeamsWatcher \(release.version) is available"
        alert.informativeText = "You have \(AppUpdater.installed). "
            + (release.size > 0 ? "The download is about \(SetupModel.size(release.size)). " : "")
            + "TeamsWatcher restarts when it's done. Your recordings and settings stay as they are."
        alert.addButton(withTitle: "Update Now")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard current == nil, processing.isEmpty else {
            showAlert("Finish the current call first", "TeamsWatcher can update once recording and processing are done.")
            return
        }
        guard AppUpdater.canInstall else {
            NSWorkspace.shared.open(release.download)
            showAlert("Install this one by hand",
                      "Your account on this Mac can't change the installed app. Open the download in your browser, quit "
                      + "TeamsWatcher, then drag the new one to Applications. macOS may ask for an administrator.")
            return
        }
        log("Updating to \(release.version)")
        updating = true
        updateUI()
        var download: URLSessionDownloadTask?
        let window = UpdateWindow()
        window.show(release) { download?.cancel() }
        let task = AppUpdater.prepare(release, checking: { window.progress.phase = .checking }) { [weak self] result in
            guard let self else { return }
            do {
                let staged = try result.get()
                // A call that started during the download comes first.
                guard self.current == nil, self.processing.isEmpty else {
                    try? FileManager.default.removeItem(at: staged)
                    throw AppUpdater.Problem("A call started. Check for updates again after it.")
                }
                window.progress.phase = .restarting
                try AppUpdater.swap(staged)
                UserDefaults.standard.set(release.version, forKey: "updatedTo")  // said once it's back
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {  // long enough to read
                    NSApp.terminate(nil)
                    window.close()  // still here: a call started just now, and quitting asks first
                    self.updating = false
                    self.updateUI()
                }
            } catch {
                window.close()
                if (error as? URLError)?.code == .cancelled {
                    log("Update cancelled")
                    self.updating = false
                    self.updateUI()
                    return
                }
                log("Update failed: \(error.localizedDescription)")
                self.updating = false
                self.updateUI()
                self.showAlert("Couldn't update", error.localizedDescription)
            }
        }
        download = task
        window.follow(task)
    }

    func offerUpdate(details: String, install: InstallInfo) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "An update is available"
        alert.informativeText = """
            \(details)

            Updating takes a minute or two. TeamsWatcher restarts if the app itself changed, \
            and macOS may then ask for Microphone and Screen Recording permission again.
            """
        alert.addButton(withTitle: "Update Now")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard current == nil, processing.isEmpty else {
            showAlert("Finish the current call first",
                      "TeamsWatcher can update once recording and processing are done.")
            return
        }
        let logURL = URL(fileURLWithPath: logDirectory)
            .appendingPathComponent("update-\(stampFormatter.string(from: Date())).log")
        log("Updating (\(install.mode)); log=\(logURL.lastPathComponent)")
        let before = (paused: paused, until: pausedUntil)
        paused = true  // no new recordings while files are being replaced
        pausedUntil = nil
        updating = true
        if let recovery, recovery.isRunning {  // carries on afterwards
            recovery.terminate()
            recoverSoon()
        }
        updateUI()
        runShell(updateScript, env: ["TW_MODE": install.mode, "TW_DIR": install.dir ?? "", "TW_LOG": logURL.path]) { status, _ in
            // Only reached if setup didn't restart the app (e.g. only ownscribe changed).
            log("Update finished with status \(status)")
            self.updating = false
            self.paused = before.paused
            self.pausedUntil = before.until
            self.updateUI()
        }
    }

    /// Newer Homebrew refuses to use third-party taps until they're trusted, which blocks updates.
    func showTrustAlert() {
        let command = "brew trust pbarcio/teamswatcher"
        log("Update check: Homebrew doesn't trust the pbarcio/teamswatcher tap")
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Homebrew needs to trust the TeamsWatcher tap"
        alert.informativeText = """
            Homebrew won't install updates from a tap until you trust it. Run this once in Terminal, \
            then choose Check for Updates… again:

            \(command)
            """
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        }
    }

    func showAlert(_ title: String, _ message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Previews `ownscribe tidy`, and applies it if confirmed.
    @objc func tidyTranscripts() {
        guard current == nil, processing.isEmpty else { return }
        let env = ["TW_OWNSCRIBE": config.ownscribeCommand]
        runShell("\"$TW_OWNSCRIBE\" tidy", env: env) { status, output in
            let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard status == 0 else {
                self.showAlert("Couldn't check the transcripts folder", text)
                return
            }
            if text.contains("already tidy") {
                self.showAlert("The transcripts folder is already tidy", "")
                return
            }
            let preview = text.components(separatedBy: "\n")
                .filter { !$0.hasPrefix("Nothing has been changed") }
            let shown: [String] = preview.count > 40
                ? Array(preview.prefix(40)) + ["  …and \(preview.count - 40) more lines"]
                : preview
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Tidy the transcripts folder?"
            alert.informativeText = shown.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            alert.addButton(withTitle: "Tidy")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            runShell("\"$TW_OWNSCRIBE\" tidy --apply", env: env) { status, output in
                log("Tidy finished with status \(status)")
                if status == 0 && !output.contains("Warning:") {
                    self.openTranscripts()
                } else {
                    self.showAlert("Tidy finished with problems", output.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
    }

    /// Settings › Notes › Name Calls from the Calendar: the list of changes, then renames the ticked ones.
    func openCallNames() {
        eventKit.requestCalendar { [weak self] granted in
            guard let self else { return }
            guard granted else {
                self.showAlert("TeamsWatcher can't read your calendar",
                               "Allow it in System Settings › Privacy & Security › Calendars, then try again.")
                return
            }
            if let window = self.callNamesWindow, window.isVisible {
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                return
            }
            let model = CallNamesModel()
            model.ownscribePath = self.config.ownscribeCommand
            model.busy = { [weak self] in
                guard let self else { return true }
                return self.current != nil || !self.processing.isEmpty || self.backfill.running
            }
            model.renamed = { [weak self] moved in
                guard let library = self?.libraryModel else { return }
                if let selected = library.selection, let new = moved[selected] {
                    library.releaseAudio?()
                    library.selection = new
                }
                library.reload()
            }
            let root = URL(fileURLWithPath: expand(self.config.transcriptsDir))
            let load = { [weak self, weak model] in
                guard let self, let model else { return }
                model.load(root: root, calendar: self.eventKit)
            }
            let view = CallNamesView(model: model, reload: load, close: { [weak self] in self?.callNamesWindow?.close() })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view.themed()))
            window.title = "Name Calls from the Calendar"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.callNamesWindow = window
            load()
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
    }

    @objc func openTranscripts() {
        let path = expand(config.transcriptsDir)
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc func openLogs() {
        try? FileManager.default.createDirectory(atPath: logDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: logDirectory))
    }

    @objc func dumpAudioProcesses() {
        let procs = audioProcesses()
        var lines = ["Audio processes (\(procs.count)):"]
        for p in procs {
            let app = config.meetingApps.first(where: { $0.matches(p) })
            let appLabel = app.map { "\($0.name)\($0.enabled ? "" : " (disabled)")" } ?? "-"
            lines.append("  pid=\(p.pid) in=\(p.runningInput) out=\(p.runningOutput) app=\(appLabel) bundle=\(p.bundleID) path=\(p.path)")
        }
        lines.append("Meeting app windows:")
        for app in config.meetingApps where app.enabled {
            for title in windowTitles(bundlePrefixes: app.bundlePrefixes) {
                let parsed = meetingTitle(fromWindowTitle: title, appName: app.name) ?? "(not a meeting)"
                lines.append("  \(app.name): \"\(title)\" -> \(parsed)")
            }
        }
        log(lines.joined(separator: "\n"))
        NSWorkspace.shared.open(logFileURL)
    }

    // MARK: Settings

    /// Settings is a page of the TeamsWatcher window.
    @objc func openSettings() {
        openLibrary()
        libraryModel?.selection = LibraryModel.settingsID
    }

    /// The Settings page. What's changed there and not saved yet stays while you look at other pages.
    func settingsPage() -> AnyView {
        let model = settingsModel
        model.forgetAllVoices = { [weak self] in self?.forgetAllVoices() }
        configureBackfill()
        return AnyView(SettingsView(
            model: model,
            onShow: { [weak self] in
                guard let self else { return }
                model.justSaved = false
                model.saveError = nil
                model.load(from: self.config)
                self.loadTranscriptionSettings()
            },
            onSave: { [weak self] in self?.saveSettings() },
            onRevert: { [weak self] in
                guard let self else { return }
                model.revert(to: self.config)
            },
            openTeamsWatcherFile: { [weak self] in self?.editConfig() },
            openTranscriptionFile: { openInTextEditor(ownscribeConfigPath) },
            reload: { [weak self] in
                guard let self else { return }
                self.reloadConfig()
                model.load(from: self.config)
                self.loadTranscriptionSettings()
            },
            tidy: { [weak self] in self?.tidyTranscripts() },
            nameCalls: { [weak self] in self?.openCallNames() },
            checkForUpdates: { [weak self] in self?.checkForUpdatesNow() },
            openLogs: { [weak self] in self?.openLogs() },
            logAudioProcesses: { [weak self] in self?.dumpAudioProcesses() },
            backfill: backfill
        ))
    }

    /// The backfill runner, set to do what Settings has turned on.
    func configureBackfill() {
        backfill.ownscribePath = config.ownscribeCommand
        backfill.steps = (settingsModel.createSummary, settingsModel.actionItems, settingsModel.chapters)
    }

    /// Reads the transcription settings with `ownscribe settings show`.
    func loadTranscriptionSettings() {
        let model = settingsModel
        settingsReads += 1
        let read = settingsReads
        runShell("\"$TW_OWNSCRIBE\" settings show", env: ["TW_OWNSCRIBE": config.ownscribeCommand]) { [weak self] status, output in
            // A later read or a save has started: this may be how it was before.
            guard let self, read == self.settingsReads else { return }
            // Keep only the JSON object, in case anything else was printed.
            if status == 0,
               let open = output.firstIndex(of: "{"), let close = output.lastIndex(of: "}"),
               let data = String(output[open...close]).data(using: .utf8),
               let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                model.loadTranscription(values)
                self.configureBackfill()
            } else {
                let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
                model.transcriptionLoaded = false
                model.transcriptionError = detail.isEmpty ? "ownscribe exited with status \(status)." : detail
                log("Couldn't read transcription settings: \(detail)")
            }
        }
    }

    func saveSettings() {
        let model = settingsModel
        let changes: [String: Any]
        switch model.transcriptionChanges() {
        case .failure(let problem):
            model.saveError = problem.message
            return
        case .success(let value):
            changes = value
        }
        model.saveError = nil
        model.justSaved = false
        if !changes.isEmpty { settingsReads += 1 }  // a read under way has how it was before

        // TeamsWatcher's own settings take effect right away.
        let before = config
        model.apply(to: &config)
        if config.mailSync != before.mailSync || config.mailDays != before.mailDays {
            // A check under way has the old limit. What it filed stays; the next one carries on from there.
            if let mailRun, mailRun.isRunning { mailRun.interrupt() }
            lastMailSync = .distantPast
        }
        if config.useCalendar && !before.useCalendar { eventKit.requestCalendar() }
        libraryModel?.calendarEnabled = config.useCalendar
        model.saveProjects()
        libraryModel?.insights.refresh(config.ownscribeCommand)
        if #available(macOS 26, *), let controller = liveCaptionsController as? LiveCaptionsController {
            // Read first: setting one of them saves them both as they are in that window.
            let language = config.liveLanguage, translateTo = config.liveTranslateTo
            if controller.model.language != language { controller.model.language = language }
            if controller.model.translateTo != translateTo { controller.model.translateTo = translateTo }
            controller.listenAllCall = config.liveListenAllCall
            controller.recallEnabled = config.liveRecall
        }
        if model.transcriptionLoaded {
            config.transcriptsDir = model.outputDir
        }
        saveConfig(config)
        model.load(from: config)
        applyConfig(config)
        registerHotKey()
        if let current { writeOptions(current) }
        log("Settings saved. Watching: \(config.meetingApps.filter { $0.enabled }.map { $0.name }.joined(separator: ", "))")
        updateUI()

        configureBackfill()
        if config.transcriptsDir != before.transcriptsDir {
            libraryModel?.rootPath = expand(config.transcriptsDir)
            libraryModel?.reload()
        }

        guard !changes.isEmpty else {
            model.justSaved = true
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: changes),
              let json = String(data: data, encoding: .utf8) else {
            model.saveError = "Couldn't prepare the transcription settings."
            return
        }
        model.saving = true
        let env = ["TW_OWNSCRIBE": config.ownscribeCommand, "TW_JSON": json]
        runShell("\"$TW_OWNSCRIBE\" settings set --json \"$TW_JSON\"", env: env) { status, output in
            model.saving = false
            if status == 0 {
                if changes["search.by_meaning"] as? Bool == true { self.meaningAt = Date().addingTimeInterval(10) }
                log("Transcription settings saved: \(changes.keys.sorted().joined(separator: ", "))")
                model.savedTranscription(changes)
                model.justSaved = true
                MyName.refresh(self.config.ownscribeCommand) { [weak self] in
                    self?.libraryModel?.objectWillChange.send()
                }
            } else {
                let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
                model.saveError = detail.replacingOccurrences(of: "Error: ", with: "")
                log("Couldn't save transcription settings: \(detail)")
            }
        }
    }

    @objc func editConfig() {
        openInTextEditor(configPath)
    }

    @objc func reloadConfig() {
        let read = loadConfig()
        if let configProblem {
            notify("Your settings weren't changed", configProblem, open: configPath, reveal: true)
            return
        }
        applyConfig(read)
        registerHotKey()
        log("Config reloaded. Watching: \(config.meetingApps.filter { $0.enabled }.map { $0.name }.joined(separator: ", "))")
        updateUI()
    }

    @objc func quit() {
        if current != nil || !processing.isEmpty {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Quit TeamsWatcher?"
            alert.informativeText = current != nil
                ? "The current recording will be stopped. ownscribe should keep transcribing it in the background."
                : "ownscribe is still processing a recording and should finish in the background."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            if current != nil { stopRecording(reason: "app quit") }
        }
        confirmedQuit = true
        NSApp.terminate(nil)
    }

    // MARK: Dock and ⌘Tab

    /// Quit from the Dock or ⌘Q asks first while a call is recording or processing, like the menu's Quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if confirmedQuit || (current == nil && processing.isEmpty) { return .terminateNow }
        DispatchQueue.main.async { [weak self] in self?.quit() }
        return .terminateCancel
    }

    /// Clicking the Dock icon with no window open opens the meetings window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openLibrary() }
        return true
    }

    private func watchWindowsForDock() {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                     NSWindow.didDeminiaturizeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.updateDockIcon() }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            self?.updateDockIcon(closing: note.object as? NSWindow)
        }
    }

    /// TeamsWatcher shows in the Dock and ⌘Tab while one of its windows is open (or always,
    /// or never, from Settings), and goes back to the menu bar alone when they're closed.
    func updateDockIcon(closing: NSWindow? = nil) {
        let open = NSApp.windows.contains { window in
            window !== closing && !(window is NSPanel) && window.styleMask.contains(.titled)
                && (window.isVisible || window.isMiniaturized)
        }
        let want: NSApplication.ActivationPolicy
        switch config.dockIcon {
        case "always": want = .regular
        case "never": want = .accessory
        default: want = open ? .regular : .accessory
        }
        guard NSApp.activationPolicy() != want else { return }
        NSApp.setActivationPolicy(want)
        if want == .regular, open { NSApp.activate() }
    }
}

// MARK: - Text size

extension AppDelegate {
    @objc func biggerText() { Theme.stepScale(1) }
    @objc func smallerText() { Theme.stepScale(-1) }
    @objc func actualSizeText() { Theme.stepScale(0) }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
NSWindow.allowsAutomaticWindowTabbing = false  // one window per page: no tab commands in the menus
app.mainMenu = makeMainMenu()
app.run()
