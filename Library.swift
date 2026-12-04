// The TeamsWatcher window: every meeting in one place.
//
// Reads the recording folders directly (fast, no ownscribe process needed to browse):
// Transcript.md, Summary.md, actions.json and speakers.json. Uses ownscribe only to do
// things: ask about a meeting, name speakers, create a missing summary.

import AppKit
import AVFoundation
import SwiftUI

// MARK: - Data

struct MeetingItem: Identifiable, Hashable {
    let id: String  // the folder's path
    let folder: URL
    let title: String
    let started: Date
    var hasSummary: Bool
    var hasSpeakers: Bool
    var openActions: Int
    var unnamed: Int
}

struct TranscriptLine: Identifiable {
    let id = UUID()
    let start: Double
    var text: String
    var translation: String?
}

struct TranscriptTurn: Identifiable {
    let id = UUID()
    let speaker: String?
    let start: Double
    var lines: [TranscriptLine]
    var isBookmark = false
    /// A note typed for the bookmark during the call.
    var note: String?
}

struct ActionEntry: Identifiable, Hashable {
    let id: String
    let text: String
    let owner: String?
    let due: String?
    let dueDate: String?
    let at: Double?
    var done: Bool
    let meetingID: String
    let meetingTitle: String
    let started: Date
}

enum MeetingFiles {
    static func first(_ folder: URL, _ names: [String]) -> URL? {
        names.map { folder.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    static func transcript(_ f: URL) -> URL? { first(f, ["Transcript.md", "transcript.md"]) }
    static func summary(_ f: URL) -> URL? { first(f, ["Summary.md", "summary.md"]) }
    static func notes(_ f: URL) -> URL? { first(f, ["Notes.md", f.lastPathComponent + ".md"]) }
    static func audio(_ f: URL) -> URL? { first(f, ["recording.wav", "recording.flac", "recording.m4a"]) }
    static func followup(_ f: URL) -> URL? { first(f, ["Follow-up.md"]) }

    /// The summary template recorded in meeting.json ("project", "one-on-one", ...).
    static func template(_ f: URL) -> String? {
        guard let data = try? Data(contentsOf: f.appendingPathComponent("meeting.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["template"] as? String
    }
}

/// Summary templates, as ownscribe names them (see `ownscribe templates`).
let summaryTemplates: [(name: String, label: String)] = [
    ("meeting", "General meeting"), ("one-on-one", "One-on-one"), ("standup", "Stand-up"),
    ("client", "Client or vendor call"), ("project", "Project check-in"), ("brief", "Brief bullets"),
]

func summaryTemplateLabel(_ name: String?) -> String {
    guard let name else { return "General meeting" }
    return summaryTemplates.first { $0.name == name }?.label ?? name
}

/// A follow-up email draft: "Subject: …", a blank line, then the body.
struct FollowUpDraft {
    var subject: String
    var body: String

    init(subject: String, body: String) {
        self.subject = subject
        self.body = body
    }

    init?(text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }
        var subject = ""
        if rest.lowercased().hasPrefix("subject:") {
            let line = rest.prefix { $0 != "\n" }
            subject = String(line.dropFirst("subject:".count)).trimmingCharacters(in: .whitespaces)
            rest = String(rest.dropFirst(line.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.init(subject: subject, body: rest)
    }

    var text: String { "Subject: \(subject)\n\n\(body)\n" }

    /// The body as plain text for an email: **bold** markers removed.
    var plainBody: String { body.replacingOccurrences(of: "**", with: "") }
}

enum FolderNames {
    private static let patterns: [(NSRegularExpression, Bool)] = [
        (try! NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2}) [A-Za-z]{3} (\d{2})\.(\d{2})(?: – (.*?))?(?: \(\d+\))?$"#), false),
        (try! NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2}) (\d{2})(\d{2})(?: - (.*?))?(?: \(\d+\))?$"#), false),
        (try! NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2})_(\d{2})(\d{2})(?:_(.*))?$"#), true),
    ]

    /// Start time and title from a recording folder's name (current and older formats).
    static func parse(_ name: String) -> (Date, String?)? {
        let range = NSRange(name.startIndex..., in: name)
        for (regex, slug) in patterns {
            guard let m = regex.firstMatch(in: name, range: range) else { continue }
            func group(_ i: Int) -> String? {
                guard let r = Range(m.range(at: i), in: name) else { return nil }
                return String(name[r])
            }
            var parts = DateComponents()
            parts.year = Int(group(1) ?? "")
            parts.month = Int(group(2) ?? "")
            parts.day = Int(group(3) ?? "")
            parts.hour = Int(group(4) ?? "")
            parts.minute = Int(group(5) ?? "")
            guard let date = Calendar.current.date(from: parts) else { return nil }
            var title = group(6)?.trimmingCharacters(in: .whitespaces)
            if slug, let t = title { title = t.replacingOccurrences(of: "-", with: " ").capitalized(with: nil) }
            return (date, title?.isEmpty == false ? title : nil)
        }
        return nil
    }
}

enum TranscriptParser {
    private static let time = #"\[(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\]"#
    private static let header = try! NSRegularExpression(pattern: #"^\*\*([^*]+)\*\*\s+"# + time + #"\s*$"#)
    private static let stamped = try! NSRegularExpression(pattern: "^" + time + #"\s*(.*)$"#)

    private static func seconds(_ m: NSTextCheckingResult, _ s: String, from: Int) -> Double {
        func g(_ i: Int) -> Int {
            guard let r = Range(m.range(at: i), in: s) else { return 0 }
            return Int(s[r]) ?? 0
        }
        return Double(g(from) * 3600 + g(from + 1) * 60 + g(from + 2))
    }

    private static func text(_ m: NSTextCheckingResult, _ s: String, _ i: Int) -> String {
        guard let r = Range(m.range(at: i), in: s) else { return "" }
        return String(s[r])
    }

    /// Turns from a Transcript.md written by ownscribe, plus its duration line.
    static func parse(_ markdown: String) -> (turns: [TranscriptTurn], duration: String?, languages: String?) {
        var turns: [TranscriptTurn] = []
        var duration: String?
        var languages: String?
        var awaitingBody = false
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("# ") { continue }
            if line.hasPrefix("**Duration:**") {
                duration = line.replacingOccurrences(of: "**Duration:**", with: "").trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.hasPrefix("**Language:**") {
                languages = line.replacingOccurrences(of: "**Language:**", with: "").trimmingCharacters(in: .whitespaces)
                continue
            }
            let range = NSRange(line.startIndex..., in: line)
            if line.hasPrefix("> ★") {
                // "> ★ Bookmark [mm:ss]" or "> ★ Bookmark [mm:ss] — note typed during the call"
                let rest = line.replacingOccurrences(of: "> ★ Bookmark ", with: "")
                var start = 0.0
                var note: String?
                if let m = stamped.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                    start = seconds(m, rest, from: 1)
                    let tail = text(m, rest, 4).trimmingCharacters(in: .whitespaces)
                    if tail.hasPrefix("—") {
                        let n = tail.dropFirst().trimmingCharacters(in: .whitespaces)
                        note = n.isEmpty ? nil : n
                    }
                }
                turns.append(TranscriptTurn(speaker: nil, start: start, lines: [], isBookmark: true, note: note))
                continue
            }
            if line.hasPrefix("> ↳") {
                let translation = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if var turn = turns.last, !turn.lines.isEmpty {
                    turn.lines[turn.lines.count - 1].translation = translation
                    turns[turns.count - 1] = turn
                }
                continue
            }
            if let m = header.firstMatch(in: line, range: range) {
                turns.append(TranscriptTurn(speaker: text(m, line, 1).trimmingCharacters(in: .whitespaces),
                                            start: seconds(m, line, from: 2), lines: []))
                awaitingBody = true
                continue
            }
            if let m = stamped.firstMatch(in: line, range: range) {
                let entry = TranscriptLine(start: seconds(m, line, from: 1), text: text(m, line, 4))
                if turns.isEmpty || turns[turns.count - 1].isBookmark {
                    let speaker = turns.last(where: { !$0.isBookmark })?.speaker
                    turns.append(TranscriptTurn(speaker: speaker, start: entry.start, lines: []))
                }
                turns[turns.count - 1].lines.append(entry)
                awaitingBody = false
                continue
            }
            // Body line under a speaker header, or loose text.
            if turns.isEmpty { turns.append(TranscriptTurn(speaker: nil, start: 0, lines: [])) }
            let start = awaitingBody ? turns[turns.count - 1].start : (turns[turns.count - 1].lines.last?.start ?? 0)
            turns[turns.count - 1].lines.append(TranscriptLine(start: start, text: line))
            awaitingBody = false
        }
        return (turns.filter { $0.isBookmark || !$0.lines.isEmpty }, duration, languages)
    }
}

func clockString(_ seconds: Double) -> String {
    let total = Int(seconds)
    let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

enum ActionsFile {
    static func url(_ folder: URL) -> URL { folder.appendingPathComponent("actions.json") }

    static func read(_ folder: URL) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: url(folder)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return object["items"] as? [[String: Any]] ?? []
    }

    /// Sets "done" on one item in place, keeping everything else in the file.
    static func setDone(_ folder: URL, id: String, done: Bool) -> Bool {
        guard let data = try? Data(contentsOf: url(folder)),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var items = object["items"] as? [[String: Any]] else { return false }
        guard let index = items.firstIndex(where: { $0["id"] as? String == id }) else { return false }
        items[index]["done"] = done
        object["items"] = items
        guard let out = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        else { return false }
        return (try? out.write(to: url(folder))) != nil
    }
}

// MARK: - Model

final class LibraryModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case summary = "Summary", transcript = "Transcript", actions = "Action Items", followup = "Follow-up Email"
        case speakers = "Speakers", ask = "Ask"
        var id: String { rawValue }
    }

    static let actionsID = "__actions__"
    static let liveID = "__live__"

    @Published var meetings: [MeetingItem] = []
    @Published var selection: String?
    @Published var searchText = "" { didSet { if !searchText.isEmpty { buildIndexIfNeeded() } } }
    @Published var tab: Tab = .summary
    @Published var actions: [ActionEntry] = []
    @Published var showDoneActions = false
    @Published var indexReady = false
    /// Where the transcript should scroll to (seconds), set by clicking an action item's time.
    @Published var scrollTarget: Double?
    @Published var busyMessage: String?
    /// Goes up each time an ownscribe run finishes, so open views reload their files.
    @Published var revision = 0
    /// A call is being recorded: the sidebar shows "Live now".
    @Published var liveActive = false
    @Published var liveTitle: String?
    /// The live call page (macOS 26 and later), supplied by the app.
    var liveView: (() -> AnyView)?

    var rootPath = ""
    var ownscribePath = ""
    var openNotes: ((String) -> Void)?
    private var index: [String: String] = [:]  // folder → lowercased transcript + summary
    private var askModels: [String: AskModel] = [:]
    private var speakersModels: [String: SpeakersModel] = [:]

    var selectedMeeting: MeetingItem? { meetings.first { $0.id == selection } }

    func reload(then done: (() -> Void)? = nil) {
        let root = URL(fileURLWithPath: rootPath)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = Self.scan(root)
            let actions = Self.loadActions(found)
            DispatchQueue.main.async {
                guard let self else { return }
                self.meetings = found
                self.actions = actions
                self.index = [:]
                self.indexReady = false
                if !self.searchText.isEmpty { self.buildIndexIfNeeded() }
                if self.selection == nil { self.selection = found.first?.id }
                done?()
            }
        }
    }

    static func scan(_ root: URL) -> [MeetingItem] {
        let fm = FileManager.default
        func children(_ url: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles])) ?? []
        }
        var folders: [URL] = []
        for child in children(root) {
            let name = child.lastPathComponent
            if name.count == 4, Int(name) != nil {
                for month in children(child) where month.lastPathComponent.range(of: #"^\d{4}-\d{2}"#, options: .regularExpression) != nil {
                    folders += children(month)
                }
            } else {
                folders.append(child)
            }
        }
        var items: [MeetingItem] = []
        for folder in folders {
            guard let (date, title) = FolderNames.parse(folder.lastPathComponent) else { continue }
            let transcript = MeetingFiles.transcript(folder)
            let summary = MeetingFiles.summary(folder)
            guard transcript != nil || summary != nil || MeetingFiles.notes(folder) != nil else { continue }
            let actions = ActionsFile.read(folder)
            var unnamed = 0
            var hasSpeakers = false
            if let data = try? Data(contentsOf: folder.appendingPathComponent("speakers.json")),
               let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let speakers = record["speakers"] as? [[String: Any]] {
                hasSpeakers = !speakers.isEmpty
                unnamed = speakers.filter {
                    !($0["named"] as? Bool ?? false) && (($0["label"] as? String) ?? "").hasPrefix("Speaker ")
                }.count
            }
            items.append(MeetingItem(id: folder.path, folder: folder, title: title ?? "Recording", started: date,
                                     hasSummary: summary != nil, hasSpeakers: hasSpeakers,
                                     openActions: actions.filter { !($0["done"] as? Bool ?? false) }.count,
                                     unnamed: unnamed))
        }
        return items.sorted { $0.started > $1.started }
    }

    static func loadActions(_ meetings: [MeetingItem]) -> [ActionEntry] {
        meetings.flatMap { meeting in
            ActionsFile.read(meeting.folder).compactMap { raw -> ActionEntry? in
                guard let text = raw["text"] as? String, let id = raw["id"] as? String else { return nil }
                return ActionEntry(id: id, text: text, owner: raw["owner"] as? String, due: raw["due"] as? String,
                                   dueDate: raw["due_date"] as? String, at: (raw["at"] as? NSNumber)?.doubleValue,
                                   done: raw["done"] as? Bool ?? false, meetingID: meeting.id,
                                   meetingTitle: meeting.title, started: meeting.started)
            }
        }
    }

    private func buildIndexIfNeeded() {
        guard index.isEmpty, !indexReady else { return }
        let meetings = self.meetings
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var built: [String: String] = [:]
            for meeting in meetings {
                var text = ""
                for url in [MeetingFiles.transcript(meeting.folder), MeetingFiles.summary(meeting.folder)].compactMap({ $0 }) {
                    text += ((try? String(contentsOf: url, encoding: .utf8)) ?? "") + "\n"
                }
                built[meeting.id] = text.lowercased()
            }
            DispatchQueue.main.async {
                self?.index = built
                self?.indexReady = true
            }
        }
    }

    /// Meetings matching the search: title, or (once indexed) anything said or summarized.
    var filtered: [MeetingItem] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return meetings }
        let words = query.split(separator: " ").map(String.init)
        return meetings.filter { meeting in
            let haystack = meeting.title.lowercased() + "\n" + (index[meeting.id] ?? "")
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    var openActionCount: Int { actions.filter { !$0.done }.count }

    func setDone(_ entry: ActionEntry, _ done: Bool) {
        guard ActionsFile.setDone(URL(fileURLWithPath: entry.meetingID), id: entry.id, done: done) else { return }
        if let i = actions.firstIndex(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            actions[i].done = done
        }
        if let m = meetings.firstIndex(where: { $0.id == entry.meetingID }) {
            meetings[m].openActions = actions.filter { $0.meetingID == entry.meetingID && !$0.done }.count
        }
    }

    func show(meetingID: String, at seconds: Double?) {
        selection = meetingID
        tab = .transcript
        scrollTarget = seconds
    }

    func askModel(for meeting: MeetingItem) -> AskModel {
        if let model = askModels[meeting.id] { return model }
        let model = AskModel()
        model.ownscribePath = ownscribePath
        model.folder = meeting.id
        askModels[meeting.id] = model
        return model
    }

    func speakersModel(for meeting: MeetingItem) -> SpeakersModel {
        if let model = speakersModels[meeting.id] { return model }
        let model = SpeakersModel()
        model.ownscribePath = ownscribePath
        model.onSaved = { [weak self] _ in
            self?.speakersModels[meeting.id] = nil
            self?.reload()
        }
        model.load(folder: meeting.id)
        speakersModels[meeting.id] = model
        return model
    }

    /// Runs ownscribe in the background, then reloads. With *follow*, stays on that meeting
    /// even if ownscribe renamed its folder (Create Summary retitles it).
    func run(_ args: [String], message: String, follow: MeetingItem? = nil) {
        guard busyMessage == nil, FileManager.default.isExecutableFile(atPath: ownscribePath) else { return }
        busyMessage = message
        let before = Set(meetings.map(\.id))
        let path = ownscribePath
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = shellPath
            process.environment = env
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
            DispatchQueue.main.async {
                guard let self else { return }
                self.busyMessage = nil
                self.revision += 1
                self.reload { [weak self] in
                    guard let self, let follow, !self.meetings.contains(where: { $0.id == follow.id }) else { return }
                    let sameTime = self.meetings.filter { $0.started == follow.started }
                    if let moved = sameTime.first(where: { !before.contains($0.id) }) ?? sameTime.first {
                        self.selection = moved.id
                    }
                }
            }
        }
    }
}

