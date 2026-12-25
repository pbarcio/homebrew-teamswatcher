// Quick search (⌃⇧Space): a search box over whatever app you're in.
//
// Searches every meeting's title, transcript lines and summary at once and opens the exact
// passage in the TeamsWatcher window, at its time in the transcript. It also runs app commands
// ("record", "today") and passes anything else to Ask My Meetings. All plain text matching on
// this Mac: the index is built from the recording folders the first time and kept up to date.

import AppKit
import SwiftUI

struct QuickCommand: Identifiable {
    let id = UUID()
    let title: String
    let symbol: String
    /// Words that find it besides its title.
    let keywords: String
    let run: () -> Void
}

/// One searchable line: something said in a meeting, or a line of its summary.
struct SearchLine {
    let meetingID: String
    let title: String
    let started: Date
    let start: Double?  // nil: the summary
    let speaker: String?
    let text: String
    let lower: String
}

struct SearchMeeting {
    let id: String
    let title: String
    let started: Date
    let lowerTitle: String
    /// Everyone who spoke, lowercased.
    let speakers: Set<String>
}

/// What the query narrows to besides its words: `person:ana` (or `@ana`), `project:tela`,
/// and dates like "today", "yesterday", "last week", "this month".
struct SearchFilters {
    var person: String?
    var project: String?
    var dates: (String, DateInterval)?
    var words: [String] = []

    var isEmpty: Bool { person == nil && project == nil && dates == nil }

    /// The chips shown under the search field.
    var labels: [String] {
        [person.map { "Person: \($0)" }, project.map { "Project: \($0)" }, dates?.0].compactMap { $0 }
    }

    static func parse(_ query: String, now: Date = Date()) -> SearchFilters {
        var f = SearchFilters()
        var rest = " " + query.lowercased() + " "
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        func interval(_ start: Date, _ days: Int) -> DateInterval {
            DateInterval(start: start, end: cal.date(byAdding: .day, value: days, to: start) ?? start)
        }
        let week = cal.dateInterval(of: .weekOfYear, for: now)
        let month = cal.dateInterval(of: .month, for: now)
        var phrases: [(String, String, DateInterval?)] = [
            ("last week", "Last week", week.map { DateInterval(start: cal.date(byAdding: .day, value: -7, to: $0.start)!,
                                                               end: $0.start) }),
            ("this week", "This week", week),
            ("last month", "Last month", month.flatMap { cal.dateInterval(of: .month,
                                                                         for: cal.date(byAdding: .day, value: -1, to: $0.start)!) }),
            ("this month", "This month", month),
            ("yesterday", "Yesterday", interval(cal.date(byAdding: .day, value: -1, to: today)!, 1)),
            ("today", "Today", interval(today, 1)),
        ]
        for (i, name) in cal.weekdaySymbols.enumerated() {
            // "monday": the most recent one (today counts).
            let back = (cal.component(.weekday, from: today) - (i + 1) + 7) % 7
            phrases.append((name.lowercased(), name, interval(cal.date(byAdding: .day, value: -back, to: today)!, 1)))
        }
        for (phrase, label, range) in phrases {
            guard f.dates == nil, let range, let r = rest.range(of: " \(phrase) ") else { continue }
            f.dates = (label, range)
            rest.replaceSubrange(r, with: " ")
        }
        for token in rest.split(separator: " ").map(String.init) {
            if token.hasPrefix("person:") || token.hasPrefix("who:") {
                let v = token.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
                if !v.isEmpty, !token.hasSuffix(":") { f.person = v }
            } else if token.hasPrefix("@"), token.count > 1 {
                f.person = String(token.dropFirst())
            } else if token.hasPrefix("project:") {
                let v = String(token.dropFirst("project:".count))
                if !v.isEmpty { f.project = v }
            } else {
                f.words.append(token)
            }
        }
        return f
    }
}

enum QuickResult: Identifiable {
    case command(QuickCommand)
    case meeting(SearchMeeting)
    case line(SearchLine, Int)  // index, for a stable id
    case ask(String)

