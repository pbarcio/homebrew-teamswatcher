import AppKit
import SwiftUI

// Across meetings: the decision log, people, topics, the weekly digest and the
// "last time" brief. All of it comes from `ownscribe index / brief / digest --json`,
// which read what's already in the recording folders (no model, cached), so the pages
// open quickly. Only "Write Highlights" on the digest uses the local model.

// MARK: - Running ownscribe for JSON

enum OwnscribeJSON {
    /// Runs ownscribe with *args* in the background; *done* gets its output on the main
    /// queue, or nil when it failed.
    static func run(_ path: String, _ args: [String], done: @escaping (Data?) -> Void) {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            done(nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = shellPath
            process.environment = env
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            var data: Data?
            do {
                try process.run()
                let read = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 { data = read }
            } catch {
                data = nil
            }
            DispatchQueue.main.async { done(data) }
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

private let isoMinutes: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm"
    return f
}()

let shortDay: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "EEE d MMM"
    return f
}()

func parseIndexDate(_ value: String) -> Date {
    isoMinutes.date(from: String(value.prefix(16))) ?? .distantPast
}

func indexDateString(_ date: Date) -> String { isoMinutes.string(from: date) }

// MARK: - The index

struct IndexItem: Codable, Hashable {
    let text: String
    let at: Double?
}

struct IndexChapter: Codable, Hashable {
    let start: Double
    let title: String
    let gist: String?
}

struct IndexAction: Codable, Hashable {
    let id: String
    let text: String
    let owner: String?
    let due: String?
    let due_date: String?
    let at: Double?
    let done: Bool
}

struct IndexEntry: Codable, Identifiable {
    let folder: String
    let title: String
    let started: String
    let kind: String
    let template: String
    let decisions: [IndexItem]
    let questions: [IndexItem]
    let chapters: [IndexChapter]
    let actions: [IndexAction]
    let people: [String]
    let duration: Double
    let attendees: [String]?
    /// Set by hand ("" = no project), or nil when worked out from the name.
    let manual_project: String?
    let project: String?

    var id: String { folder }
    var date: Date { parseIndexDate(started) }
    var dayTitle: String { "\(shortDay.string(from: date)) · \(title)" }
}

final class InsightsModel: ObservableObject {
    @Published var entries: [IndexEntry] = [] { didSet { generation += 1 } }
    /// Goes up each time the entries change (for caches built from them).
    private(set) var generation = 0
    @Published var loading = false
    @Published var loaded = false
    @Published var failed = false
    private var again = false

    /// Reads the index again (only meetings that changed are read; the rest is cached).
    func refresh(_ ownscribePath: String) {
        if loading {
            again = true
            return
        }
        loading = true
        OwnscribeJSON.run(ownscribePath, ["index", "--json"]) { [weak self] data in
            guard let self else { return }
            self.loading = false
            if let entries = OwnscribeJSON.decode([IndexEntry].self, data) {
                self.entries = entries
                self.failed = false
            } else {
                self.failed = !self.loaded
            }
            self.loaded = true
            if self.again {
                self.again = false
                self.refresh(ownscribePath)
            }
        }
    }

    struct Person: Identifiable {
        let name: String
        let meetings: [IndexEntry]
        var id: String { name }
        var last: Date { meetings.first?.date ?? .distantPast }
    }

    /// Everyone named in a meeting, most met first.
    var people: [Person] { peopleOf(entries) }

    func peopleOf(_ entries: [IndexEntry]) -> [Person] {
        var order: [String] = []
        var byKey: [String: (String, [IndexEntry])] = [:]
        for entry in entries {
            for name in entry.people {
                let key = name.lowercased()
                if byKey[key] == nil {
                    order.append(key)
                    byKey[key] = (name, [])
                }
                byKey[key]?.1.append(entry)
            }
        }
        return order.compactMap { byKey[$0] }.map { Person(name: $0.0, meetings: $0.1) }
            .sorted { $0.meetings.count != $1.meetings.count ? $0.meetings.count > $1.meetings.count : $0.last > $1.last }
    }
}

/// A heading that opens a meeting: "Thu 3 Dec · Cutover sync".
struct MeetingLink: View {
    let model: LibraryModel
    let folder: String
    let label: String
    var at: Double? = nil

    var body: some View {
        Button(label) { open() }
            .buttonStyle(.link)
            .help("Open this meeting")
    }

    func open() {
        if let at {
            model.show(meetingID: folder, at: at)
        } else {
            model.selection = folder
            model.tab = .summary
        }
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.bold())
                Text(subtitle).font(.callout).foregroundColor(.secondary)
            }
            Spacer()
            trailing
        }
        .padding(16)
    }
}

