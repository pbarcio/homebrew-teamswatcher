// Name Speakers: who's who in a recording.
//
// ownscribe tells the other people on a call apart by voice and writes speakers.json in the
// recording's folder: each voice's label ("Speaker 1"), how long they spoke, a few things they
// said, and sometimes a suggested name. This window shows that and saves names with
// `ownscribe speakers name <folder> "Speaker 1=Sarah" ...`, which rewrites the transcript,
// notes and summary (and, with Remember voices on, keeps the voiceprints on this Mac).

import AppKit
import Combine
import SwiftUI

/// A line that gives a speaker's name away: "hey Mike…" just before this voice answered.
struct SpeakerClue: Identifiable {
    let id = UUID()
    let at: Double
    let saidBy: String
    let text: String
    let kind: String  // "addressed" or "introduced"

    var explanation: String {
        kind == "introduced" ? "introduced themselves" : "\(saidBy) said this, then this voice answered"
    }
}

struct SpeakerSample: Identifiable {
    let id = UUID()
    let start: Double
    let text: String

    var time: String {
        let total = Int(start)
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

final class SpeakerEntry: ObservableObject, Identifiable {
    let id = UUID()
    let label: String
    let seconds: Double
    let samples: [SpeakerSample]
    let named: Bool
    let recognized: Bool
    let suggestion: String?
    let suggestionSource: String?
    let hasVoiceprint: Bool
    /// The lines that give the suggested (or automatic) name away.
    let clues: [SpeakerClue]
    let clueCount: Int
    /// Named automatically because the conversation showed it more than once.
    let autoNamed: Bool
    @Published var name: String

    init(_ object: [String: Any]) {
        label = object["label"] as? String ?? "?"
        seconds = (object["seconds"] as? NSNumber)?.doubleValue ?? 0
        samples = (object["samples"] as? [[String: Any]] ?? []).map {
            SpeakerSample(start: ($0["start"] as? NSNumber)?.doubleValue ?? 0, text: $0["text"] as? String ?? "")
        }
        named = object["named"] as? Bool ?? false
        recognized = object["recognized"] as? Bool ?? false
        suggestion = object["suggestion"] as? String
        suggestionSource = object["suggestion_source"] as? String
        hasVoiceprint = object["embedding"] != nil
        clues = (object["clues"] as? [[String: Any]] ?? []).map {
            SpeakerClue(at: ($0["at"] as? NSNumber)?.doubleValue ?? 0, saidBy: $0["said_by"] as? String ?? "",
                        text: $0["text"] as? String ?? "", kind: $0["kind"] as? String ?? "addressed")
        }
        clueCount = (object["clue_count"] as? NSNumber)?.intValue ?? clues.count
        autoNamed = object["auto_named"] as? Bool ?? false
        name = named ? label : ""
    }

    var spoke: String {
        let minutes = Int((seconds / 60).rounded())
        if minutes >= 1 { return "spoke about \(minutes) min" }
        return "spoke \(Int(seconds)) s"
    }

    var suggestionNote: String? {
        guard let suggestion else { return nil }
        switch suggestionSource {
        case "voice": return "Sounds like \(suggestion)"
        case "conversation":
            return clueCount > 1 ? "Probably \(suggestion): the conversation shows it \(clueCount) times"
                : "Possibly \(suggestion), from the conversation"
        default: return "Possibly \(suggestion)"
        }
    }
}

final class SpeakersModel: ObservableObject {
    @Published var folder = ""
    @Published var speakers: [SpeakerEntry] = []
    @Published var remember = false
    @Published var saving = false
    @Published var error: String?
    @Published var message: String?
    /// People invited to the meeting (from the calendar), offered as names.
    @Published var attendees: [String] = []
    var ownscribePath = ""
    var onSaved: ((String) -> Void)?
    /// Each row is its own ObservableObject; forward their edits so the window (and the
    /// Save button's enabled state) updates as names are typed.
    private var entryWatchers: [AnyCancellable] = []

    var title: String { (folder as NSString).lastPathComponent }
    /// Voiceprints are only kept in speakers.json while Remember voices is on.
    var canRemember: Bool { speakers.contains { $0.hasVoiceprint } }

    /// Reads speakers.json in *folder*. Returns false if there isn't one.
    @discardableResult
    func load(folder: String) -> Bool {
        self.folder = folder
        error = nil
        message = nil
        attendees = []
        if let data = try? Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent("meeting.json")),
           let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            attendees = (info["attendees"] as? [String]) ?? []
        }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("speakers.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["speakers"] as? [[String: Any]] else {
            speakers = []
            entryWatchers = []
            return false
        }
        speakers = list.map(SpeakerEntry.init)
        entryWatchers = speakers.map { entry in
            entry.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        }
        remember = canRemember
        return true
    }

