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
        case summary = "Summary", transcript = "Transcript", actions = "Action Items", speakers = "Speakers", ask = "Ask"
        var id: String { rawValue }
    }

    static let actionsID = "__actions__"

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
            if model.selection == LibraryModel.actionsID {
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
        if model.tab == .speakers && !meeting.hasSpeakers { model.tab = .summary }
    }

    @ViewBuilder private var summaryView: some View {
        if let summary {
            ScrollView {
                MarkdownBlock(text: summary.replacingOccurrences(of: "# Meeting Summary", with: ""))
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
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

    private var transcriptView: some View {
        let audioURL = MeetingFiles.audio(meeting.folder)
        let query = model.searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if turns.isEmpty {
                        Text("No transcript.").foregroundColor(.secondary)
                    }
                    ForEach(turns) { turn in
                        TurnView(turn: turn, query: query, audioURL: audioURL, audio: audio).id(turn.id)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { scroll(proxy) }
            .onChange(of: model.scrollTarget) { _, _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let target = model.scrollTarget else { return }
        let turn = turns.last { !$0.isBookmark && $0.start <= target + 1 } ?? turns.first
        if let turn {
            DispatchQueue.main.async { withAnimation { proxy.scrollTo(turn.id, anchor: .top) } }
        }
        model.scrollTarget = nil
    }
}

struct TurnView: View {
    let turn: TranscriptTurn
    let query: String
    let audioURL: URL?
    @ObservedObject var audio: AudioPlayback

    var body: some View {
        if turn.isBookmark {
            Label {
                Text("Bookmark at \(clockString(turn.start))").bold()
                    + Text(turn.note.map { " — \($0)" } ?? "")
            } icon: {
                Image(systemName: "bookmark.fill")
            }
            .foregroundColor(.orange)
            .font(.callout)
            .textSelection(.enabled)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(turn.speaker ?? "Unknown").font(.headline).foregroundColor(color(for: turn.speaker))
                    timeButton(turn.start)
                }
                ForEach(turn.lines) { line in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(highlighted(line.text)).textSelection(.enabled)
                        if let translation = line.translation {
                            Text(highlighted(translation)).italic().foregroundColor(.secondary).textSelection(.enabled)
                        }
                    }
                    .help(clockString(line.start))
                }
            }
        }
    }

    @ViewBuilder private func timeButton(_ seconds: Double) -> some View {
        if let audioURL {
            Button(clockString(seconds)) { audio.play(audioURL, at: seconds) }
                .buttonStyle(.link)
                .font(.caption.monospacedDigit())
                .help("Play from here")
        } else {
            Text(clockString(seconds)).font(.caption.monospacedDigit()).foregroundColor(.secondary)
        }
    }

    private func highlighted(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard !query.isEmpty else { return out }
        for word in query.split(separator: " ") where word.count > 1 {
            var searchStart = out.startIndex
            while searchStart < out.endIndex,
                  let range = out[searchStart...].range(of: String(word), options: .caseInsensitive) {
                out[range].backgroundColor = .yellow.opacity(0.45)
                searchStart = range.upperBound
            }
        }
        return out
    }

    private func color(for speaker: String?) -> Color {
        guard let speaker else { return .secondary }
        let palette: [Color] = [.blue, .orange, .purple, .green, .pink, .teal, .brown, .indigo]
        let hash = speaker.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[hash % palette.count]
    }
}

/// Headings, bullets and paragraphs with inline Markdown (bold, italics, links).
struct MarkdownBlock: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(text.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func line(_ raw: String) -> some View {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let indent = CGFloat(raw.prefix { $0 == " " }.count / 2) * 16
        if trimmed.isEmpty {
            Spacer().frame(height: 2)
        } else if trimmed.hasPrefix("### ") {
            Text(inline(String(trimmed.dropFirst(4)))).font(.subheadline.bold())
        } else if trimmed.hasPrefix("## ") {
            Text(inline(String(trimmed.dropFirst(3)))).font(.headline).padding(.top, 6)
        } else if trimmed.hasPrefix("# ") {
            Text(inline(String(trimmed.dropFirst(2)))).font(.title3.bold()).padding(.top, 6)
        } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                Text(inline(String(trimmed.dropFirst(2)))).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, indent)
        } else {
            Text(inline(trimmed)).fixedSize(horizontal: false, vertical: true).padding(.leading, indent)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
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