    var id: String {
        switch self {
        case .command(let c): return "c" + c.id.uuidString
        case .meeting(let m): return "m" + m.id
        case .line(let l, let i): return "l\(i)" + l.meetingID
        case .ask: return "ask"
        }
    }
}

final class QuickSearchModel: ObservableObject {
    @Published var query = "" { didSet { search() } }
    @Published private(set) var results: [QuickResult] = []
    @Published var selected = 0
    @Published private(set) var indexing = false
    var commands: () -> [QuickCommand] = { [] }
    /// Each meeting's project, by meeting ID.
    var projects: () -> [String: String] = { [:] }
    @Published private(set) var filters = SearchFilters()

    private var lines: [SearchLine] = []
    private var meetings: [SearchMeeting] = []
    private var builtAt = Date.distantPast
    private var builtRoot = ""

    /// Rebuilds the index in the background when it's older than a minute (new meetings, renames).
    func refreshIndex(root: String) {
        guard !indexing, root != builtRoot || Date().timeIntervalSince(builtAt) > 60 else { return }
        indexing = meetings.isEmpty
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (meetings, lines) = Self.build(URL(fileURLWithPath: root))
            DispatchQueue.main.async {
                guard let self else { return }
                self.meetings = meetings
                self.lines = lines
                self.builtAt = Date()
                self.builtRoot = root
                self.indexing = false
                self.search()
            }
        }
    }

    static func build(_ root: URL) -> ([SearchMeeting], [SearchLine]) {
        var meetings: [SearchMeeting] = []
        var lines: [SearchLine] = []
        for item in LibraryModel.scan(root) {
            let first = lines.count
            func add(_ start: Double?, _ speaker: String?, _ text: String) {
                let t = text.trimmingCharacters(in: .whitespaces)
                guard t.count > 2 else { return }
                lines.append(SearchLine(meetingID: item.id, title: item.title, started: item.started, start: start,
                                        speaker: speaker, text: t, lower: t.lowercased()))
            }
            if let url = MeetingFiles.transcript(item.folder),
               let markdown = try? String(contentsOf: url, encoding: .utf8) {
                for turn in TranscriptParser.parse(markdown).turns {
                    if turn.isBookmark {
                        if let note = turn.note { add(turn.start, "★ Note", note) }
                        continue
                    }
                    for line in turn.lines { add(line.start, turn.speaker, line.text) }
                }
            }
            if let url = MeetingFiles.summary(item.folder),
               let markdown = try? String(contentsOf: url, encoding: .utf8) {
                for raw in markdown.components(separatedBy: .newlines) {
                    let line = raw.trimmingCharacters(in: .whitespaces)
                    guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                    let plain = line.replacingOccurrences(of: #"^[*\-•]\s+"#, with: "", options: .regularExpression)
                        .replacingOccurrences(of: "**", with: "")
                    add(nil, nil, plain)
                }
            }
            let speakers = Set(lines[first...].compactMap { $0.speaker?.lowercased() }.filter { $0 != "★ note" })
            meetings.append(SearchMeeting(id: item.id, title: item.title, started: item.started,
                                          lowerTitle: item.title.lowercased(), speakers: speakers))
        }
        return (meetings, lines)
    }

    func search() {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        selected = 0
        guard !q.isEmpty else {
            filters = SearchFilters()
            results = commands().prefix(6).map { .command($0) }
            return
        }
        let filters = SearchFilters.parse(q)
        self.filters = filters
        let words = filters.words
        var found: [QuickResult] = []

        if filters.isEmpty {
            let commandHits = commands().filter { command in
                let hay = (command.title + " " + command.keywords).lowercased().split(separator: " ")
                return words.allSatisfy { w in hay.contains { $0.hasPrefix(w) } }
            }
            found += commandHits.prefix(3).map { .command($0) }
        }

        // Meetings the filters allow (all of them when there are none).
        let projectOf = filters.project == nil ? [:] : projects()
        let allowed: Set<String>? = filters.isEmpty ? nil : Set(meetings.filter { m in
            if let range = filters.dates?.1, !range.contains(m.started) { return false }
            // Without the meetings window's index, a project is found by name in the title.
            if let p = filters.project, !(projectOf[m.id] ?? m.lowerTitle).lowercased().contains(p) { return false }
            if let person = filters.person, !m.speakers.contains(where: { $0.contains(person) }) { return false }
            return true
        }.map(\.id))
        func ok(_ id: String) -> Bool { allowed?.contains(id) ?? true }

        if words.isEmpty {
            // Only filters: the meetings they match, newest first.
            let hits = meetings.filter { ok($0.id) }.sorted { $0.started > $1.started }
            results = hits.prefix(30).map { .meeting($0) }
            return
        }
        let titleHits = meetings.filter { m in ok(m.id) && words.allSatisfy { m.lowerTitle.contains($0) } }
        found += titleHits.prefix(5).map { .meeting($0) }

        // Lines with every word; at most 3 per meeting so one long call doesn't fill the list.
        var perMeeting: [String: Int] = [:]
        var lineHits = 0
        for (i, line) in lines.enumerated() where ok(line.meetingID) && words.allSatisfy({ line.lower.contains($0) })
            && spokenBy(line, filters.person) {
            let n = perMeeting[line.meetingID, default: 0]
            guard n < 3 else { continue }
            perMeeting[line.meetingID] = n + 1
            found.append(.line(line, i))
            lineHits += 1
            if lineHits >= 40 { break }
        }
        found.append(.ask(query.trimmingCharacters(in: .whitespaces)))
        results = found
    }

    /// With a person filter, only what they said (and summary lines) count.
    private func spokenBy(_ line: SearchLine, _ person: String?) -> Bool {
        guard let person else { return true }
        guard let speaker = line.speaker else { return line.start == nil }
        return speaker.lowercased().contains(person)
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selected = max(0, min(results.count - 1, selected + delta))
    }
}