final class AudioPlayback: ObservableObject {
    @Published var playing = false
    @Published var folder: URL?
    private var player: AVAudioPlayer?

    func play(_ url: URL, at seconds: Double) {
        if player?.url != url { player = try? AVAudioPlayer(contentsOf: url) }
        guard let player else { return }
        player.currentTime = max(0, seconds - 1)
        player.play()
        playing = true
        folder = url.deletingLastPathComponent()
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying { player.pause() } else { player.play() }
        playing = player.isPlaying
    }

    func stop() {
        player?.stop()
        playing = false
    }
}

// MARK: - Views

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @StateObject private var audio = AudioPlayback()

    private static let monthFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        return f
    }()

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                if model.liveActive, model.liveView != nil {
                    Section {
                        Label {
                            Text(model.liveTitle.map { "Live now · \($0)" } ?? "Live now").lineLimit(1)
                        } icon: {
                            Image(systemName: "record.circle").foregroundColor(.red)
                                .symbolEffect(.pulse, options: .repeating)
                        }
                        .tag(LibraryModel.liveID)
                    }
                }
                Section {
                    Label {
                        HStack {
                            Text("Action Items")
                            Spacer()
                            if model.openActionCount > 0 {
                                Text("\(model.openActionCount)").foregroundColor(.secondary).monospacedDigit()
                            }
                        }
                    } icon: {
                        Image(systemName: "checklist")
                    }
                    .tag(LibraryModel.actionsID)
                }
                ForEach(monthGroups, id: \.0) { month, items in
                    Section(month) {
                        ForEach(items) { meeting in
                            MeetingRow(meeting: meeting).tag(meeting.id)
                        }
                    }
                }
                if !model.searchText.isEmpty && !model.indexReady {
                    Text("Searching transcripts…").font(.caption).foregroundColor(.secondary)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 420)
        } detail: {
            if model.selection == LibraryModel.liveID {
                if model.liveActive, let liveView = model.liveView {
                    liveView()
                } else {
                    VStack(spacing: 8) {
                        Text("The call has ended.").font(.headline)
                        Text("It appears in the list once it's transcribed.").foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if model.selection == LibraryModel.actionsID {
                ActionItemsView(model: model)
            } else if let meeting = model.selectedMeeting {
                MeetingDetailView(model: model, audio: audio, meeting: meeting)
                    .id(meeting.id)
            } else {
                Text(model.meetings.isEmpty ? "No meetings yet." : "Choose a meeting.")
                    .foregroundColor(.secondary)
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search meetings")
        .toolbar {
            ToolbarItem {
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reload the meetings")
            }
        }
        .frame(minWidth: 860, minHeight: 520)
    }

    private var monthGroups: [(String, [MeetingItem])] {
        var order: [String] = []
        var groups: [String: [MeetingItem]] = [:]
        for meeting in model.filtered {
            let key = Self.monthFormat.string(from: meeting.started)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(meeting)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }
}

struct MeetingRow: View {
    let meeting: MeetingItem

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d · h:mm a"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(meeting.title).lineLimit(1)
            HStack(spacing: 6) {
                Text(Self.format.string(from: meeting.started))
                if meeting.hasSummary { Image(systemName: "text.alignleft").help("Has a summary") }
                if meeting.openActions > 0 {
                    Label("\(meeting.openActions)", systemImage: "checklist").help("Open action items")
                }
                if meeting.unnamed > 0 {
                    Label("\(meeting.unnamed)", systemImage: "person.crop.circle.badge.questionmark")
                        .help("Voices to name")
                }
            }
            .font(.caption)
            .foregroundColor(.secondary)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 2)
    }
}

struct MeetingDetailView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var audio: AudioPlayback
    let meeting: MeetingItem
    @State private var turns: [TranscriptTurn] = []
    @State private var duration: String?
    @State private var languages: String?
    @State private var summary: String?
    @State private var template: String?

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .short
        return f
    }()

    var tabs: [LibraryModel.Tab] {
        LibraryModel.Tab.allCases.filter { $0 != .speakers || meeting.hasSpeakers }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(meeting.title).font(.title2.bold()).textSelection(.enabled)
                Text([Self.format.string(from: meeting.started), duration, languageNames].compactMap { $0 }
                        .joined(separator: " · "))
                    .foregroundColor(.secondary)
                HStack {
                    Picker("", selection: $model.tab) {
                        ForEach(tabs) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    if let message = model.busyMessage {
                        ProgressView().controlSize(.small)
                        Text(message).font(.caption).foregroundColor(.secondary)
                    }
                    if audio.playing, audio.folder == meeting.folder {
                        Button { audio.toggle() } label: { Image(systemName: "pause.fill") }.help("Pause")
                    }
                    Button { model.openNotes?(meeting.id) } label: { Image(systemName: "doc.text") }
                        .help("Open the notes file")
                    Button { NSWorkspace.shared.activateFileViewerSelecting([meeting.folder]) } label: {
                        Image(systemName: "folder")
                    }
                    .help("Show in Finder")
                }
            }
            .padding(16)
            Divider()
            switch model.tab {
            case .summary: summaryView
            case .transcript: transcriptView
            case .actions: ActionList(model: model, entries: model.actions.filter { $0.meetingID == meeting.id },
                                      showMeeting: false)
            case .followup: FollowUpView(model: model, meeting: meeting)
            case .speakers:
                SpeakersView(model: model.speakersModel(for: meeting),
                             openNotes: { model.openNotes?(meeting.id) },
                             chooseRecording: {},
                             close: { model.tab = .summary })
            case .ask: AskView(model: model.askModel(for: meeting))
            }
        }
        .onAppear(perform: load)
        .onChange(of: meeting.hasSummary) { _, _ in load() }
        .onChange(of: model.revision) { _, _ in load() }
    }

    private var languageNames: String? {
        guard let languages, languages.contains(",") else { return nil }
        let names = languages.split(separator: ",").map { code -> String in
            let c = code.trimmingCharacters(in: .whitespaces)
            return Locale.current.localizedString(forLanguageCode: c) ?? c
        }
        return names.joined(separator: ", ")
    }

    private func load() {
        if let url = MeetingFiles.transcript(meeting.folder), let text = try? String(contentsOf: url, encoding: .utf8) {
            let parsed = TranscriptParser.parse(text)
            turns = parsed.turns
            duration = parsed.duration
            languages = parsed.languages
        }
        summary = MeetingFiles.summary(meeting.folder).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        template = MeetingFiles.template(meeting.folder)
        if model.tab == .speakers && !meeting.hasSpeakers { model.tab = .summary }
    }

    @ViewBuilder private var summaryView: some View {
        if let summary {
            let query = model.searchText.trimmingCharacters(in: .whitespaces).lowercased()
            let text = NSMutableAttributedString(attributedString:
                DocumentBuilder.summary(summary.replacingOccurrences(of: "# Meeting Summary", with: "")))
            let _ = DocumentBuilder.highlight(text, query)
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Menu {
                        ForEach(summaryTemplates, id: \.name) { template in
                            Button(template.label) { rewriteSummary(template.name) }
                                .disabled(template.name == (self.template ?? "meeting"))
                        }
                    } label: {
                        Text("Template: \(summaryTemplateLabel(self.template))").font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(model.busyMessage != nil || MeetingFiles.transcript(meeting.folder) == nil)
                    .help("Rewrite the summary for this kind of meeting. The folder keeps its name.")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                DocumentText(text: text, contentKey: "summary|\(meeting.id)|\(summary.count)|\(query)")
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("No summary for this meeting.").font(.headline)
                Text("Create one now with the local model. It takes about a minute per hour of meeting.")
                    .foregroundColor(.secondary)
                if let transcript = MeetingFiles.transcript(meeting.folder) {
                    Button("Create Summary") {
                        model.run(["summarize", transcript.path], message: "Summarizing…", follow: meeting)
                    }
                    .disabled(model.busyMessage != nil)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private var transcriptView: some View {
        if turns.isEmpty {
            Text("No transcript.").foregroundColor(.secondary).padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            let audioURL = MeetingFiles.audio(meeting.folder)
            let query = model.searchText.trimmingCharacters(in: .whitespaces).lowercased()
            let (text, anchors) = DocumentBuilder.transcript(turns, query: query, hasAudio: audioURL != nil)
            DocumentText(text: text, contentKey: "transcript|\(meeting.id)|\(turns.count)|\(query)",
                         scrollRequest: scrollRequest(anchors),
                         onLink: { url in
                             guard let audioURL, let seconds = Double(url.absoluteString.dropFirst("tw-play:".count))
                             else { return }
                             audio.play(audioURL, at: seconds)
                         })
        }
    }

    private func rewriteSummary(_ name: String) {
        guard let transcript = MeetingFiles.transcript(meeting.folder) else { return }
        model.run(["summarize", transcript.path, "--template", name, "--keep-title"],
                  message: "Rewriting the summary as \(summaryTemplateLabel(name).lowercased())…", follow: meeting)
    }

    /// Where to scroll for an action item's "at" time: the turn it falls in.
    private func scrollRequest(_ anchors: [(Double, Int)]) -> (location: Int, id: UUID)? {
        guard let target = model.scrollTarget else { return nil }
        let location = anchors.last { $0.0 <= target + 1 }?.1 ?? 0
        DispatchQueue.main.async { model.scrollTarget = nil }
        return (location, UUID())
    }
}

/// The meeting's follow-up email draft: edit it, redraft it shorter or more formal, copy it,
/// or open it as a new email. Nothing is sent by TeamsWatcher.
struct FollowUpView: View {
    @ObservedObject var model: LibraryModel
    let meeting: MeetingItem
    @State private var subject = ""
    @State private var emailBody = ""
    @State private var loaded = false
    @State private var copied = false

    private var hasDraft: Bool { loaded && !emailBody.isEmpty }
    private var canDraft: Bool {
        MeetingFiles.summary(meeting.folder) != nil || MeetingFiles.transcript(meeting.folder) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasDraft {
                HStack(spacing: 8) {
                    Text("Subject").foregroundColor(.secondary)
                    TextField("Subject", text: $subject)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(save)
                }
                TextEditor(text: $emailBody)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
                    .onChange(of: emailBody) { _, _ in copied = false }
                HStack(spacing: 8) {
                    Button("Shorter") { redraft("shorter") }
                    Button("More Formal") { redraft("formal") }
                    Button("Friendlier") { redraft("friendly") }
                    Button("Again") { redraft("default") }
                        .help("Write a new draft")
                    Spacer()
                    if copied { Text("Copied").font(.caption).foregroundColor(.secondary) }
                    Button("Copy") { copy() }
                    Button("Open as Email") { openEmail() }
                        .keyboardShortcut(.defaultAction)
                        .help("Opens a new message in your email app. Add the recipients there.")
                }
                .disabled(model.busyMessage != nil)
                Text("A draft from the local model. Check names, dates and promises before sending.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text("No follow-up email yet.").font(.headline)
                Text(canDraft
                     ? "Draft one from this meeting's summary and action items with the local model."
                     : "This meeting has no summary or transcript to write from.")
                    .foregroundColor(.secondary)
                if canDraft {
                    Button("Draft Follow-up Email") { redraft("default") }
                        .disabled(model.busyMessage != nil)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: load)
        .onChange(of: model.revision) { _, _ in load() }
        .onDisappear(perform: save)
    }

    private var draft: FollowUpDraft { FollowUpDraft(subject: subject, body: emailBody) }

    private func load() {
        let text = MeetingFiles.followup(meeting.folder).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let parsed = text.flatMap(FollowUpDraft.init(text:))
        subject = parsed?.subject ?? ""
        emailBody = parsed?.body ?? ""
        loaded = true
    }

    /// Keeps hand edits in Follow-up.md.
    private func save() {
        guard hasDraft else { return }
        let url = meeting.folder.appendingPathComponent("Follow-up.md")
        let current = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if current != draft.text { try? draft.text.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func redraft(_ style: String) {
        save()
        model.run(["followup", meeting.folder.path, "--style", style], message: "Drafting the follow-up email…")
    }

    private func copy() {
        save()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("Subject: \(subject)\n\n\(draft.plainBody)", forType: .string)
        copied = true
    }

    private func openEmail() {
        save()
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.queryItems = [URLQueryItem(name: "subject", value: subject),
                            URLQueryItem(name: "body", value: draft.plainBody)]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
}

struct ActionItemsView: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Action Items").font(.title2.bold())
                Spacer()
                Picker("", selection: $model.showDoneActions) {
                    Text("Open").tag(false)
                    Text("All").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(16)
            Divider()
            ActionList(model: model, entries: model.actions, showMeeting: true)
        }
    }
}

struct ActionList: View {
    @ObservedObject var model: LibraryModel
    let entries: [ActionEntry]
    let showMeeting: Bool

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d"
        return f
    }()

    var visible: [ActionEntry] {
        (model.showDoneActions || !showMeeting) ? entries : entries.filter { !$0.done }
    }

    var body: some View {
        if visible.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(entries.isEmpty ? "No action items." : "Nothing open. Nice.").font(.headline)
                if entries.isEmpty {
                    Text("Action items are listed after each call by the local model. For older meetings, run "
                         + "`ownscribe actions extract --missing` in Terminal.")
                        .foregroundColor(.secondary)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            List {
                ForEach(groups, id: \.0) { meetingID, items in
                    Section {
                        ForEach(items) { entry in row(entry) }
                    } header: {
                        if showMeeting, let first = items.first {
                            Button("\(Self.format.string(from: first.started)) · \(first.meetingTitle)") {
                                model.selection = meetingID
                                model.tab = .actions
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
            }
        }
    }

    private var groups: [(String, [ActionEntry])] {
        var order: [String] = []
        var map: [String: [ActionEntry]] = [:]
        for entry in visible {
            if map[entry.meetingID] == nil { order.append(entry.meetingID) }
            map[entry.meetingID, default: []].append(entry)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    private func row(_ entry: ActionEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("", isOn: Binding(get: { entry.done }, set: { model.setDone(entry, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .strikethrough(entry.done)
                    .foregroundColor(entry.done ? .secondary : .primary)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    if let owner = entry.owner { Label(owner, systemImage: "person") }
                    if let due = entry.dueDate ?? entry.due { Label(due, systemImage: "calendar") }
                    if let at = entry.at {
                        Button("at \(clockString(at))") { model.show(meetingID: entry.meetingID, at: at) }
                            .buttonStyle(.link)
                            .help("Show this moment in the transcript")
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Selectable documents
//
// SwiftUI Text only selects within one view at a time, so the summary and transcript
// are rendered into one NSTextView: drag-select across everything, ⌘A, ⌘C, ⌘F.

struct DocumentText: NSViewRepresentable {
    let text: NSAttributedString
    /// Changes when the content should be replaced (so typing elsewhere doesn't reset selection).
    let contentKey: String
    /// Character location to scroll to; a new id asks again.
    var scrollRequest: (location: Int, id: UUID)?
    var onLink: ((URL) -> Void)?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var contentKey = ""
        var scrollID: UUID?
        var onLink: ((URL) -> Void)?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url else { return false }
            if url.scheme == "tw-play" {
                onLink?(url)
                return true
            }
            NSWorkspace.shared.open(url)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
            textView.textContainerInset = NSSize(width: 14, height: 14)
            textView.delegate = context.coordinator
            textView.linkTextAttributes = [
                .foregroundColor: NSColor.linkColor,
                .cursor: NSCursor.pointingHand,
            ]
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        context.coordinator.onLink = onLink
        if context.coordinator.contentKey != contentKey {
            context.coordinator.contentKey = contentKey
            textView.textStorage?.setAttributedString(text)
            textView.scrollToBeginningOfDocument(nil)
        }
        if let request = scrollRequest, request.id != context.coordinator.scrollID {
            context.coordinator.scrollID = request.id
            let location = min(request.location, textView.string.utf16.count)
            DispatchQueue.main.async {
                textView.layoutManager?.ensureLayout(for: textView.textContainer!)
                let range = NSRange(location: location, length: 0)
                if let rect = textView.layoutManager.map({ lm -> NSRect in
                    let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: location, length: 1),
                                               actualCharacterRange: nil)
                    return lm.boundingRect(forGlyphRange: glyphs, in: textView.textContainer!)
                }) {
                    textView.scroll(NSPoint(x: 0, y: max(0, rect.minY - 8)))
                } else {
                    textView.scrollRangeToVisible(range)
                }
                textView.setSelectedRange(range)
            }
        }
    }
}

enum DocumentBuilder {
    static let bodySize: CGFloat = 14

    private static func paragraph(indent: CGFloat = 0, hanging: CGFloat = 0, before: CGFloat = 0,
                                  after: CGFloat = 4) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = indent
        p.headIndent = indent + hanging
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after
        p.lineSpacing = 2
        if hanging > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: indent + hanging)] }
        return p
    }

    /// Bold, italics, code and links from one line of Markdown.
    static func inline(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor) -> NSMutableAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var font = NSFont.systemFont(ofSize: size, weight: intent.contains(.stronglyEmphasized) ? .semibold : weight)
            if intent.contains(.code) { font = .monospacedSystemFont(ofSize: size * 0.92, weight: .regular) }
            if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if let link = run.link { attrs[.link] = link }
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }

    static func summary(_ markdown: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var first = true
        for raw in markdown.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let level = CGFloat(raw.prefix { $0 == " " }.count / 2)
            var line: NSMutableAttributedString
            var style: NSParagraphStyle
            if trimmed.hasPrefix("### ") {
                line = inline(String(trimmed.dropFirst(4)), size: bodySize + 0.5, weight: .semibold)
                style = paragraph(before: first ? 0 : 8)
            } else if trimmed.hasPrefix("## ") {
                line = inline(String(trimmed.dropFirst(3)), size: bodySize + 3, weight: .semibold)
                style = paragraph(before: first ? 0 : 14, after: 6)
            } else if trimmed.hasPrefix("# ") {
                line = inline(String(trimmed.dropFirst(2)), size: bodySize + 6, weight: .bold)
                style = paragraph(before: first ? 0 : 16, after: 8)
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                line = NSMutableAttributedString(string: "•\t", attributes: [
                    .font: NSFont.systemFont(ofSize: bodySize), .foregroundColor: NSColor.secondaryLabelColor])
                line.append(inline(trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces), size: bodySize))
                style = paragraph(indent: 4 + level * 18, hanging: 14)
            } else if let m = trimmed.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                line = NSMutableAttributedString(string: trimmed[m].trimmingCharacters(in: .whitespaces) + "\t",
                                                 attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .regular),
                                                              .foregroundColor: NSColor.secondaryLabelColor])
                line.append(inline(String(trimmed[m.upperBound...]), size: bodySize))
                style = paragraph(indent: 4 + level * 18, hanging: 22)
            } else {
                line = inline(trimmed, size: bodySize)
                style = paragraph(indent: level * 18, after: 8)
            }
            line.append(NSAttributedString(string: "\n"))
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            out.append(line)
            first = false
        }
        return out
    }

    private static let palette: [NSColor] = [.systemBlue, .systemOrange, .systemPurple, .systemGreen,
                                             .systemPink, .systemTeal, .systemBrown, .systemIndigo]

    static func speakerColor(_ speaker: String?) -> NSColor {
        guard let speaker else { return .secondaryLabelColor }
        let hash = speaker.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[hash % palette.count]
    }

    /// The transcript, plus where each turn starts (seconds → character location).
    static func transcript(_ turns: [TranscriptTurn], query: String, hasAudio: Bool)
        -> (NSAttributedString, [(Double, Int)]) {
        let out = NSMutableAttributedString()
        var anchors: [(Double, Int)] = []
        let body = NSFont.systemFont(ofSize: bodySize)
        let small = NSFont.monospacedDigitSystemFont(ofSize: bodySize - 2, weight: .regular)
        func time(_ seconds: Double) -> NSAttributedString {
            var attrs: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: NSColor.secondaryLabelColor]
            if hasAudio {
                attrs[.link] = URL(string: "tw-play:\(seconds)")!
                attrs[.toolTip] = "Play from here"
            }
            return NSAttributedString(string: clockString(seconds), attributes: attrs)
        }
        for turn in turns {
            let start = out.length
            if turn.isBookmark {
                let line = NSMutableAttributedString(string: "★ Bookmark at \(clockString(turn.start))", attributes: [
                    .font: NSFont.systemFont(ofSize: bodySize - 1, weight: .semibold), .foregroundColor: NSColor.systemOrange])
                if let note = turn.note {
                    line.append(NSAttributedString(string: " — \(note)", attributes: [
                        .font: NSFont.systemFont(ofSize: bodySize - 1), .foregroundColor: NSColor.systemOrange]))
                }
                line.append(NSAttributedString(string: "\n"))
                line.addAttribute(.paragraphStyle, value: paragraph(before: 4, after: 10),
                                  range: NSRange(location: 0, length: line.length))
                out.append(line)
                continue
            }
            anchors.append((turn.start, start))
            let header = NSMutableAttributedString(string: turn.speaker ?? "Unknown", attributes: [
                .font: NSFont.systemFont(ofSize: bodySize, weight: .semibold), .foregroundColor: speakerColor(turn.speaker)])
            header.append(NSAttributedString(string: "   ", attributes: [.font: body]))
            header.append(time(turn.start))
            header.append(NSAttributedString(string: "\n"))
            header.addAttribute(.paragraphStyle, value: paragraph(before: out.length == 0 ? 0 : 10, after: 2),
                                range: NSRange(location: 0, length: header.length))
            out.append(header)
            for line in turn.lines {
                let text = NSMutableAttributedString(string: line.text + "\n", attributes: [
                    .font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph(after: 3),
                    .toolTip: clockString(line.start)])
                if let translation = line.translation {
                    let italic = NSFontManager.shared.convert(NSFont.systemFont(ofSize: bodySize - 0.5),
                                                              toHaveTrait: .italicFontMask)
                    text.append(NSAttributedString(string: "↳ " + translation + "\n", attributes: [
                        .font: italic, .foregroundColor: NSColor.secondaryLabelColor,
                        .paragraphStyle: paragraph(indent: 0, after: 5)]))
                }
                out.append(text)
            }
        }
        highlight(out, query)
        return (out, anchors)
    }

    static func highlight(_ text: NSMutableAttributedString, _ query: String) {
        let haystack = text.string as NSString
        for word in query.split(separator: " ") where word.count > 1 {
            var range = NSRange(location: 0, length: haystack.length)
            while true {
                let found = haystack.range(of: String(word), options: .caseInsensitive, range: range)
                if found.location == NSNotFound { break }
                text.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.45), range: found)
                let next = found.location + found.length
                range = NSRange(location: next, length: haystack.length - next)
            }
        }
    }
}
