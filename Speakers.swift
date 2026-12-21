// Name Speakers: who's who in a recording.
//
// ownscribe tells the other people on a call apart by voice and writes speakers.json in the
// recording's folder: each voice's label ("Speaker 1"), how long they spoke, a few things they
// said, and sometimes a suggested name. This window shows that and saves names with
// `ownscribe speakers name <folder> "Speaker 1=Sarah" ...`, which rewrites the transcript,
// notes and summary (and, with Remember voices on, keeps the voiceprints on this Mac).

import AppKit
import AVFoundation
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
    /// Where the line ends; older speakers.json files don't have it.
    let end: Double?
    let text: String

    /// The end, or a guess from the number of words (about 2.5 a second).
    var stop: Double { SnippetPlayer.end(start: start, end: end, text: text) }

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
    /// A voice you chose not to name (several people mixed into one, say): not asked about.
    let ignored: Bool
    @Published var name: String

    init(_ object: [String: Any]) {
        label = object["label"] as? String ?? "?"
        seconds = (object["seconds"] as? NSNumber)?.doubleValue ?? 0
        samples = (object["samples"] as? [[String: Any]] ?? []).map {
            SpeakerSample(start: ($0["start"] as? NSNumber)?.doubleValue ?? 0,
                          end: ($0["end"] as? NSNumber)?.doubleValue, text: $0["text"] as? String ?? "")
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
        ignored = object["ignored"] as? Bool ?? false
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
    /// The recording, when its audio was kept, for playing what each voice said.
    @Published var audio: URL?
    /// Everyone named in your meetings or remembered by voice, with how many meetings they're in.
    @Published var knownPeople: [String: Int] = [:]
    let player = SnippetPlayer()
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
        player.stop()
        audio = MeetingFiles.audio(URL(fileURLWithPath: folder))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let names = KnownPeople.load()
            DispatchQueue.main.async { self?.knownPeople = names }
        }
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

    /// Names offered while typing: people invited to this meeting first, then everyone you've met.
    var namesToSuggest: [String: Int] {
        var names = knownPeople
        for name in attendees { names[name, default: 0] += 1000 }
        return names
    }

    /// Unnamed voices with a suggested name.
    var suggestions: [SpeakerEntry] { speakers.filter { !$0.named && !$0.ignored && $0.suggestion != nil } }

    /// Stops (or starts again) asking about a voice, keeping names typed but not saved yet.
    func setIgnored(_ entry: SpeakerEntry, _ ignored: Bool) {
        let folder = self.folder
        let typed = Dictionary(speakers.map { ($0.label, $0.name) }, uniquingKeysWith: { a, _ in a })
        saving = true
        error = nil
        var args = ["speakers", "ignore", folder, entry.label, "--json"]
        if !ignored { args.insert("--undo", at: 4) }
        OwnscribeJSON.run(ownscribePath, args) { [weak self] data in
            guard let self else { return }
            self.saving = false
            self.load(folder: folder)
            for row in self.speakers where !row.named && !row.ignored {
                if let name = typed[row.label], !name.isEmpty { row.name = name }
            }
            if data == nil {
                self.error = "Couldn't change it."
            } else {
                self.message = ignored ? "\(entry.label) won't be asked about." : "\(entry.label) is back to name."
            }
            self.onSaved?(folder)
        }
    }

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
            guard !entry.ignored else { return nil }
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
                    // Newly remembered voices may be in earlier recordings: offer them there as suggestions.
                    if !remembered.isEmpty {
                        OwnscribeJSON.run(path, ["voices", "rematch", "--json"]) { [weak self] data in
                            guard data != nil else { return }
                            self?.onSaved?(folder)
                        }
                    }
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
                    Text("No speakers to name in this recording.").font(.ui(.headline))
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
                             + "name makes them one person. Ignore a voice you won't name, such as several "
                             + "people mixed into one."
                             + (model.audio == nil ? "" : " Press ▶ to hear a line."))
                            .font(.ui(.callout))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !model.suggestions.isEmpty {
                            HStack {
                                Text(model.suggestions.count == 1 ? "1 name suggested from the conversation."
                                     : "\(model.suggestions.count) names suggested from the conversation.")
                                    .font(.ui(.callout))
                                Spacer()
                                Button("Accept All") { model.acceptAll() }
                                    .disabled(model.saving)
                            }
                        }
                    } header: {
                        Text(model.title).font(.ui(.headline))
                    }
                    ForEach(model.speakers) { entry in
                        SpeakerRow(entry: entry, attendees: model.attendees.filter { name in
                            !model.speakers.contains { $0 !== entry && $0.name == name }
                        }, undo: { model.undo(entry) }, audio: model.audio, player: model.player,
                           knownPeople: model.namesToSuggest,
                           setIgnored: { model.setIgnored(entry, $0) }, busy: model.saving)
                    }
                    Section {
                        if model.canRemember {
                            Toggle("Remember these voices for later calls", isOn: $model.remember)
                            Text("Voiceprints stay on this Mac. Forget them anytime in Settings › Transcription.")
                                .font(.ui(.caption))
                                .foregroundColor(.secondary)
                        } else {
                            Text("To have TeamsWatcher recognize these people next time, turn on Remember "
                                 + "voices in Settings › Transcription (it applies to calls recorded after that).")
                                .font(.ui(.caption))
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
                Button("Close") {
                    model.player.stop()
                    close()
                }
                Button("Save") { model.save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.saving || model.changes.isEmpty)
            }
            .padding(12)
        }
        .frame(minWidth: 520, minHeight: 420)
        .onAppear { model.findClues() }
        .onDisappear { model.player.stop() }
    }
}

