// First launch of the self-contained app: what teamswatcher-setup does for a Homebrew install, in a
// window. Permissions with a live check, the models for this Mac's memory, and opening at login.

import AppKit
import AVFoundation
import ServiceManagement
import SwiftUI
import UserNotifications

extension Notification.Name {
    static let twShowSetup = Notification.Name("twShowSetup")
    /// One of the AI models has just been downloaded.
    static let twModelReady = Notification.Name("twModelReady")
    static let twShowReference = Notification.Name("twShowReference")
    static let twReportProblem = Notification.Name("twReportProblem")
}

/// Writes ~/.config/ownscribe/config.toml with the defaults for this Mac, by the same rules as
/// teamswatcher-setup (tools/bundle-app.sh takes them from there): your own edits are kept.
enum BundledConfig {
    static func writeIfNeeded() {
        guard bundledOwnscribe != nil, let resources = Bundle.main.resourceURL else { return }
        let hash = (try? String(contentsOf: resources.appendingPathComponent("source-hash"), encoding: .utf8)) ?? ""
        let key = "configWrittenFor"
        let exists = FileManager.default.fileExists(atPath: expand("~/.config/ownscribe/config.toml"))
        guard !exists || UserDefaults.standard.string(forKey: key) != hash else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [resources.appendingPathComponent("write-config.sh").path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()  // a moment, and before anything reads it
            process.waitUntilExit()
        } catch {
            log("Couldn't write the transcription settings: \(error)")
            return
        }
        if process.terminationStatus == 0 {
            UserDefaults.standard.set(hash, forKey: key)
        } else {
            log("Couldn't write the transcription settings (\(process.terminationStatus))")
        }
    }
}

/// A model that's downloaded once, into Hugging Face's shared cache.
struct SetupModelFile: Identifiable {
    let id: String        // its folder in the cache
    let title: String
    let bytes: Int64      // about
    let warmup: [String]  // the ownscribe arguments that download it

    private var folder: URL {
        URL(fileURLWithPath: expand("~/.cache/huggingface/hub")).appendingPathComponent(id)
    }

    /// Downloaded so far, partly downloaded files included.
    var downloaded: Int64 {
        let blobs = folder.appendingPathComponent("blobs")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: blobs, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])) ?? []
        return files.reduce(0) {
            $0 + Int64((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
    }

    var ready: Bool {
        let blobs = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("blobs").path)) ?? []
        return !blobs.contains { $0.hasSuffix(".incomplete") } && downloaded > bytes * 9 / 10
    }

    static var forThisMac: [SetupModelFile] {
        let summaries = SummaryModelOption.configured  // nil: your own, which downloads on first use
        return [
            SetupModelFile(id: "models--mlx-community--whisper-large-v3-turbo", title: "Transcription",
                           bytes: 1_610_000_000, warmup: ["warmup", "--language", "en"]),
        ] + (summaries.map { [$0.file] } ?? [])
    }
}

final class SetupModel: ObservableObject {
    enum Access { case unknown, allowed, denied }

    @Published var microphone = Access.unknown
    @Published var screen = Access.unknown
    @Published var notifications = Access.unknown
    @Published var askedForScreen = false
    @Published var modelsReady = false
    @Published var downloading = false
    @Published var fraction = 0.0
    @Published var problem: String?
    @Published var openAtLogin = true

    private(set) var files = SetupModelFile.forThisMac
    var ownscribePath = ""
    /// Whether a call is being recorded or processed, so the app shouldn't restart now.
    var isBusy: () -> Bool = { false }
    private var timer: Timer?
    private var process: Process?
    private var cancelled = false

    var total: Int64 { files.reduce(0) { $0 + $1.bytes } }
    var finished: Bool { microphone == .allowed && screen == .allowed && modelsReady }