/// A panel that can take typing without making TeamsWatcher the active app.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class QuickSearchController: NSObject, NSWindowDelegate {
    let model = QuickSearchModel()
    var rootPath = ""
    var commands: () -> [QuickCommand] = { [] } { didSet { model.commands = commands } }
    /// Opens a meeting: its ID, the time in the transcript, and whether it's a summary line.
    var openMeeting: ((String, Double?, Bool) -> Void)?
    var ask: ((String) -> Void)?
    private var panel: KeyPanel?

    func toggle() {
        if let panel, panel.isVisible { close() } else { show() }
    }

    private var keyMonitor: Any?

    func show() {
        model.refreshIndex(root: rootPath)
        if keyMonitor == nil {
            // ↑ ↓ and esc, before the text field gets them (it would move the cursor instead).
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let panel = self.panel, event.window === panel else { return event }
                switch Int(event.keyCode) {
                case 125: self.model.move(1); return nil
                case 126: self.model.move(-1); return nil
                case 53: self.close(); return nil
                default: return event
                }
            }
        }
        model.query = ""
        model.search()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - frame.height * 0.18))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 660, height: 460),
                             styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                             backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.sharingType = Privacy.sharing  // never shows up in screen sharing
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: QuickSearchView(model: model, choose: { [weak self] in
            self?.choose($0)
        }, cancel: { [weak self] in self?.close() }).themed())
        return panel
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func choose(_ result: QuickResult) {
        close()
        switch result {
        case .command(let c): c.run()
        case .meeting(let m): openMeeting?(m.id, nil, true)
        case .line(let l, _): openMeeting?(l.meetingID, l.start, l.start == nil)
        case .ask(let q): ask?(q)
        }
    }
}