    /// Looks for names in the conversation (no model; a second or two), then reloads, so older
    /// recordings get suggestions with the lines that show them.
    func findClues() {
        let folder = self.folder
        guard !folder.isEmpty, speakers.contains(where: { !$0.named && $0.clues.isEmpty }) else { return }
        OwnscribeJSON.run(ownscribePath, ["speakers", "clues", folder, "--json"]) { [weak self] data in
            guard let self, data != nil, self.folder == folder, self.changes.isEmpty else { return }
            self.load(folder: folder)
        }
    }

    /// Unnamed voices with a suggested name.
    var suggestions: [SpeakerEntry] { speakers.filter { !$0.named && $0.suggestion != nil } }

    /// Fills in every suggested name and saves.
    func acceptAll() {
        for entry in suggestions where entry.name.isEmpty { entry.name = entry.suggestion ?? "" }
        save()
    }

    /// Puts back a voice named automatically from the conversation.
    func undo(_ entry: SpeakerEntry) {
        let folder = self.folder
        saving = true
        OwnscribeJSON.run(ownscribePath, ["speakers", "clues", folder, "--undo", entry.label, "--json"]) {
            [weak self] data in
            guard let self else { return }
            self.saving = false
            self.load(folder: folder)
            self.message = data == nil ? nil : "Put back as a voice to name."
            if data == nil { self.error = "Couldn't put it back." }
            self.onSaved?(folder)
        }
    }

    var changes: [String] {
        speakers.compactMap { entry in
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != entry.label else { return nil }
            return "\(entry.label)=\(name)"
        }
    }

    func save() {
        let pairs = changes
        guard !pairs.isEmpty, !saving else { return }
        guard FileManager.default.isExecutableFile(atPath: ownscribePath) else {
            error = "ownscribe wasn't found at \(ownscribePath)."
            return
        }
        saving = true
        error = nil
        let folder = self.folder
        var args = ["speakers", "name", folder] + pairs + ["--json"]
        args.append(remember && canRemember ? "--remember" : "--no-remember")
        let path = ownscribePath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = shellPath
            process.environment = env
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            process.standardInput = FileHandle.nullDevice
            var status: Int32 = -1
            var outText = ""
            var errText = ""
            do {
                try process.run()
                let outData = output.fileHandleForReading.readDataToEndOfFile()
                let errData = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                status = process.terminationStatus
                outText = String(data: outData, encoding: .utf8) ?? ""
                errText = String(data: errData, encoding: .utf8) ?? ""
            } catch {
                errText = "Couldn't start ownscribe: \(error.localizedDescription)"
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.saving = false
                if status == 0 {
                    var remembered: [String] = []
                    if let data = outText.data(using: .utf8),
                       let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        remembered = object["remembered"] as? [String] ?? []
                    }
                    log("Named speakers in \(self.title): \(pairs)")
                    self.load(folder: folder)
                    self.message = remembered.isEmpty
                        ? "Saved."
                        : "Saved. TeamsWatcher will recognize \(remembered.joined(separator: ", ")) in later calls."
                    self.onSaved?(folder)
                } else {
                    let detail = errText.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.error = detail.isEmpty ? "ownscribe exited with status \(status)." : detail
                    log("Naming speakers failed (status \(status)): \(detail)")
                }
            }
        }
    }
}

// MARK: - Views