    func start() {
        if !downloading { files = SetupModelFile.forThisMac }  // the summary model can be changed in Settings
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = .allowed
        case .notDetermined: microphone = .unknown
        default: microphone = .denied
        }
        screen = CGPreflightScreenCaptureAccess() ? .allowed : askedForScreen ? .denied : .unknown
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                switch settings.authorizationStatus {
                case .authorized, .provisional: self?.notifications = .allowed
                case .notDetermined: self?.notifications = .unknown
                default: self?.notifications = .denied
                }
            }
        }
        if !downloading { modelsReady = files.allSatisfy { $0.ready } }
        let have = files.reduce(Int64(0)) { $0 + min($1.downloaded, $1.bytes) }
        fraction = min(1, Double(have) / Double(max(total, 1)))
    }

    func allowMicrophone() {
        if microphone == .denied { return open("Privacy_Microphone") }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
    }

    func allowScreen() {
        if askedForScreen { return open("Privacy_ScreenCapture") }
        askedForScreen = true
        CGRequestScreenCaptureAccess()  // macOS asks once, and points to System Settings
    }

    func allowNotifications() {
        if notifications == .denied {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    /// A permission left by an older copy of the app, signed differently, looks turned on in System Settings
    /// but doesn't count, and macOS doesn't ask again. This clears the ones that are refused and reopens the
    /// app, so it does. (The same as `tccutil reset` in Terminal; only for TeamsWatcher.)
    func askAgain() {
        guard !isBusy() else {
            problem = "A call is being recorded or processed. Try again when it's done."
            return
        }
        guard let id = Bundle.main.bundleIdentifier else { return }
        let refused = (microphone == .denied ? ["Microphone"] : []) + (screen == .denied ? ["ScreenCapture"] : [])
        guard !refused.isEmpty else { return }
        cancel()
        let script = """
            for i in $(seq 1 50); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
            kill -0 "$PID" 2>/dev/null && exit 1
            # tccutil only knows apps that macOS has registered; a copy just dragged in may not be yet.
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
            for service in $SERVICES; do
              for try in 1 2 3; do tccutil reset "$service" "$ID" >> "$LOG" 2>&1 && break; sleep 1; done
            done
            open "$APP"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "ID": id,
                               "PID": String(ProcessInfo.processInfo.processIdentifier),
                               "SERVICES": refused.joined(separator: " "), "APP": Bundle.main.bundlePath,
                               "LOG": logDirectory + "/teamswatcher.log"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            problem = "Couldn't clear the old permissions: \(error.localizedDescription)"
            return
        }
        log("Setup: asking again for \(refused.joined(separator: ", "))")
        UserDefaults.standard.set(false, forKey: SetupController.doneKey)  // setup opens again
        NSApp.terminate(nil)
    }

    private func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    func download() {
        guard !downloading else { return }
        let left = files.reduce(Int64(0)) { $0 + ($1.ready ? 0 : max(0, $1.bytes - $1.downloaded)) }
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < left + 5_000_000_000 {
            problem = "Not enough free space: about \(Self.size(left + 5_000_000_000)) is needed, and \(Self.size(free)) is free."
            return
        }
        problem = nil
        cancelled = false
        downloading = true
        run(files[...])
    }

    /// Stops; what's downloaded is kept, and carries on from there next time.
    func cancel() {
        cancelled = true
        process?.terminate()  // an interrupt is only noticed after the piece it's on
    }

    /// Runs each one even when it's there: that also gets the small speaker models, and takes a moment.
    private func run(_ rest: ArraySlice<SetupModelFile>) {
        guard let file = rest.first, !cancelled else {
            downloading = false
            process = nil
            refresh()
            return
        }
        OwnscribeJSON.run(ownscribePath, file.warmup, started: { [weak self] process in
            self?.process = process
            if self?.cancelled == true { process.terminate() }
        }) { [weak self] data in
            guard let self else { return }
            if data == nil {
                self.downloading = false
                self.process = nil
                if !self.cancelled {
                    log("Setup: couldn't download \(file.id)")
                    self.problem = "The download stopped. Check the internet connection and try again: it carries on from there."
                }
                self.refresh()
                return
            }
            NotificationCenter.default.post(name: .twModelReady, object: nil)
            self.run(rest.dropFirst())
        }
    }

    func applyOpenAtLogin() {
        do {
            if openAtLogin {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            log("Open at login: \(error.localizedDescription)")
        }
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

private struct SetupRow<Accessory: View>: View {
    let symbol: String
    let title: String
    let detail: String
    let done: Bool
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: done ? "checkmark.circle.fill" : symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(done ? Theme.goodText : Theme.accent)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.ui(.headline))
                Text(detail).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    var finish: () -> Void

    private var modelDetail: String {
        if model.modelsReady { return "Downloaded. Everything runs on this Mac." }
        let size = SetupModel.size(model.total)
        if model.downloading { return "\(Int(model.fraction * 100))% of about \(size). Calls you record meanwhile are written up when it's done." }
        return "Two AI models that run on this Mac, chosen for its memory. About \(size), once. You can record calls before it's done."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set up TeamsWatcher").font(.ui(.title2).bold())
                Text("Two permissions and one download. Your calls stay on this Mac.").foregroundColor(.secondary)
            }
            .padding(.top, 26)
            .padding(.bottom, 6)
            SetupRow(symbol: "mic.fill", title: "Microphone", detail: "Records your side of a call.",
                     done: model.microphone == .allowed) {
                if model.microphone != .allowed {
                    Button(model.microphone == .denied ? "Open Settings" : "Allow") { model.allowMicrophone() }
                }
            }
            SetupRow(symbol: "speaker.wave.2.fill", title: "Screen & System Audio Recording",
                     detail: model.screen == .denied
                        ? "Turn on TeamsWatcher in the list. If macOS offers to quit and reopen it, do that."
                        : "Records what the others say. macOS lists sound and screen together; no video is recorded.",
                     done: model.screen == .allowed) {
                if model.screen != .allowed {
                    Button(model.screen == .denied ? "Open Settings" : "Allow") { model.allowScreen() }
                }
            }
            SetupRow(symbol: "bell.fill", title: "Notifications", detail: "Optional: tells you when notes are ready.",
                     done: model.notifications == .allowed) {
                if model.notifications != .allowed {
                    Button(model.notifications == .denied ? "Open Settings" : "Allow") { model.allowNotifications() }
                }
            }
            SetupRow(symbol: "arrow.down.circle.fill", title: "AI models", detail: modelDetail, done: model.modelsReady) {
                if model.downloading {
                    ProgressView(value: model.fraction).frame(width: 90)
                    Button("Stop") { model.cancel() }
                } else if !model.modelsReady {
                    Button(model.fraction > 0.02 ? "Continue" : "Download") { model.download() }
                }
            }
            if model.microphone == .denied || model.screen == .denied {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Already turned on in System Settings? That's from an older copy of TeamsWatcher.")
                        .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Ask Again") { model.askAgain() }
                        .help("Clears the old permission and reopens TeamsWatcher, so macOS asks again")
                }
                .padding(.horizontal, 4)
            }
            if let problem = model.problem {
                Text(problem).font(.callout).foregroundColor(Theme.badText).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            HStack {
                Toggle("Open at login", isOn: $model.openAtLogin)
                Spacer()
                if model.finished {
                    Button("Done", action: finish).keyboardShortcut(.defaultAction)
                } else {
                    Button("Finish Later", action: finish)
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 20)
        .frame(width: 600, height: 560)
    }
}

final class SetupController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model = SetupModel()
    var downloading: Bool { model.downloading }
    private var done: (() -> Void)?
    static let doneKey = "setupDone"

    /// Whether to show it at launch: the self-contained app, until everything needed is in place.
    static var needed: Bool { bundledOwnscribe != nil && !UserDefaults.standard.bool(forKey: doneKey) }

    func show(_ ownscribePath: String, isBusy: @escaping () -> Bool, done: @escaping () -> Void) {
        self.done = done
        model.isBusy = isBusy
        model.ownscribePath = ownscribePath
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 560),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Set Up TeamsWatcher"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: SetupView(model: model, finish: { [weak self] in
                self?.window?.close()
            }).themed())
            window.center()
            self.window = window
        }
        model.start()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        model.stop()  // a download under way carries on
        model.applyOpenAtLogin()
        if model.finished { UserDefaults.standard.set(true, forKey: Self.doneKey) }
        let done = done
        self.done = nil
        DispatchQueue.main.async { done?() }
    }
}