struct EmptyNote: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(detail).foregroundColor(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Loads the index when a page opens and when recordings change.
private struct RefreshesIndex: ViewModifier {
    @ObservedObject var model: LibraryModel

    func body(content: Content) -> some View {
        content
            .onAppear { model.insights.refresh(model.ownscribePath) }
            .onChange(of: model.revision) { _, _ in model.insights.refresh(model.ownscribePath) }
            .onChange(of: model.meetings.count) { _, _ in model.insights.refresh(model.ownscribePath) }
    }
}

private func matches(_ query: String, _ texts: String...) -> Bool {
    let words = query.lowercased().split(separator: " ")
    guard !words.isEmpty else { return true }
    let haystack = texts.joined(separator: "\n").lowercased()
    return words.allSatisfy { haystack.contains($0) }
}

// MARK: - Decisions

struct DecisionsView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    @State private var showQuestions = false
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: showQuestions ? "Open Questions" : "Decisions",
                       subtitle: showQuestions ? "Questions meetings left unanswered, newest first."
                                               : "What was decided in each meeting, newest first.") {
                Picker("", selection: $showQuestions) {
                    Text("Decisions").tag(false)
                    Text("Open Questions").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            TextField(showQuestions ? "Filter questions" : "Filter decisions", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            Divider()
            if groups.isEmpty {
                EmptyNote(title: insights.loading && !insights.loaded ? "Reading your meetings…" : "Nothing here yet.",
                          detail: query.isEmpty
                              ? "Decisions and open questions come from each meeting's summary. Meetings with a "
                                + "summary appear here."
                              : "Nothing matches “\(query)”.")
            } else {
                List {
                    ForEach(groups, id: \.0.id) { entry, items in
                        Section {
                            ForEach(items, id: \.self) { item in row(entry, item) }
                        } header: {
                            MeetingLink(model: model, folder: entry.folder, label: entry.dayTitle)
                        }
                    }
                }
            }
        }
        .modifier(RefreshesIndex(model: model))
    }

    private var groups: [(IndexEntry, [IndexItem])] {
        model.visibleEntries.compactMap { entry in
            let items = (showQuestions ? entry.questions : entry.decisions)
                .filter { matches(query, $0.text, entry.title) }
            return items.isEmpty ? nil : (entry, items)
        }
    }

    private func row(_ entry: IndexEntry, _ item: IndexItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: showQuestions ? "questionmark.circle" : "checkmark.seal")
                .foregroundColor(showQuestions ? .orange : .accentColor)
            Text(item.text).textSelection(.enabled)
            Spacer()
            if let at = item.at {
                Button("at \(clockString(at))") { model.show(meetingID: entry.folder, at: at) }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Show where it was said")
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - People

struct PeopleView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    @State private var selected: String?
    @State private var query = ""
    @State private var merging: (String, String)?
    @State private var renaming = false
    @ObservedObject private var details = PeopleStore.shared

    var body: some View {
        let everyone = insights.peopleOf(model.visibleEntries)
        let people = everyone.filter { person in
            let info = details.info(person.name)
            return matches(query, person.name, info.company, info.project)
        }
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "People", subtitle: "Who you meet, and what's open with them.") { EmptyView() }
            Divider()
            if everyone.isEmpty {
                EmptyNote(title: insights.loading && !insights.loaded ? "Reading your meetings…" : "No names yet.",
                          detail: "People appear once their voices are named in a meeting (Speakers tab), or when "
                            + "an action item is given to them.")
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        TextField("Filter by name, company or project", text: $query)
                            .textFieldStyle(.roundedBorder)
                            .padding(8)
                        List(people, selection: $selected) { person in
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(person.name).lineLimit(1)
                                    let line = details.info(person.name).line
                                    if !line.isEmpty {
                                        Text(line).font(.caption).foregroundColor(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text("\(person.meetings.count)").foregroundColor(.secondary).monospacedDigit()
                            }
                            .tag(person.name)
                            .contextMenu {
                                Button("Rename…") {
                                    renaming = true
                                    merging = (person.name, "")
                                }
                                Button("Merge Into…") {
                                    renaming = false
                                    merging = (person.name, "")
                                }
                            }
                        }
                    }
                    .frame(width: 230)
                    Divider()
                    if let person = everyone.first(where: { $0.name == selected }) ?? people.first {
                        PersonDetail(model: model, person: person,
                                     sameAs: Self.lookAlikes(person.name, in: everyone.map(\.name)),
                                     merge: { other in
                                         renaming = false
                                         merging = Self.direction(person.name, other)
                                     },
                                     rename: {
                                         renaming = true
                                         merging = (person.name, "")
                                     })
                            .id(person.name)
                    } else {
                        Spacer()
                    }
                }
            }
        }
        .modifier(RefreshesIndex(model: model))
        .onAppear { details.root = model.rootPath }
        .sheet(isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } })) {
            let counts = Dictionary(everyone.map { ($0.name, $0.meetings.count) }, uniquingKeysWith: +)
            MergePeopleSheet(source: merging?.0 ?? "", target: merging?.1 ?? "", people: counts, renaming: renaming,
                             merge: { old, new in
                                 merging = nil
                                 selected = new
                                 model.mergePeople(old, into: new)
                             },
                             cancel: { merging = nil })
        }
    }

    /// Other names that look like the same person: "Arthur" and "Arthur Nettleton".
    static func lookAlikes(_ name: String, in names: [String]) -> [String] {
        let key = name.lowercased()
        return names.filter { other in
            let o = other.lowercased()
            return o != key && (o.hasPrefix(key + " ") || key.hasPrefix(o + " "))
        }
    }

    /// Merge the shorter name into the longer one, so the full name is kept.
    static func direction(_ a: String, _ b: String) -> (String, String) {
        a.count <= b.count ? (a, b) : (b, a)
    }
}