struct SpeakersView: View {
    @ObservedObject var model: SpeakersModel
    var openNotes: () -> Void
    var chooseRecording: () -> Void
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if model.speakers.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No speakers to name in this recording.").font(.headline)
                    Text("Recordings made before speakers were told apart, or with only your microphone, "
                         + "have no list of voices.")
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Form {
                    Section {
                        Text("Type a name for each voice, or leave it blank. Giving two voices the same "
                             + "name makes them one person.")
                            .font(.callout)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !model.suggestions.isEmpty {
                            HStack {
                                Text(model.suggestions.count == 1 ? "1 name suggested from the conversation."
                                     : "\(model.suggestions.count) names suggested from the conversation.")
                                    .font(.callout)
                                Spacer()
                                Button("Accept All") { model.acceptAll() }
                                    .disabled(model.saving)
                            }
                        }
                    } header: {
                        Text(model.title).font(.headline)
                    }
                    ForEach(model.speakers) { entry in
                        SpeakerRow(entry: entry, attendees: model.attendees.filter { name in
                            !model.speakers.contains { $0 !== entry && $0.name == name }
                        }, undo: { model.undo(entry) })
                    }
                    Section {
                        if model.canRemember {
                            Toggle("Remember these voices for later calls", isOn: $model.remember)
                            Text("Voiceprints stay on this Mac. Forget them anytime in Settings › Transcription.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Text("To have TeamsWatcher recognize these people next time, turn on Remember "
                                 + "voices in Settings › Transcription (it applies to calls recorded after that).")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .formStyle(.grouped)
            }
            Divider()
            HStack(spacing: 8) {
                Button("Other Recording…", action: chooseRecording)
                Button("Open Notes", action: openNotes)
                    .disabled(model.folder.isEmpty)
                Spacer()
                if model.saving { ProgressView().controlSize(.small) }
                if let error = model.error {
                    Text(error).foregroundColor(.red).lineLimit(2).help(error)
                } else if let message = model.message {
                    Text(message).foregroundColor(.secondary).lineLimit(2)
                }
                Button("Close", action: close)
                Button("Save") { model.save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.saving || model.changes.isEmpty)
            }
            .padding(12)
        }
        .frame(minWidth: 520, minHeight: 420)
        .onAppear { model.findClues() }
    }
}

struct SpeakerRow: View {
    @ObservedObject var entry: SpeakerEntry
    var attendees: [String] = []
    var undo: () -> Void = {}

    var body: some View {
        Section {
            ForEach(entry.samples) { sample in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(sample.time)
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                    Text("“\(sample.text)”")
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            HStack {
                TextField("Name", text: $entry.name, prompt: Text(entry.label))
                    .textFieldStyle(.roundedBorder)
                if !attendees.isEmpty {
                    Menu("Invited") {
                        ForEach(attendees, id: \.self) { name in
                            Button(name) { entry.name = name }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("People invited to this meeting, from your calendar")
                }
                if let suggestion = entry.suggestion, entry.name != suggestion {
                    Button("Use “\(suggestion)”") { entry.name = suggestion }
                        .help(entry.suggestionNote ?? "")
                }
            }
            if let note = entry.suggestionNote, entry.name.isEmpty {
                Text(note).font(.caption).foregroundColor(.secondary)
            }
            if !entry.clues.isEmpty && (entry.autoNamed || !entry.named) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.autoNamed ? "Why it's \(entry.label):" : "Why:")
                        .font(.caption.bold()).foregroundColor(.secondary)
                    ForEach(entry.clues) { clue in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(clockString(clue.at)).font(.caption.monospacedDigit()).foregroundColor(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("“\(clue.text)”").font(.caption).textSelection(.enabled)
                                Text(clue.explanation).font(.caption2).foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.06)))
            }
        } header: {
            HStack {
                Text(entry.label).font(.headline)
                Text(entry.spoke).foregroundColor(.secondary)
                if entry.recognized {
                    Text("recognized by voice").font(.caption).foregroundColor(.green)
                }
                if entry.autoNamed {
                    Text("named from the conversation").font(.caption).foregroundColor(.accentColor)
                    Spacer()
                    Button("Undo", action: undo)
                        .controlSize(.small)
                        .help("Put this voice back as unnamed, with \(entry.label) as a suggestion")
                }
            }
        }
    }
}
