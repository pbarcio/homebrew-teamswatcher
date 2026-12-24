// Backup and restore (Settings › About): one file with your meetings, voices and settings.
// `ownscribe backup` and `ownscribe restore` do the work (backup.py says what's in it).

import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class BackupModel: ObservableObject {
    static let shared = BackupModel()

    @Published private(set) var percent: Int?
    @Published private(set) var working: String?
    @Published private(set) var result: String?
    @Published private(set) var problem: String?
    @Published private(set) var last = UserDefaults.standard.object(forKey: "lastBackup") as? Date

    /// The ownscribe to run, asked for each time because settings can change it.
    var ownscribe: () -> String = { "" }
    /// Whether a call is being recorded or written up, so files are still changing.
    var isBusy: () -> Bool = { false }
    /// The settings and meetings on disk have changed: read them again.
    var restored: () -> Void = {}
    private var process: Process?
    private var stopped = false

    /// What macOS keeps for the app that belongs with your meetings, not with this Mac.
    private static let kept = ["freshStart", "inboxStart", "statusProject", "commitmentProject", "sidebarGrouping",
                               "oweGrouping", "waitingGrouping"]
    private static let keptFile = expand("~/.config/teamswatcher/preferences.json")

    private func ready() -> Bool {
        guard working == nil else { return false }
        result = nil
        problem = isBusy() ? "A call is being recorded or written up. Try again when it's done." : nil
        return problem == nil
    }

    func backUp() {
        guard ready() else { return }
        working = "Measuring…"
        run(["backup", "--json"]) { [weak self] facts in
            self?.working = nil
            if let facts { self?.chooseBackup(facts) }
        }
    }

    private func chooseBackup(_ facts: [String: Any]) {
        let audio = (facts["audio_bytes"] as? NSNumber)?.int64Value ?? 0
        let panel = NSSavePanel()
        panel.title = "Back Up TeamsWatcher"
        panel.message = "Everyone who has this file can read your meetings, so keep it somewhere private."
        panel.nameFieldStringValue = "TeamsWatcher Backup \(DigestModel.dayString(Date())).zip"
        panel.allowedContentTypes = [.zip]
        let withAudio = NSButton(checkboxWithTitle: "Include saved audio (\(SetupModel.size(audio)))", target: nil, action: nil)
        if audio > 0 {
            let box = NSStackView(views: [withAudio])
            box.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
            panel.accessoryView = box
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        savePreferences()
        working = "Backing up…"
        run(["backup", url.path, "--json"] + (withAudio.state == .on ? ["--audio"] : [])) { [weak self] done in
            guard let self else { return }
            self.working = nil
            guard let done else { return }
            let size = SetupModel.size((done["size"] as? NSNumber)?.int64Value ?? 0)
            self.last = Date()
            UserDefaults.standard.set(self.last, forKey: "lastBackup")
            self.result = "Saved: \(Self.meetings(done["meetings"])), \(size)."
            log("Backup: done, \(size)")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func restore() {
        guard ready() else { return }
        let panel = NSOpenPanel()
        panel.title = "Restore a Backup"
        panel.message = "Choose a TeamsWatcher backup."
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        working = "Reading the backup…"
        run(["restore", url.path, "--look", "--json"]) { [weak self] facts in
            self?.working = nil
            if let facts { self?.confirm(url, facts) }
        }
    }

    private func confirm(_ url: URL, _ facts: [String: Any]) {
        let made = (facts["made"] as? String).map(parseIndexDate).map {
            DateFormatter.localizedString(from: $0, dateStyle: .long, timeStyle: .short)
        } ?? "an unknown date"
        let alert = NSAlert()
        alert.messageText = "Restore the backup from \(made)?"
        alert.informativeText = "It has \(Self.meetings(facts["meetings"])). The ones that aren't on this Mac are added, and "
            + "meetings already here stay as they are. Your settings, projects and named voices are replaced with "
            + "the backup's; copies of the ones you have now are kept."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard ready() else { return }  // a call may have started meanwhile
        working = "Restoring…"
        run(["restore", url.path, "--json"]) { [weak self] done in
            guard let self else { return }
            self.working = nil
            guard let done else { return }
            self.loadPreferences()
            let added = done["added"] as? Int ?? 0, kept = done["kept"] as? Int ?? 0
            self.result = "Restored: \(Self.meetings(added)) added"
                + (kept > 0 ? ", \(kept) already here." : ".")
            log("Restore: \(added) added, \(kept) already here")
            self.restored()
        }
    }

    func stop() {
        stopped = true
        process?.terminate()
    }

    private static func meetings(_ count: Any?) -> String {
        let n = count as? Int ?? 0
        return n == 1 ? "1 meeting" : "\(n) meetings"
    }

    private func savePreferences() {
        var values: [String: String] = [:]
        for key in Self.kept { if let value = UserDefaults.standard.string(forKey: key) { values[key] = value } }
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) else { return }
        SafeFile.write(data, to: URL(fileURLWithPath: Self.keptFile))
    }

    private func loadPreferences() {
        guard let data = FileManager.default.contents(atPath: Self.keptFile),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return }
        for key in Self.kept { if let value = values[key] { UserDefaults.standard.set(value, forKey: key) } }
    }

    /// Runs ownscribe with its progress shown; *done* gets the result on the main thread, or nil after a problem.
    private func run(_ args: [String], done: @escaping ([String: Any]?) -> Void) {
        stopped = false
        percent = nil
        let path = ownscribe()
        guard FileManager.default.isExecutableFile(atPath: path) else {
            problem = "Part of TeamsWatcher is missing. Install the app again, then try this again."
            return done(nil)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(["PATH": shellPath, "PYTHONUNBUFFERED": "1"]) { $1 }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            problem = "Couldn't start: \(error.localizedDescription)"
            return done(nil)
        }
        self.process = process
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var last: [String: Any] = [:]
            var pending = Data()
            while case let chunk = out.fileHandleForReading.availableData, !chunk.isEmpty {
                pending.append(chunk)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = Data(pending[pending.startIndex..<end])
                    pending = Data(pending[pending.index(after: end)...])
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    if event["event"] as? String == "progress" {
                        let percent = event["percent"] as? Int
                        DispatchQueue.main.async { self?.percent = percent }
                    } else {
                        last = event
                    }
                }
            }
            process.waitUntilExit()
            let status = process.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                self.process = nil
                self.percent = nil
                if status == 0, last["event"] as? String == "done" { return done(last) }
                if self.stopped {
                    self.result = args.first == "restore" ? "Stopped. Restore it again to add the rest." : "Stopped. Nothing was saved."
                } else {
                    self.problem = last["message"] as? String ?? "That didn't work (status \(status)). Help › Report a Problem has the details."
                    log("\(args.first == "restore" ? "Restore" : "Backup"): failed with status \(status)")
                }
                done(nil)
            }
        }
    }
}

struct BackupSection: View {
    @ObservedObject var model: BackupModel

    private var note: String {
        guard let last = model.last else { return "Not backed up yet." }
        return "Last backed up \(DateFormatter.localizedString(from: last, dateStyle: .medium, timeStyle: .short))."
    }

    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your meetings, voices and settings")
                    footnote(model.result ?? note)
                }
                Spacer()
                if let working = model.working {
                    if let percent = model.percent {
                        ProgressView(value: Double(percent), total: 100).frame(width: 90)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(working).foregroundColor(.secondary)
                    Button("Stop") { model.stop() }
                } else {
                    Button("Restore…") { model.restore() }
                    Button("Back Up…") { model.backUp() }
                }
            }
            if let problem = model.problem {
                Text(problem).foregroundColor(Theme.badText).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Backup")
        } footer: {
            footnote("Saves one file, to keep somewhere safe or move to another Mac. AI models aren't in it. Anyone who has the "
                     + "file can read your meetings.")
        }
    }
}