struct SpeakerRow: View {
    @ObservedObject var entry: SpeakerEntry
    var attendees: [String] = []
    var undo: () -> Void = {}
    var audio: URL? = nil
    var player: SnippetPlayer? = nil
    var knownPeople: [String: Int] = [:]
    var setIgnored: (Bool) -> Void = { _ in }
    var busy = false

    var body: some View {
        Section {
            ForEach(entry.samples) { sample in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let audio, let player {
                        PlaySnippetButton(player: player, id: sample.id.uuidString, url: audio,
                                          start: sample.start, end: sample.stop)
                    }
                    Text(sample.time)
                        .font(.ui(.caption).monospacedDigit())
                        .foregroundColor(.secondary)
                    Text("“\(sample.text)”")
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if entry.ignored {
                Text("Ignored: it keeps the label \(entry.label) and isn't asked about.")
                    .font(.ui(.caption)).foregroundColor(.secondary)
            } else {
                HStack {
                    NameField(text: $entry.name, prompt: entry.label, names: knownPeople)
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
                    Text(note).font(.ui(.caption)).foregroundColor(.secondary)
                }
            }
            if !entry.ignored && !entry.clues.isEmpty && (entry.autoNamed || !entry.named) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.autoNamed ? "Why it's \(entry.label):" : "Why:")
                        .font(.ui(.caption).bold()).foregroundColor(.secondary)
                    ForEach(entry.clues) { clue in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if let audio, let player {
                                PlaySnippetButton(player: player, id: clue.id.uuidString, url: audio, start: clue.at,
                                                  end: SnippetPlayer.end(start: clue.at, end: nil, text: clue.text) + 3)
                                    .help("Play this line and the answer after it")
                            }
                            Text(clockString(clue.at)).font(.ui(.caption).monospacedDigit()).foregroundColor(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("“\(clue.text)”").font(.ui(.caption)).textSelection(.enabled)
                                Text(clue.explanation).font(.ui(.caption2)).foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accent.opacity(0.06)))
            }
        } header: {
            HStack {
                Text(entry.label).font(.ui(.headline))
                Text(entry.spoke).foregroundColor(.secondary)
                if entry.recognized {
                    Text("recognized by voice").font(.ui(.caption)).foregroundColor(.green)
                }
                if entry.autoNamed {
                    Text("named from the conversation").font(.ui(.caption)).foregroundColor(Theme.accentText)
                    Spacer()
                    Button("Undo", action: undo)
                        .controlSize(.small)
                        .help("Put this voice back as unnamed, with \(entry.label) as a suggestion")
                }
                if entry.ignored {
                    Text("ignored").font(.ui(.caption)).foregroundColor(.secondary)
                    Spacer()
                    Button("Ask Again") { setIgnored(false) }
                        .controlSize(.small)
                        .disabled(busy)
                        .help("Ask about this voice again")
                } else if !entry.named {
                    Spacer()
                    Button("Ignore") { setIgnored(true) }
                        .controlSize(.small)
                        .disabled(busy)
                        .help("Stop asking about this voice, for one you won't name (several people mixed into one, say)")
                }
            }
        }
    }
}

// MARK: - Playing a line

/// Plays one stretch of a recording (a line someone said) and stops at its end.
final class SnippetPlayer: ObservableObject {
    /// Which line is playing, if any.
    @Published private(set) var playing: String?
    private var player: AVAudioPlayer?
    private var stopper: Timer?

    static let willPlay = Notification.Name("TeamsWatcherSnippetWillPlay")