struct QuickSearchView: View {
    @ObservedObject var model: QuickSearchModel
    let choose: (QuickResult) -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return f
    }()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.ui(.title2)).foregroundColor(.secondary)
                TextField("Search meetings, or type a command", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22))
                    .focused($focused)
                    .onSubmit { pick() }
                if model.indexing { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            if !model.filters.labels.isEmpty {
                HStack(spacing: 6) {
                    ForEach(model.filters.labels, id: \.self) { label in
                        Text(label)
                            .font(.ui(.caption).weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Theme.accent.opacity(0.15)))
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.results.enumerated()), id: \.element.id) { index, result in
                            row(result, selected: index == model.selected)
                                .contentShape(Rectangle())
                                .onTapGesture { choose(result) }
                        }
                    }
                    .padding(6)
                }
                .onChange(of: model.selected) { _, value in
                    if model.results.indices.contains(value) { proxy.scrollTo(model.results[value].id) }
                }
            }
            Divider()
            HStack(spacing: 14) {
                hint("↩", "open")
                hint("↑↓", "move")
                hint("esc", "close")
                Spacer()
                Text(model.query.isEmpty ? "Type to search every meeting" : "\(lineCount) passages")
            }
            .font(.ui(.caption))
            .foregroundColor(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .frame(width: 660, height: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.1)))
        .onAppear { focused = true }
    }

    private var lineCount: Int {
        model.results.filter { if case .line = $0 { return true } else { return false } }.count
    }

    private func pick() {
        guard model.results.indices.contains(model.selected) else { return }
        choose(model.results[model.selected])
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.caption.monospaced()).padding(.horizontal, 4)
                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
            Text(label)
        }
    }

    @ViewBuilder
    private func row(_ result: QuickResult, selected: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            switch result {
            case .command(let c):
                icon(c.symbol, selected)
                Text(c.title).font(.ui(.body).weight(.medium))
                Spacer()
                Text("Command").font(.ui(.caption)).foregroundColor(selected ? .white.opacity(0.8) : .secondary)
            case .meeting(let m):
                icon("waveform", selected)
                Text(highlight(m.title)).font(.ui(.body).weight(.medium))
                Spacer()
                Text(Self.day.string(from: m.started)).font(.ui(.caption))
                    .foregroundColor(selected ? .white.opacity(0.8) : .secondary)
            case .line(let l, _):
                icon(l.start == nil ? "doc.text" : "text.quote", selected)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(l.title).font(.ui(.callout).weight(.medium)).lineLimit(1)
                        Text("· " + Self.day.string(from: l.started)
                             + (l.start.map { " · " + clockString($0) } ?? " · summary"))
                            .font(.ui(.caption)).monospacedDigit()
                            .foregroundColor(selected ? .white.opacity(0.8) : .secondary)
                    }
                    Text(highlight(snippet(l)))
                        .font(.ui(.callout))
                        .lineLimit(2)
                        .foregroundColor(selected ? .white : .primary.opacity(0.85))
                }
            case .ask(let q):
                icon("sparkle.magnifyingglass", selected)
                Text("Ask my meetings: “\(q)”").font(.ui(.body))
                Spacer()
                Text("Local model").font(.ui(.caption)).foregroundColor(selected ? .white.opacity(0.8) : .secondary)
            }
        }
        .foregroundColor(selected ? .white : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Theme.accent : .clear))
    }

    private func icon(_ name: String, _ selected: Bool) -> some View {
        Image(systemName: name)
            .frame(width: 20)
            .foregroundColor(selected ? .white : Theme.accent)
    }

    /// The line, cut around the first match when it's long, with the speaker in front.
    private func snippet(_ l: SearchLine) -> String {
        var text = l.text
        let first = model.query.lowercased().split(separator: " ").first.map(String.init) ?? ""
        if text.count > 160, !first.isEmpty, let r = text.lowercased().range(of: first) {
            let offset = text.distance(from: text.startIndex, to: r.lowerBound)
            if offset > 60 {
                text = "…" + String(text.dropFirst(offset - 50))
            }
        }
        if let speaker = l.speaker { text = speaker + ": " + text }
        return text
    }

    private func highlight(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        for word in model.query.split(separator: " ") where !word.isEmpty {
            var from = text.startIndex
            while let r = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive],
                                     range: from..<text.endIndex) {
                if let a = AttributedString.Index(r.lowerBound, within: out),
                   let b = AttributedString.Index(r.upperBound, within: out) {
                    out[a..<b].inlinePresentationIntent = .stronglyEmphasized
                }
                from = r.upperBound
            }
        }
        return out
    }
}