/// Merges two names for one person: "Arthur" becomes "Arthur Nettleton" everywhere.
struct MergePeopleSheet: View {
    @State var source: String
    @State var target: String
    let people: [String: Int]
    /// Rename: a new name for this person. It's still a merge underneath, so typing someone
    /// who's already in the list makes them one person.
    var renaming = false
    let merge: (String, String) -> Void
    let cancel: () -> Void

    var body: some View {
        let ready = !target.trimmingCharacters(in: .whitespaces).isEmpty
            && target.trimmingCharacters(in: .whitespaces).lowercased() != source.lowercased()
        VStack(alignment: .leading, spacing: 14) {
            Text(renaming ? "Rename \(source)" : "Merge two people").font(.headline)
            Text(renaming
                 ? "The new name is used in every transcript, the action items they own and their remembered "
                   + "voice. If you pick someone already in your list, the two become one person."
                 : "Use this when one person shows up under two names. Their lines in every transcript, "
                   + "the action items they own and their remembered voice all move to the name you keep.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(source).fontWeight(.semibold)
                    Text(meetings(source)).font(.caption).foregroundColor(.secondary)
                }
                .frame(width: 150, alignment: .leading)
                Image(systemName: "arrow.right").foregroundColor(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    NameField(text: $target, prompt: renaming ? "New name" : "Name to keep", names: people,
                              excluding: [source])
                    if ready, people[target] != nil {
                        Text(meetings(target)).font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            HStack {
                if !renaming {
                    Button {
                        let old = source
                        source = target
                        target = old
                    } label: {
                        Label("Swap", systemImage: "arrow.left.arrow.right")
                    }
                    .disabled(!ready)
                }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(renaming && people[target.trimmingCharacters(in: .whitespaces)] == nil ? "Rename" : "Merge") { merge(source, target.trimmingCharacters(in: .whitespaces)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
            }
        }
        .padding(18)
        .frame(width: 520)
    }

    private func meetings(_ name: String) -> String {
        let n = people[name] ?? 0
        return n == 0 ? "a new name" : "\(n) meeting\(n == 1 ? "" : "s")"
    }
}

/// Company and project for each person, set by you: `<notes folder>/.people/people.json`.
struct PersonInfo: Equatable {
    var company = ""
    var project = ""
    /// "Northwind · Cutover" for the People list.
    var line: String { [company, project].filter { !$0.isEmpty }.joined(separator: " · ") }
}

final class PeopleStore: ObservableObject {
    static let shared = PeopleStore()
    @Published private(set) var people: [String: PersonInfo] = [:]
    private var raw: [String: Any] = [:]
    var root = "" {
        didSet { if root != oldValue { reload() } }
    }

    private var url: URL { URL(fileURLWithPath: root).appendingPathComponent(".people/people.json") }

    func reload() {
        guard !root.isEmpty else { return }
        let object = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        raw = object?["people"] as? [String: Any] ?? [:]
        var found: [String: PersonInfo] = [:]
        for (name, value) in raw {
            let d = value as? [String: Any] ?? [:]
            found[name.lowercased()] = PersonInfo(company: d["company"] as? String ?? "", project: d["project"] as? String ?? "")
        }
        people = found
    }

    func info(_ name: String) -> PersonInfo { people[name.lowercased()] ?? PersonInfo() }

    /// Companies already used, with how many people are at each, for suggestions.
    var companies: [String: Int] {
        Dictionary(people.values.map(\.company).filter { !$0.isEmpty }.map { ($0, 1) }, uniquingKeysWith: +)
    }

    func set(_ name: String, _ info: PersonInfo) {
        guard !root.isEmpty else { return }
        reload()
        let key = raw.keys.first { $0.lowercased() == name.lowercased() } ?? name
        var entry = raw[key] as? [String: Any] ?? [:]  // keeps keys this version doesn't know
        entry["company"] = info.company.trimmingCharacters(in: .whitespaces)
        entry["project"] = info.project
        raw[key] = entry
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["people": raw], options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
        reload()
    }
}

/// "Company" and "Project" on a person's page: set by you, saved as you go.
struct PersonInfoEditor: View {
    let name: String
    let projects: [String]
    /// The project most of their meetings are in, offered when none is set.
    let suggestedProject: String?
    @ObservedObject private var store = PeopleStore.shared
    @State private var company = ""
    @State private var loaded = false

    var body: some View {
        let info = store.info(name)
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Company").foregroundColor(.secondary)
                NameField(text: $company, prompt: "Add a company", names: store.companies)
                    .frame(maxWidth: 280)
                    .onSubmit(saveCompany)
            }
            GridRow {
                Text("Project").foregroundColor(.secondary)
                HStack(spacing: 8) {
                    Picker("Project", selection: Binding(get: { info.project }, set: { value in
                        var changed = store.info(name)
                        changed.project = value
                        store.set(name, changed)
                    })) {
                        Text("None").tag("")
                        ForEach(projects + (projects.contains(info.project) || info.project.isEmpty ? [] : [info.project]),
                                id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280)
                    if info.project.isEmpty, let suggestedProject, !suggestedProject.isEmpty {
                        Button("Use \(suggestedProject)") {
                            var changed = store.info(name)
                            changed.project = suggestedProject
                            store.set(name, changed)
                        }
                        .buttonStyle(.link)
                        .help("Most of their meetings are in this project")
                    }
                }
            }
        }
        .font(.callout)
        .onAppear {
            if !loaded {
                company = info.company
                loaded = true
            }
        }
        .onChange(of: company) { _, value in
            // Saved when they pick a suggestion or stop typing; Return saves at once.
            if store.companies[value] != nil || value.isEmpty { saveCompany() }
        }
        .onDisappear(perform: saveCompany)
    }

    private func saveCompany() {
        var changed = store.info(name)
        let value = company.trimmingCharacters(in: .whitespaces)
        guard changed.company != value else { return }
        changed.company = value
        store.set(name, changed)
    }
}

private struct PersonDetail: View {
    let model: LibraryModel
    let person: InsightsModel.Person
    var sameAs: [String] = []
    var merge: (String) -> Void = { _ in }
    var rename: () -> Void = {}
    @ObservedObject private var details = PeopleStore.shared

    /// The project most of their meetings are in.
    private var mostCommonProject: String? {
        let counts = Dictionary(person.meetings.compactMap { $0.project }.filter { !$0.isEmpty }.map { ($0, 1) },
                                uniquingKeysWith: +)
        return counts.max { $0.value < $1.value }?.key
    }

    var body: some View {
        let key = person.name.lowercased()
        let open = person.meetings.flatMap { entry in
            entry.actions.filter { !$0.done && ($0.owner ?? "").lowercased() == key }.map { (entry, $0) }
        }
        let decisions = person.meetings.prefix(6).flatMap { entry in entry.decisions.map { (entry, $0) } }
        let topics = Array(person.meetings.prefix(6).flatMap { $0.chapters.map(\.title) }.prefix(12))
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(person.name).font(.title3.bold())
                        Button("Rename…", action: rename).buttonStyle(.link).font(.callout)
                    }
                    let count = person.meetings.count
                    Text("\(count) meeting\(count == 1 ? "" : "s") · last on \(shortDay.string(from: person.last))")
                        .foregroundColor(.secondary)
                    PersonInfoEditor(name: person.name, projects: model.knownProjects,
                                     suggestedProject: mostCommonProject)
                        .id(person.name)
                        .padding(.top, 4)
                    ForEach(sameAs, id: \.self) { other in
                        HStack(spacing: 6) {
                            Image(systemName: "person.2").foregroundColor(.secondary)
                            Text("Same person as \(other)?").foregroundColor(.secondary)
                            Button("Merge…") { merge(other) }.buttonStyle(.link)
                        }
                        .font(.callout)
                        .padding(.top, 2)
                    }
                }
                if !open.isEmpty {
                    section("Open with \(person.name)") {
                        ForEach(open, id: \.1.id) { entry, action in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.text).textSelection(.enabled)
                                HStack(spacing: 6) {
                                    if let due = action.due_date ?? action.due { Text(due) }
                                    MeetingLink(model: model, folder: entry.folder, label: entry.dayTitle, at: action.at)
                                }
                                .font(.caption)
                                .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                if !topics.isEmpty {
                    section("Talked about lately") {
                        Text(topics.joined(separator: " · ")).foregroundColor(.secondary)
                    }
                }
                if !decisions.isEmpty {
                    section("Decided together") {
                        ForEach(Array(decisions.enumerated()), id: \.offset) { _, pair in
                            HStack(alignment: .firstTextBaseline) {
                                Text("• \(pair.1.text)").textSelection(.enabled)
                                Spacer()
                                MeetingLink(model: model, folder: pair.0.folder, label: shortDay.string(from: pair.0.date),
                                            at: pair.1.at)
                                    .font(.caption)
                            }
                        }
                    }
                }
                let mail = emails(with: person.name)
                if !mail.isEmpty {
                    section("Emails (\(mail.count)) · last \(shortDay.string(from: mail.first?.sent ?? Date()))") {
                        ForEach(mail.prefix(12)) { email in
                            Button("\(shortDay.string(from: email.sent ?? Date())) · \(email.subject) · from \(email.from)") {
                                NSWorkspace.shared.open(email.message)
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
                section("Meetings") {
                    ForEach(person.meetings) { entry in
                        MeetingLink(model: model, folder: entry.folder, label: entry.dayTitle)
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }

    /// Emails from or to this person (by name), newest first.
    private func emails(with name: String) -> [EmailItem] {
        let key = name.lowercased()
        guard !key.isEmpty else { return [] }
        return model.emails.filter { email in
            ([email.from] + email.to).contains { $0.lowercased() == key || $0.lowercased().hasPrefix(key + " ") }
        }
    }
}

// MARK: - Topics

struct TopicsView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    @State private var query = ""

    struct Topic: Identifiable {
        let title: String
        var mentions: [(IndexEntry, IndexChapter)]
        var id: String { title.lowercased() }
    }

    var body: some View {
        let topics = self.topics
        let recurring = topics.filter { Set($0.mentions.map(\.0.folder)).count > 1 }
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Topics", subtitle: "What your meetings talked about: their chapters, newest first.") {
                EmptyView()
            }
            TextField("Filter topics", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            Divider()
            if topics.isEmpty {
                EmptyNote(title: insights.loading && !insights.loaded ? "Reading your meetings…" : "No topics yet.",
                          detail: query.isEmpty
                              ? "Topics are the chapters found in each meeting. Open a meeting's transcript and "
                                + "click Find Chapters for older ones."
                              : "Nothing matches “\(query)”.")
            } else {
                List {
                    if !recurring.isEmpty {
                        Section("Comes up again and again") {
                            ForEach(recurring) { topic in topicRow(topic) }
                        }
                    }
                    Section(recurring.isEmpty ? "Recent" : "Everything") {
                        ForEach(topics) { topic in topicRow(topic) }
                    }
                }
            }
        }
        .modifier(RefreshesIndex(model: model))
    }

    /// Chapters grouped by title (same words, any case or punctuation), newest first.
    private var topics: [Topic] {
        var order: [String] = []
        var map: [String: Topic] = [:]
        for entry in model.visibleEntries {
            for chapter in entry.chapters where matches(query, chapter.title, chapter.gist ?? "", entry.title) {
                let key = chapter.title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }.joined(separator: " ")
                guard !key.isEmpty else { continue }
                if map[key] == nil {
                    order.append(key)
                    map[key] = Topic(title: chapter.title, mentions: [])
                }
                map[key]?.mentions.append((entry, chapter))
            }
        }
        return order.compactMap { map[$0] }
    }

    private func topicRow(_ topic: Topic) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(topic.title).font(.body.weight(.medium))
            if let gist = topic.mentions.first?.1.gist, !gist.isEmpty {
                Text(gist).font(.callout).foregroundColor(.secondary).lineLimit(2)
            }
            HStack(spacing: 10) {
                ForEach(Array(topic.mentions.prefix(4).enumerated()), id: \.offset) { _, mention in
                    MeetingLink(model: model, folder: mention.0.folder, label: mention.0.dayTitle, at: mention.1.start)
                }
                if topic.mentions.count > 4 {
                    Text("+\(topic.mentions.count - 4) more").foregroundColor(.secondary)
                }
            }
            .font(.caption)
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Weekly digest

struct DigestMeetingRef: Codable, Hashable {
    let folder: String
    let title: String
    let started: String
}

struct DigestMeeting: Codable, Hashable {
    let folder: String
    let title: String
    let started: String
    let duration: Double
    let kind: String
    let topics: [String]
}

struct DigestRow: Codable, Hashable {
    let text: String
    let at: Double?
    let owner: String?
    let due: String?
    let due_date: String?
    let meeting: DigestMeetingRef
}

struct DigestPerson: Codable, Hashable {
    let name: String
    let meetings: Int
}

struct Digest: Codable {
    let week: String
    let from: String
    let to: String
    let meetings: [DigestMeeting]
    let hours: Double
    let people: [DigestPerson]
    let decisions: [DigestRow]
    let questions: [DigestRow]
    let actions_open: [DigestRow]
    let actions_done: [DigestRow]
    let highlights: String
    let path: String?
}

final class DigestModel: ObservableObject {
    @Published var monday: Date = DigestModel.monday(of: Date())
    @Published var digest: Digest?
    @Published var loading = false
    @Published var writing = false
    @Published var message: String?
    var ownscribePath = ""

    static func monday(of date: Date) -> Date {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        return calendar.date(from: parts) ?? date
    }

    /// The date of a "2026-12-04" string.
    static func parseDay(_ value: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(value.prefix(10)))
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    var isThisWeek: Bool { Self.monday(of: Date()) == monday }

    func move(_ weeks: Int) {
        monday = Calendar.current.date(byAdding: .day, value: 7 * weeks, to: monday) ?? monday
        load()
    }

    func thisWeek() {
        monday = Self.monday(of: Date())
        load()
    }

    /// The week's digest, with the highlights saved earlier when there are some.
    func load() {
        loading = true
        message = nil
        let week = Self.dayString(monday)
        OwnscribeJSON.run(ownscribePath, ["digest", "--week", week, "--json"]) { [weak self] data in
            guard let self, Self.dayString(self.monday) == week else { return }
            self.loading = false
            guard var digest = OwnscribeJSON.decode(Digest.self, data) else {
                self.digest = nil
                self.message = "Couldn't read the week. Is ownscribe installed?"
                return
            }
            if digest.highlights.isEmpty, let saved = self.savedHighlights(digest.week) {
                digest = Digest(week: digest.week, from: digest.from, to: digest.to, meetings: digest.meetings,
                                hours: digest.hours, people: digest.people, decisions: digest.decisions,
                                questions: digest.questions, actions_open: digest.actions_open,
                                actions_done: digest.actions_done, highlights: saved, path: digest.path)
            }
            self.digest = digest
        }
    }

    /// Writes highlights with the local model and saves the digest to Digests/.
    func writeHighlights() {
        writing = true
        message = "Writing highlights with the local model…"
        let week = Self.dayString(monday)
        OwnscribeJSON.run(ownscribePath, ["digest", "--week", week, "--highlights", "--save", "--json"]) { [weak self] data in
            guard let self else { return }
            self.writing = false
            self.message = nil
            if let digest = OwnscribeJSON.decode(Digest.self, data) {
                if Self.dayString(self.monday) == week { self.digest = digest }
            } else {
                self.message = "Couldn't write highlights. Is the summary model downloaded?"
            }
        }
    }

    /// Saves the digest to Digests/ and shows it in Finder.
    func saveAndReveal() {
        let week = Self.dayString(monday)
        OwnscribeJSON.run(ownscribePath, ["digest", "--week", week, "--save", "--json"]) { [weak self] data in
            guard let digest = OwnscribeJSON.decode(Digest.self, data), let path = digest.path else {
                self?.message = "Couldn't save the digest."
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    /// Highlights from a digest saved earlier (Digests/<week>.md), so they aren't lost on reload.
    private func savedHighlights(_ week: String) -> String? {
        guard let root = recordingsRoot,
              let text = try? String(contentsOf: root.appendingPathComponent("Digests/\(week).md"), encoding: .utf8),
              let start = text.range(of: "## Highlights\n") else { return nil }
        let rest = text[start.upperBound...]
        let end = rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex
        let highlights = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        return highlights.isEmpty ? nil : highlights
    }

    /// The recordings folder, where Digests/ is.
    var recordingsRoot: URL?
}

struct DigestView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var digestModel: DigestModel

    private static let range: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Weekly Digest", subtitle: subtitle) {
                HStack(spacing: 6) {
                    Button { digestModel.move(-1) } label: { Image(systemName: "chevron.left") }
                        .help("The week before")
                    Button("This Week") { digestModel.thisWeek() }
                        .disabled(digestModel.isThisWeek)
                    Button { digestModel.move(1) } label: { Image(systemName: "chevron.right") }
                        .help("The week after")
                        .disabled(digestModel.isThisWeek)
                }
            }
            HStack(spacing: 10) {
                Button {
                    digestModel.writeHighlights()
                } label: {
                    Label(digestModel.digest?.highlights.isEmpty == false ? "Rewrite Highlights" : "Write Highlights",
                          systemImage: "sparkles")
                }
                .disabled(digestModel.writing || (digestModel.digest?.meetings.isEmpty ?? true))
                .help("The week's most important points, written by the local model (on this Mac).")
                Button { digestModel.saveAndReveal() } label: { Label("Save as File", systemImage: "square.and.arrow.down") }
                    .disabled(digestModel.digest == nil)
                    .help("Save it as a Markdown file in the Digests folder, next to your meetings.")
                if digestModel.writing || digestModel.loading { ProgressView().controlSize(.small) }
                if let message = digestModel.message {
                    Text(message).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            Divider()
            if let digest = digestModel.digest {
                if digest.meetings.isEmpty {
                    EmptyNote(title: "No meetings this week.", detail: "Recorded meetings appear here as the week goes on.")
                } else {
                    content(digest)
                }
            } else if !digestModel.loading {
                EmptyNote(title: "Nothing to show.", detail: digestModel.message ?? "")
            } else {
                Spacer()
            }
        }
        .onAppear {
            digestModel.ownscribePath = model.ownscribePath
            digestModel.recordingsRoot = URL(fileURLWithPath: model.rootPath)
            digestModel.load()
        }
        .onChange(of: model.revision) { _, _ in digestModel.load() }
    }

    private var subtitle: String {
        let start = digestModel.monday
        let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
        return "\(Self.range.string(from: start)) – \(Self.range.string(from: end))"
            + (digestModel.isThisWeek ? " · this week so far" : "")
    }

    private func content(_ d: Digest) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 24) {
                    stat("\(d.meetings.count)", d.meetings.count == 1 ? "meeting" : "meetings")
                    stat(String(format: "%g", d.hours), "hours")
                    stat("\(d.decisions.count)", "decisions")
                    stat("\(d.actions_open.count)", "open items")
                }
                if !d.highlights.isEmpty {
                    section("Highlights") {
                        Text(d.highlights).textSelection(.enabled)
                    }
                }
                if !d.people.isEmpty {
                    section("Most time with") {
                        Text(d.people.prefix(6).map { "\($0.name) (\($0.meetings))" }.joined(separator: " · "))
                            .foregroundColor(.secondary)
                    }
                }
                rows("Decisions", d.decisions, icon: "checkmark.seal")
                rows("Still open", d.questions, icon: "questionmark.circle")
                rows("Open action items", d.actions_open, icon: "circle")
                rows("Done", d.actions_done, icon: "checkmark.circle")
                section("Meetings") {
                    ForEach(d.meetings, id: \.folder) { meeting in
                        VStack(alignment: .leading, spacing: 2) {
                            MeetingLink(model: model, folder: meeting.folder,
                                        label: "\(shortDay.string(from: parseIndexDate(meeting.started))) · \(meeting.title)")
                            if !meeting.topics.isEmpty {
                                Text(meeting.topics.prefix(4).joined(separator: " · "))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption).foregroundColor(.secondary)
        }
    }

    @ViewBuilder private func rows(_ title: String, _ rows: [DigestRow], icon: String) -> some View {
        if !rows.isEmpty {
            section(title) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: icon).foregroundColor(.secondary).font(.caption)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.text).textSelection(.enabled)
                            HStack(spacing: 6) {
                                if let owner = row.owner { Text(owner) }
                                if let due = row.due_date ?? row.due { Text(due) }
                                MeetingLink(model: model, folder: row.meeting.folder, label: row.meeting.title, at: row.at)
                            }
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }
}

// MARK: - Brief: last time in this meeting

/// Your name as transcripts and action items use it (Settings › People & Language), to tell
/// your own action items from everyone else's.
enum MyName {
    static var value = ""

    static func refresh(_ ownscribePath: String, done: (() -> Void)? = nil) {
        OwnscribeJSON.run(ownscribePath, ["settings", "show"]) { data in
            guard let data, let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let me = (values["speakers.me"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            value = me.isEmpty ? (values["speakers.default_me"] as? String ?? "") : me
            Vocabulary.terms = Vocabulary.split((values["transcription.initial_prompt"] as? String ?? "") + ","
                                                + (values["transcription.hotwords"] as? String ?? ""))
            done?()
        }
    }

    /// Whether an action item's owner is you ("Robin", "Robin Hale", "me").
    static func owns(_ owner: String?) -> Bool {
        guard let owner = owner?.trimmingCharacters(in: .whitespaces).lowercased(), !owner.isEmpty else { return false }
        if ["me", "i", "myself"].contains(owner) { return true }
        let me = value.lowercased()
        guard !me.isEmpty else { return false }
        return owner == me || owner.split(separator: " ").first == me.split(separator: " ").first
    }
}

/// The "Spell these correctly" words, shared by transcription, summaries, drafts, dictation
/// and live captions (loaded with MyName).
enum Vocabulary {
    static var terms: [String] = []

    static func split(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw.components(separatedBy: CharacterSet(charactersIn: ",;\n")).compactMap { part in
            let term = part.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !term.isEmpty, term.count <= 60, seen.insert(term.lowercased()).inserted else { return nil }
            return term
        }
    }
}

struct BriefAction: Codable, Hashable {
    let text: String
    let owner: String?
    let due: String?
    let due_date: String?
    let at: Double?
    let meeting: DigestMeetingRef
}

struct Brief: Codable {
    let title: String
    let times: Int
    let last: DigestMeetingRef
    let decisions: [IndexItem]
    let questions: [IndexItem]
    let topics: [String]
    let open_actions: [BriefAction]
    let people: [String]

    var isEmpty: Bool { decisions.isEmpty && questions.isEmpty && open_actions.isEmpty && topics.isEmpty }

    /// One line for a notification: "Last time (Thu 3 Dec): 2 decisions, 1 open item."
    var oneLine: String {
        var parts: [String] = []
        if !decisions.isEmpty { parts.append("\(decisions.count) decision\(decisions.count == 1 ? "" : "s")") }
        if !questions.isEmpty { parts.append("\(questions.count) open question\(questions.count == 1 ? "" : "s")") }
        if !open_actions.isEmpty { parts.append("\(open_actions.count) open item\(open_actions.count == 1 ? "" : "s")") }
        let day = shortDay.string(from: parseIndexDate(last.started))
        let mine = open_actions.filter { MyName.owns($0.owner) }.count
        let owe = mine == 0 ? "" : " You still owe \(mine == 1 ? "1 item" : "\(mine) items")."
        return "Last time (\(day)): " + (parts.isEmpty ? "see what was discussed." : parts.joined(separator: ", ") + ".")
            + owe
    }

    static func load(_ ownscribePath: String, title: String, before: Date, done: @escaping (Brief?) -> Void) {
        let args = ["brief", "--title", title, "--before", indexDateString(before), "--json"]
        OwnscribeJSON.run(ownscribePath, args) { data in
            let brief = OwnscribeJSON.decode(Brief.self, data)
            done(brief.flatMap { $0.isEmpty ? nil : $0 })
        }
    }
}

/// "Last time in this meeting": what was decided, still open and still to do, from the
/// previous meeting with the same title. Shows nothing for a meeting with no earlier one.
struct BriefCard: View {
    let ownscribePath: String
    let title: String
    let before: Date
    var startExpanded = true
    let open: (String, Double?) -> Void
    @State private var brief: Brief?
    @State private var expanded = true
    @State private var loadedKey = ""

    var body: some View {
        Group {
            if let brief {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        list("Decided", brief.decisions.map(\.text), icon: "checkmark.seal")
                        list("Still open", brief.questions.map(\.text), icon: "questionmark.circle")
                        list("To do", brief.open_actions.map { $0.text + ($0.owner.map { " (\($0))" } ?? "") },
                             icon: "circle")
                        if !brief.topics.isEmpty {
                            Text("Talked about: " + brief.topics.prefix(6).joined(separator: " · "))
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Button("Open last time’s meeting") { open(brief.last.folder, nil) }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    .padding(.top, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Label {
                        Text("Last time · \(shortDay.string(from: parseIndexDate(brief.last.started)))")
                            .font(.callout.weight(.semibold))
                        + Text(brief.times > 1 ? "  (\(brief.times) earlier meetings)" : "")
                            .font(.caption).foregroundColor(.secondary)
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.07)))
            }
        }
        .onAppear(perform: load)
        .onChange(of: title) { _, _ in load() }
    }

    private func load() {
        let key = "\(title)|\(indexDateString(before))"
        guard key != loadedKey else { return }
        loadedKey = key
        expanded = startExpanded
        Brief.load(ownscribePath, title: title, before: before) { found in
            guard loadedKey == key else { return }
            brief = found
        }
    }

    @ViewBuilder private func list(_ heading: String, _ items: [String], icon: String) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(heading).font(.caption.weight(.semibold)).foregroundColor(.secondary)
                ForEach(Array(items.prefix(6).enumerated()), id: \.offset) { _, text in
                    Label { Text(text).textSelection(.enabled) } icon: {
                        Image(systemName: icon).font(.caption).foregroundColor(.secondary)
                    }
                    .font(.callout)
                }
            }
        }
    }
}