    /// The end of a line: *end* when known, or a guess from its words, between 2 and 15 seconds.
    static func end(start: Double, end: Double?, text: String) -> Double {
        if let end, end > start { return end }
        let words = Double(text.split(whereSeparator: { $0.isWhitespace }).count)
        return start + min(15, max(2, words / 2.5 + 0.5))
    }

    func toggle(_ id: String, url: URL, start: Double, end: Double) {
        if playing == id {
            stop()
            return
        }
        if player?.url != url {
            player = try? AVAudioPlayer(contentsOf: url)
            player?.prepareToPlay()
        }
        guard let player else { return }
        stopper?.invalidate()
        // The meeting's own playback bar pauses, so the two don't talk over each other.
        NotificationCenter.default.post(name: Self.willPlay, object: self)
        let from = min(max(0, start - 0.4), player.duration)
        let to = min(end + 0.6, player.duration)
        player.currentTime = from
        player.play()
        playing = id
        let timer = Timer(timeInterval: max(0.5, to - from), repeats: false) { [weak self] _ in self?.stop() }
        RunLoop.main.add(timer, forMode: .common)
        stopper = timer
    }

    func stop() {
        stopper?.invalidate()
        stopper = nil
        player?.stop()
        playing = nil
    }
}

/// ▶ beside a quote: plays just that line from the kept recording; ■ stops it.
struct PlaySnippetButton: View {
    @ObservedObject var player: SnippetPlayer
    let id: String
    let url: URL
    let start: Double
    let end: Double

    var body: some View {
        let isPlaying = player.playing == id
        Button {
            player.toggle(id, url: url, start: start, end: end)
        } label: {
            Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill")
                .font(.system(size: 15))
                .foregroundColor(isPlaying ? Theme.accent : .secondary)
        }
        .buttonStyle(.borderless)
        .help(isPlaying ? "Stop" : "Hear this line")
        .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 4 }
    }
}

// MARK: - Names as you type

/// Everyone in your meetings (from ownscribe's meetings index) and every remembered voice,
/// with how many meetings each is in. Read from disk, so it works without the main window.
enum KnownPeople {
    static func load() -> [String: Int] {
        var counts: [String: Int] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
        let index = home.appendingPathComponent(".cache/ownscribe/meetings-index.json")
        if let data = try? Data(contentsOf: index),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let meetings = object["meetings"] as? [String: Any] {
            for case let meeting as [String: Any] in meetings.values {
                let entry = meeting["entry"] as? [String: Any] ?? [:]
                for name in entry["people"] as? [String] ?? [] { counts[name, default: 0] += 1 }
            }
        }
        let dataHome = ProcessInfo.processInfo.environment["XDG_DATA_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".local/share")
        if let data = try? Data(contentsOf: dataHome.appendingPathComponent("ownscribe/voices.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for case let person as [String: Any] in object["people"] as? [Any] ?? [] {
                if let name = person["name"] as? String { counts[name, default: 0] += 1 }
            }
        }
        return counts
    }

    /// Up to *limit* names matching what's typed: whole-name matches first, then any word
    /// ("net" finds "Arthur Nettleton"), the people you meet most first.
    static func matches(_ typed: String, in names: [String: Int], excluding: Set<String> = [],
                        limit: Int = 5) -> [String] {
        let query = typed.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        let skip = Set(excluding.map { $0.lowercased() })
        let found = names.compactMap { name, count -> (String, Int, Int)? in
            let lower = name.lowercased()
            guard lower != query, !skip.contains(lower) else { return nil }
            if lower.hasPrefix(query) { return (name, 0, count) }
            if lower.split(separator: " ").contains(where: { $0.hasPrefix(query) }) { return (name, 1, count) }
            return nil
        }
        return found.sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            if a.2 != b.2 { return a.2 > b.2 }
            return a.0.localizedCaseInsensitiveCompare(b.0) == .orderedAscending
        }
        .prefix(limit).map(\.0)
    }
}

/// A name field that offers matching names as you type: click one, or press Tab for the first.
struct NameField: View {
    @Binding var text: String
    var prompt = "Name"
    let names: [String: Int]
    var excluding: Set<String> = []
    @FocusState private var focused: Bool

    var body: some View {
        let suggestions = focused ? KnownPeople.matches(text, in: names, excluding: excluding) : []
        VStack(alignment: .leading, spacing: 5) {
            TextField("Name", text: $text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onKeyPress(.tab) {
                    guard let first = suggestions.first else { return .ignored }
                    text = first
                    return .handled
                }
            if !suggestions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(suggestions, id: \.self) { name in
                        Button(name) { text = name }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    Text("⇥ uses the first").font(.ui(.caption2)).foregroundColor(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
