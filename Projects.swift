// Project Status: one page per project with what its recent meetings decided, left open and
// assigned, and a button that drafts the week's status email for the client.

import AppKit
import SwiftUI

struct ProjectStatusView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview", decisions = "Decisions", questions = "Open Questions",
             actions = "Action Items", meetings = "Meetings", update = "Weekly Update"
        var id: String { rawValue }
    }

    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    @AppStorage("statusProject") private var chosen = ""
    @AppStorage("statusDays") private var days = 30
    @State private var tab: Tab = .overview
    @State private var query = ""
    @State private var gists: [String: String] = [:]
    @State private var showDone = false

    private var project: String {
        if let filter = model.projectFilter, !filter.isEmpty { return filter }
        let known = model.knownProjects
        return known.contains(chosen) ? chosen : known.first ?? ""
    }

    private var meetings: [IndexEntry] {
        insights.entries.filter { ($0.project ?? "") == project }.sorted { $0.date > $1.date }
    }

    private var recent: [IndexEntry] {
        let since = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? .distantPast
        return meetings.filter { $0.date >= since }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if project.isEmpty {
                EmptyState(symbol: "folder", title: "No projects yet",
                           detail: "Add projects in Settings › Notes › Projects, or put a meeting in a project from "
                               + "its right-click menu. Each project then gets a page here.")
            } else {
                switch tab {
                case .overview: overview
                case .decisions: itemsPage(decisions, symbol: "checkmark.seal", noun: "decisions")
                case .questions: itemsPage(questions, symbol: "questionmark.circle", noun: "open questions")
                case .actions: actionsPage
                case .meetings: meetingsPage
                case .update: ProjectUpdatePanel(ownscribePath: model.ownscribePath, project: project) { folder in
                    model.selection = folder
                }
                .id(project)
                }
            }
        }
        .onAppear(perform: loadGists)
        .onChange(of: project) { loadGists() }
        .onChange(of: insights.generation) { loadGists() }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if model.projectFilter?.isEmpty ?? true, model.knownProjects.count > 1 {
                    Menu {
                        ForEach(model.knownProjects, id: \.self) { name in Button(name) { chosen = name } }
                    } label: {
                        Text(project.isEmpty ? "Project" : project).font(.title2.bold())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } else {
                    Text(project.isEmpty ? "Project" : project).font(.title2.bold())
                }
                Spacer()
                Picker("", selection: $days) {
                    Text("Last 7 days").tag(7)
                    Text("Last 30 days").tag(30)
                    Text("Last 90 days").tag(90)
                    Text("All time").tag(36500)
                }
                .labelsHidden()
                .fixedSize()
            }
            if !project.isEmpty { chips }
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var chips: some View {
        let hours = recent.reduce(0) { $0 + $1.duration } / 3600
        let people = Set(recent.flatMap(\.people)).count
        return FlowLayout(spacing: 6) {
            chip("calendar", "\(recent.count) meeting\(recent.count == 1 ? "" : "s")")
            if hours > 0 { chip("clock", hours < 1 ? "\(Int(hours * 60)) min" : String(format: "%.1f h", hours)) }
            if people > 0 { chip("person.2", "\(people) people") }
            if let last = meetings.first { chip("arrow.counterclockwise", "Last \(relativeDay(last.date))") }
            chip("checklist", "\(openActions.count) open item\(openActions.count == 1 ? "" : "s")")
            if !questions.isEmpty { chip("questionmark.circle", "\(questions.count) open question\(questions.count == 1 ? "" : "s")") }
        }
    }

    private func chip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundColor(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.05)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    }

    // MARK: Data

    private var decisions: [(IndexEntry, IndexItem)] {
        recent.flatMap { entry in entry.decisions.map { (entry, $0) } }.filter { !isNothing($0.1.text) }
    }

    private var questions: [(IndexEntry, IndexItem)] {
        recent.flatMap { entry in entry.questions.map { (entry, $0) } }.filter { !isNothing($0.1.text) }
    }

    /// Action items of the project's meetings, from the window's list (so they can be ticked).
    private var projectActions: [ActionEntry] {
        let ids = Set(meetings.map(\.folder))
        return model.actions.filter { ids.contains($0.meetingID) }
    }

    private var openActions: [ActionEntry] { projectActions.filter { !$0.done } }

    private func isNothing(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t.hasPrefix("none") || t.hasPrefix("no ") || t == "n/a"
    }

    private func loadGists() {
        let folders = Array(meetings.prefix(30).map(\.folder))
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [String: String] = [:]
            for folder in folders {
                if let url = MeetingFiles.summary(URL(fileURLWithPath: folder)),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    found[folder] = TodayView.gist(of: text)
                }
            }
            DispatchQueue.main.async { gists = found }
        }
    }

    // MARK: Overview

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let latest = meetings.first {
                    card("Where it stands", symbol: "text.alignleft", prominent: true) {
                        if let gist = gists[latest.folder], !gist.isEmpty {
                            Text(gist).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 4) {
                            Text("From the latest meeting:").foregroundColor(.secondary)
                            MeetingLink(model: model, folder: latest.folder, label: latest.dayTitle)
                        }
                        .font(.caption)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)],
                          alignment: .leading, spacing: 14) {
                    card("Decisions", symbol: "checkmark.seal", count: decisions.count, more: .decisions) {
                        itemLines(Array(decisions.prefix(5)), empty: "No decisions in this period.")
                    }
                    card("Open Questions", symbol: "questionmark.circle", count: questions.count, more: .questions) {
                        itemLines(Array(questions.prefix(5)), empty: "Nothing left open.")
                    }
                    card("Action Items", symbol: "checklist", count: openActions.count, more: .actions) {
                        if openActions.isEmpty {
                            Text("Nothing open.").foregroundColor(.secondary)
                        } else {
                            ForEach(openActions.prefix(6)) { actionRow($0, showMeeting: false) }
                        }
                    }
                    card("Meetings", symbol: "calendar", count: recent.count, more: .meetings) {
                        ForEach(recent.prefix(5)) { entry in
                            HStack {
                                MeetingLink(model: model, folder: entry.folder, label: entry.dayTitle)
                                Spacer()
                                Text("\(Int(entry.duration / 60)) min").font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    peopleCard
                    topicsCard
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder private var peopleCard: some View {
        let counts = Dictionary(recent.flatMap(\.people).map { ($0, 1) }, uniquingKeysWith: +)
        if !counts.isEmpty {
            card("People", symbol: "person.2", count: counts.count) {
                FlowLayout(spacing: 6) {
                    ForEach(counts.sorted { $0.value > $1.value }.prefix(14), id: \.key) { name, n in
                        Text("\(name) · \(n)")
                            .font(.callout)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.accentColor.opacity(0.1)))
                    }
                }
            }
        }
    }

    @ViewBuilder private var topicsCard: some View {
        let topics = recent.flatMap { entry in entry.chapters.map { (entry, $0) } }
        if !topics.isEmpty {
            card("Topics", symbol: "number", count: topics.count) {
                ForEach(Array(topics.prefix(8).enumerated()), id: \.offset) { _, pair in
                    VStack(alignment: .leading, spacing: 1) {
                        Button(pair.1.title) { model.show(meetingID: pair.0.folder, at: pair.1.start) }
                            .buttonStyle(.link)
                        if let gist = pair.1.gist, !gist.isEmpty {
                            Text(gist).font(.caption).foregroundColor(.secondary).lineLimit(2)
                        }
                    }
                }
            }
        }
    }

    private func itemLines(_ items: [(IndexEntry, IndexItem)], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty { Text(empty).foregroundColor(.secondary) }
            ForEach(Array(items.enumerated()), id: \.offset) { _, pair in
                VStack(alignment: .leading, spacing: 2) {
                    styled(pair.1.text)
                    MeetingLink(model: model, folder: pair.0.folder, label: pair.0.dayTitle, at: pair.1.at)
                        .font(.caption)
                }
            }
        }
    }

    /// "Merge ranges: they're required…" with the part before the colon in bold, like the summary.
    private func styled(_ text: String) -> Text {
        let clean = text.replacingOccurrences(of: "**", with: "")
        if let colon = clean.firstIndex(of: ":"), clean.distance(from: clean.startIndex, to: colon) < 48 {
            return Text(String(clean[..<colon]) + ":").fontWeight(.semibold) + Text(String(clean[clean.index(after: colon)...]))
        }
        return Text(clean)
    }

    private func card<Content: View>(_ title: String, symbol: String, prominent: Bool = false, count: Int? = nil,
                                     more: Tab? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: symbol).font(.headline)
                Spacer()
                if let count, count > 0 { Text("\(count)").foregroundColor(.secondary).monospacedDigit() }
            }
            VStack(alignment: .leading, spacing: 8) { content() }
                .font(prominent ? .body : .callout)
                .textSelection(.enabled)
            if let more, (count ?? 0) > 5 {
                Button("See all \(count ?? 0) ›") { tab = more }.buttonStyle(.link).font(.caption)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10)
            .fill(prominent ? Color.accentColor.opacity(0.06) : Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
    }

    // MARK: Decisions and questions

    private func itemsPage(_ items: [(IndexEntry, IndexItem)], symbol: String, noun: String) -> some View {
        let filtered = query.isEmpty ? items : items.filter { $0.1.text.localizedCaseInsensitiveContains(query) }
        let byMeeting = Dictionary(grouping: filtered, by: { $0.0.folder })
        let order = recent.filter { byMeeting[$0.folder] != nil }
        return VStack(alignment: .leading, spacing: 0) {
            TextField("Filter \(noun)", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            if order.isEmpty {
                EmptyState(symbol: symbol, title: query.isEmpty ? "No \(noun) in this period" : "Nothing matches",
                           detail: query.isEmpty ? "They come from each meeting's summary." : "Try other words.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(order) { entry in
                            card(entry.dayTitle, symbol: symbol, count: byMeeting[entry.folder]?.count) {
                                ForEach(Array((byMeeting[entry.folder] ?? []).enumerated()), id: \.offset) { _, pair in
                                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                                        Text("•").foregroundColor(.secondary)
                                        styled(pair.1.text).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                                        Spacer(minLength: 0)
                                        if let at = pair.1.at {
                                            Button(clockString(at)) { model.show(meetingID: entry.folder, at: at) }
                                                .buttonStyle(.link)
                                                .font(.caption.monospacedDigit())
                                        }
                                    }
                                }
                                MeetingLink(model: model, folder: entry.folder, label: "Open meeting").font(.caption)
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    // MARK: Action items

    private var actionsPage: some View {
        let list = showDone ? projectActions : openActions
        let byOwner = Dictionary(grouping: list) { entry -> String in
            let owner = entry.owner?.trimmingCharacters(in: .whitespaces) ?? ""
            return owner.isEmpty ? "No owner" : owner
        }
        let owners = byOwner.keys.sorted { a, b in
            if MyName.owns(a) != MyName.owns(b) { return MyName.owns(a) }
            if (a == "No owner") != (b == "No owner") { return b == "No owner" }
            return byOwner[a]!.count > byOwner[b]!.count
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                Picker("", selection: $showDone) {
                    Text("Open").tag(false)
                    Text("All").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            if owners.isEmpty {
                EmptyState(symbol: "checklist", title: "Nothing open",
                           detail: "Action items from this project's meetings show up here, by person.")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 14, alignment: .top)],
                              alignment: .leading, spacing: 14) {
                        ForEach(owners, id: \.self) { owner in
                            card(MyName.owns(owner) ? "\(owner) (you)" : owner, symbol: "person",
                                 count: byOwner[owner]!.count) {
                                ForEach(byOwner[owner]!) { actionRow($0, showMeeting: true) }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func actionRow(_ entry: ActionEntry, showMeeting: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("", isOn: Binding(get: { entry.done }, set: { model.setDone(entry, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .strikethrough(entry.done)
                    .foregroundColor(entry.done ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if !showMeeting, let owner = entry.owner, !owner.isEmpty { Text(owner) }
                    if let due = entry.dueDate ?? entry.due { Text(due).foregroundColor(.orange) }
                    Button(showMeeting ? "\(shortDay.string(from: entry.started)) · \(entry.meetingTitle)" : "Open") {
                        if let at = entry.at { model.show(meetingID: entry.meetingID, at: at) }
                        else { model.selection = entry.meetingID }
                    }
                    .buttonStyle(.link)
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }
    }

    // MARK: Meetings

    private func counts(_ entry: IndexEntry) -> String {
        var parts: [String] = []
        if !entry.decisions.isEmpty { parts.append("\(entry.decisions.count) decisions") }
        if !entry.questions.isEmpty { parts.append("\(entry.questions.count) open questions") }
        let open = entry.actions.filter { !$0.done }.count
        if open > 0 { parts.append("\(open) open items") }
        return parts.joined(separator: " · ")
    }

    private func meetingRow(_ entry: IndexEntry) -> some View {
        let when = shortDay.string(from: entry.date) + " · \(Int(entry.duration / 60)) min"
        let summary = counts(entry)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                MeetingLink(model: model, folder: entry.folder, label: entry.title).font(.headline)
                Spacer()
                Text(when).font(.caption).foregroundColor(.secondary)
            }
            if let gist = gists[entry.folder], !gist.isEmpty {
                Text(gist).font(.callout).foregroundColor(.secondary).lineLimit(3)
            }
            if !summary.isEmpty { Text(summary).font(.caption).foregroundColor(.secondary) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
    }

    private var meetingsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(recent) { meetingRow($0) }
            }
            .padding(16)
        }
    }
}

private func relativeDay(_ date: Date) -> String {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .full
    return f.localizedString(for: date, relativeTo: Date())
}

/// The weekly status email, written by the local model and editable before it's sent.
struct ProjectUpdatePanel: View {
    let ownscribePath: String
    let project: String
    let openMeeting: (String) -> Void
    @StateObject private var draft = DraftModel()
    @State private var days = 7
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                // Two lines at most, and it gets the width first: a wrapping text told to take whatever
                // height it needs can be squeezed to one word per line and push the page out of the window.
                Text("A status email for the client from this project's meetings: what happened, decisions, "
                     + "next steps and open questions. Edit it before you send it.")
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                Picker("", selection: $days) {
                    Text("This week").tag(7)
                    Text("Two weeks").tag(14)
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: days) { if !draft.output.isEmpty { start() } }
            }
            HStack(spacing: 6) {  // always there, so the page doesn't jump as the status comes and goes
                if let status = draft.status {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundColor(.secondary)
                } else if let error = draft.error {
                    Text(error).foregroundColor(.red).lineLimit(2).textSelection(.enabled)
                }
            }
            .frame(height: 20)
            TextEditor(text: $draft.output)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 240, maxHeight: .infinity)  // the editor takes the room, nothing else
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12)))
                .overlay(alignment: .center) {
                    if draft.output.isEmpty && !draft.busy {
                        Text("Click Draft Weekly Update to write it.").foregroundColor(.secondary)
                            .allowsHitTesting(false)
                    }
                }
            if !draft.sources.isEmpty {
                HStack(spacing: 6) {
                    Text("From:").foregroundColor(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(draft.sources, id: \.ref) { source in
                                Button("\(source.date) · \(source.title)") {
                                    if let folder = draft.folders[source.ref]?.0 { openMeeting(folder) }
                                }
                                .buttonStyle(.link)
                            }
                        }
                    }
                    .frame(height: 20)  // a horizontal scroll view otherwise grows to fill the height
                }
                .font(.caption)
            }
            HStack {
                Button(draft.output.isEmpty ? "Draft Weekly Update" : "Write Again") { start() }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.busy)
                Spacer()
                Button(copied ? "Copied" : "Copy") { copy() }.disabled(draft.output.isEmpty)
                Button("Open as Email") { openEmail() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.output.isEmpty || draft.busy)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onDisappear { draft.stop() }
    }

    private func start() {
        copied = false
        draft.ownscribePath = ownscribePath
        draft.customArgs = ["update", "--json", "--project", project, "--days", String(days)]
        draft.run()
    }

    /// The "Subject: …" line and the rest.
    private var parts: (String, String) {
        let text = draft.output.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = text.components(separatedBy: "\n")
        if let first = lines.first, first.lowercased().hasPrefix("subject:") {
            lines.removeFirst()
            let subject = first.dropFirst("subject:".count).trimmingCharacters(in: .whitespaces)
            return (subject, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return ("\(project) update", text)
    }

    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(draft.output, forType: .string)
        copied = true
    }

    private func openEmail() {
        let (subject, body) = parts
        var components = URLComponents()
        components.scheme = "mailto"
        components.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body)]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }
}
