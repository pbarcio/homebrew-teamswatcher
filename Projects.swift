// Project Status: one page per project with what its recent meetings decided, left open and
// assigned, and a button that drafts the week's status email for the client.

import AppKit
import SwiftUI

struct ProjectStatusView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview", actions = "Commitments", meetings = "Meetings", decisions = "Decisions",
             plan = "Plan", update = "Weekly Update", email = "Email"
        var id: String { rawValue }
    }

    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    @AppStorage("statusProject") private var chosen = ""
    @AppStorage("statusDays") private var days = 30
    @AppStorage("statusTab") private var tab: Tab = .overview
    /// Weekly Update shows this project's update ("project") or the week across all meetings ("all").
    @AppStorage("updateScope") private var updateScope = "project"
    @State private var query = ""
    @State private var gists: [String: String] = [:]
    @State private var showDone = false
    @State private var scopeDecision: String?
    @ObservedObject private var plans = PlanStore.shared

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
            if tab == .update {
                weeklyUpdate
            } else if project.isEmpty {
                EmptyState(symbol: "folder", title: "No projects yet",
                           detail: "Add projects in Settings › Notes › Projects, or put a meeting in a project from "
                               + "its right-click menu. Each project then gets a page here.")
            } else {
                switch tab {
                case .overview: overview
                case .decisions: itemsPage(decisions, symbol: "checkmark.seal", noun: "decisions")
                case .plan:
                    PlanPage(model: model, project: project,
                             suggestedRisks: questions.map { ($0.1.text.replacingOccurrences(of: "**", with: ""),
                                                              $0.0.dayTitle) },
                             seenPeople: Array(Set(meetings.prefix(40).flatMap(\.people))).sorted())
                    .id(project)
                case .actions: actionsPage
                case .meetings: meetingsPage
                case .update: weeklyUpdate
                case .email: EmailsPage(model: model, project: project)
                }
            }
        }
        .onAppear {
            plans.root = model.rootPath
            loadGists()
        }
        .onChange(of: project) { loadGists() }
        .sheet(isPresented: Binding(get: { scopeDecision != nil }, set: { if !$0 { scopeDecision = nil } })) {
            ScopeChangeSheet(project: project, decision: scopeDecision ?? "",
                             shown: Binding(get: { scopeDecision != nil }, set: { if !$0 { scopeDecision = nil } }))
        }
        .onChange(of: insights.generation) { loadGists() }
    }

    // MARK: Weekly Update

    /// This project's status email, or the week across every meeting (what was the Weekly Digest).
    private var weeklyUpdate: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("", selection: Binding(get: { project.isEmpty ? "all" : updateScope }, set: { updateScope = $0 })) {
                Text(project.isEmpty ? "This Project" : project).tag("project")
                Text("All Meetings This Week").tag("all")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(project.isEmpty)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            if project.isEmpty || updateScope == "all" {
                DigestView(model: model, digestModel: model.digest, embedded: true)
            } else {
                ProjectUpdatePanel(ownscribePath: model.ownscribePath, project: project) { folder in
                    model.selection = folder
                }
                .id(project)
            }
        }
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
                if !project.isEmpty { StatusChip(project: project) }
                Spacer()
                if !project.isEmpty {
                    Button {
                        MarkdownExport.run(model, project: project)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderless)
                    .help("Export this project as Markdown")
                }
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

    /// The project's commitments (from its meetings, moved here, or typed in), from the window's
    /// list so they can be ticked.
    private var projectActions: [ActionEntry] {
        model.actions.filter { model.projectOf($0) == project }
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
                    card("Open Questions", symbol: "questionmark.circle", count: questions.count, more: .plan) {
                        itemLines(Array(questions.prefix(5)), empty: "Nothing left open.")
                    }
                    milestonesCard
                    card("Commitments", symbol: "checklist", count: openActions.count, more: .actions) {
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
                                    itemRow(entry, pair.1, decision: noun == "decisions")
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

    private func itemRow(_ entry: IndexEntry, _ item: IndexItem, decision: Bool) -> some View {
        let change = decision ? plans.plan(project).scopeChanges.first(where: { $0.decision == item.text }) : nil
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundColor(.secondary)
                styled(item.text).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                Spacer(minLength: 0)
                if let at = item.at {
                    Button(clockString(at)) { model.show(meetingID: entry.folder, at: at) }
                        .buttonStyle(.link)
                        .font(.caption.monospacedDigit())
                }
            }
            if let change {
                Label("Scope change" + (change.before.isEmpty && change.after.isEmpty ? ""
                                        : ": \(change.before) → \(change.after)"),
                      systemImage: "arrow.left.arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(ProjectHealth.stalled.color)
                    .padding(.leading, 16)
            }
        }
        .contextMenu {
            if decision {
                Button(change == nil ? "Mark as Scope Change…" : "Edit Scope Change…") { scopeDecision = item.text }
            }
        }
    }

    @ViewBuilder private var milestonesCard: some View {
        let plan = plans.plan(project)
        let open = plan.milestones.filter { !$0.done }.sorted { ($0.date ?? "9999") < ($1.date ?? "9999") }
        if !plan.milestones.isEmpty {
            card("Milestones", symbol: "flag", count: open.count) {
                if open.isEmpty { Text("All done.").foregroundColor(.secondary) }
                ForEach(open.prefix(5)) { m in
                    HStack {
                        Text(m.title)
                        Spacer()
                        Text(countdown(m.date, done: false)).font(.caption.monospacedDigit()).foregroundColor(.secondary)
                    }
                }
                Button("Open Plan ›") { tab = .plan }.buttonStyle(.link).font(.caption)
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
            Toggle("", isOn: Binding(get: { entry.done }, set: { model.complete(entry, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .strikethrough(entry.done)
                    .foregroundColor(entry.done ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                DoneNoteView(model: model, entry: entry)
                HStack(spacing: 6) {
                    if !showMeeting, let owner = entry.owner, !owner.isEmpty { Text(owner) }
                    if let due = entry.dueDate ?? entry.due { Text(due).foregroundColor(.orange) }
                    if entry.isTyped {
                        Text("added by you")
                    } else {
                        Button(showMeeting ? model.sourceLabel(entry, format: shortDay) : "Open") { model.openSource(entry) }
                            .buttonStyle(.link)
                    }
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

// MARK: - Project status, set by you

/// A project's status. Only ever set by hand: the app shows facts beside it, never a verdict.
enum ProjectHealth: String, CaseIterable, Identifiable {
    case onTrack = "on_track", atRisk = "at_risk", stalled = "stalled"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .onTrack: return "On track"
        case .atRisk: return "At risk"
        case .stalled: return "Stalled"
        }
    }

    var color: Color {
        switch self {
        case .onTrack: return Color(red: 0.06, green: 0.46, blue: 0.43)
        case .atRisk: return Color(red: 0.76, green: 0.25, blue: 0.05)
        case .stalled: return Color(red: 0.63, green: 0.38, blue: 0.03)
        }
    }
}

struct StatusRecord: Equatable {
    let health: ProjectHealth
    /// YYYY-MM-DD
    let setOn: String
}

/// ~/.config/ownscribe/project_status.json:
/// {"projects": {"Northwind": {"status": "at_risk", "set_on": "2026-12-07"}}}
final class ProjectStatusStore: ObservableObject {
    static let shared = ProjectStatusStore()
    @Published private(set) var statuses: [String: StatusRecord] = [:]

    static var url: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/ownscribe/project_status.json")
    }

    private init() { statuses = Self.load() }

    static func load() -> [String: StatusRecord] {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = object["projects"] as? [String: [String: Any]] else { return [:] }
        var out: [String: StatusRecord] = [:]
        for (name, raw) in projects {
            guard let value = raw["status"] as? String, let health = ProjectHealth(rawValue: value) else { continue }
            out[name] = StatusRecord(health: health, setOn: raw["set_on"] as? String ?? "")
        }
        return out
    }

    func reload() { statuses = Self.load() }

    /// Sets (or, with nil, clears) a project's status.
    func set(_ project: String, _ health: ProjectHealth?) {
        var all = Self.load()
        if let health { all[project] = StatusRecord(health: health, setOn: DigestModel.dayString(Date())) }
        else { all.removeValue(forKey: project) }
        var projects: [String: [String: String]] = [:]
        for (name, record) in all { projects[name] = ["status": record.health.rawValue, "set_on": record.setOn] }
        let folder = Self.url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["projects": projects],
                                                  options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.url)
        }
        statuses = all
    }
}

/// "At risk ▾  set by you · Dec 7": a menu to change it.
struct StatusChip: View {
    let project: String
    @ObservedObject private var store = ProjectStatusStore.shared

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMM d")
        return f
    }()

    var body: some View {
        let record = store.statuses[project]
        HStack(spacing: 6) {
            Menu {
                ForEach(ProjectHealth.allCases) { health in
                    Button {
                        store.set(project, health)
                    } label: {
                        if record?.health == health { Label(health.label, systemImage: "checkmark") }
                        else { Text(health.label) }
                    }
                }
                if record != nil {
                    Divider()
                    Button("Clear Status") { store.set(project, nil) }
                }
            } label: {
                Text((record?.health.label ?? "Set status") + " ▾")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(record?.health.color ?? .secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill((record?.health.color ?? Color.primary).opacity(record == nil ? 0.05 : 0.12)))
            .help("Only you set this. TeamsWatcher never changes it.")
            if let record {
                let date = DigestModel.parseDay(record.setOn).map { Self.day.string(from: $0) }
                Text("set by you" + (date.map { " · \($0)" } ?? ""))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Home

/// Every project on one page, ranked by facts: overdue first, then what's due soonest.
struct HomeView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    @ObservedObject private var store = ProjectStatusStore.shared
    @State private var adding = false

    struct Row: Identifiable {
        let name: String
        var id: String { name }
        let owe: [ActionEntry]
        let overdue: Int
        let dueToday: Int
        let waiting: [ActionEntry]
        let nextDue: String?
        let lastMeeting: Date?
        var isQuiet: Bool { owe.isEmpty && waiting.isEmpty }
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return f
    }()

    private var today: String { DigestModel.dayString(Date()) }
    private var openOwe: [ActionEntry] { model.iOwe.filter { !$0.done } }
    private var openWaiting: [ActionEntry] { model.waitingOn.filter { !$0.done } }

    private var rows: [Row] {
        let today = self.today
        let owe = openOwe
        let waiting = openWaiting
        var names = model.knownProjects
        if (owe + waiting).contains(where: { model.projectOf($0).isEmpty }) { names.append("") }
        var lastMeetings: [String: Date] = [:]
        for entry in insights.entries {
            let name = entry.project ?? ""
            if lastMeetings[name].map({ entry.date > $0 }) ?? true { lastMeetings[name] = entry.date }
        }
        let built = names.map { name -> Row in
            let mine = owe.filter { model.projectOf($0) == name }
            return Row(name: name, owe: mine,
                       overdue: mine.filter { ($0.dueDate ?? "9999") < today }.count,
                       dueToday: mine.filter { $0.dueDate == today }.count,
                       waiting: waiting.filter { model.projectOf($0) == name },
                       nextDue: mine.compactMap(\.dueDate).filter { $0 >= today }.min(),
                       lastMeeting: lastMeetings[name])
        }
        return built.sorted { a, b in
            if a.isQuiet != b.isQuiet { return !a.isQuiet }
            if a.overdue != b.overdue { return a.overdue > b.overdue }
            if a.dueToday != b.dueToday { return a.dueToday > b.dueToday }
            if a.nextDue != b.nextDue { return (a.nextDue ?? "9999") < (b.nextDue ?? "9999") }
            if a.owe.count != b.owe.count { return a.owe.count > b.owe.count }
            if a.name.isEmpty != b.name.isEmpty { return !a.name.isEmpty }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Home").font(.title2.bold())
                    Text(Date().formatted(date: .complete, time: .omitted)).foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    MarkdownExport.run(model)
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Write a Markdown file per project into a folder you choose")
                Button {
                    adding = true
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .help("Add a commitment (⌃⌥T from any app)")
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    tiles
                    Text("PROJECTS").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                    if rows.isEmpty {
                        Text("No projects yet. Add them in Settings › Notes › Projects, or put a meeting in a project "
                             + "from its right-click menu.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(rows) { projectRow($0) }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            store.reload()
            PlanStore.shared.root = model.rootPath
            PlanStore.shared.reload()
        }
        .sheet(isPresented: $adding) {
            QuickAddForm(projects: model.knownProjects, myName: model.myName,
                         save: { text, owner, project, due in
                             model.addTyped(text: text, owner: owner, project: project, dueDate: due)
                             adding = false
                         },
                         cancel: { adding = false })
        }
    }

    // MARK: Tiles

    private var tiles: some View {
        let owe = openOwe
        let overdue = owe.filter { ($0.dueDate ?? "9999") < today }.count
        let dueToday = owe.filter { $0.dueDate == today }.count
        let tomorrow = DigestModel.dayString(Date().addingTimeInterval(86400))
        let dueTomorrow = owe.filter { $0.dueDate == tomorrow }.count
        let waiting = openWaiting
        let oldest = waiting.min { $0.started < $1.started }
        return HStack(spacing: 12) {
            tile("I OWE", "\(owe.count)", overdue > 0 ? "\(overdue) overdue" : "nothing overdue",
                 warn: overdue > 0) {
                model.selection = LibraryModel.actionsID
            }
            tile("DUE TODAY", "\(dueToday)", dueTomorrow > 0 ? "\(dueTomorrow) tomorrow" : "nothing tomorrow",
                 warn: false) {
                UserDefaults.standard.set("due", forKey: "oweGrouping")
                model.selection = LibraryModel.actionsID
            }
            tile("WAITING ON", "\(waiting.count)",
                 oldest.map { "oldest \(age($0)), \($0.owner ?? "")" } ?? "nobody", warn: false) {
                model.selection = LibraryModel.waitingID
            }
        }
    }

    private func tile(_ title: String, _ value: String, _ detail: String, warn: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.weight(.semibold)).foregroundColor(.secondary)
                Text(value).font(.system(size: 30, weight: .semibold, design: .monospaced))
                    .foregroundColor(warn ? ProjectHealth.atRisk.color : .primary)
                Text(detail).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Project rows

    private func projectRow(_ row: Row) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Text(row.name.isEmpty ? "No project" : row.name).font(.headline)
                    if !row.name.isEmpty { StatusChip(project: row.name) }
                }
                Text(facts(row)).font(.callout).foregroundColor(.secondary).lineLimit(2)
            }
            Spacer()
            if !row.owe.isEmpty {
                count(row.owe.count, "you owe", warn: false)
            }
            if row.overdue > 0 {
                count(row.overdue, "overdue", warn: true)
            }
            if !row.waiting.isEmpty {
                count(row.waiting.count, "waiting", warn: false)
            }
            Button("Open") { open(row) }
                .buttonStyle(.link)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        .opacity(row.isQuiet ? 0.6 : 1)
    }

    private func count(_ n: Int, _ label: String, warn: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text("\(n)").font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundColor(warn ? ProjectHealth.atRisk.color : .primary)
            Text(label).font(.caption2).foregroundColor(.secondary)
        }
        .frame(minWidth: 52, alignment: .trailing)
    }

    /// Plain facts, never a verdict.
    private func facts(_ row: Row) -> String {
        var parts: [String] = []
        if let next = row.nextDue, let date = DigestModel.parseDay(next) {
            parts.append(next == today ? "due today" : "next due \(Self.day.string(from: date))")
        }
        if let oldest = row.waiting.min(by: { $0.started < $1.started }) {
            parts.append("waiting on \(oldest.owner ?? "someone") for \(age(oldest))")
        }
        let stale = row.owe.filter { $0.started < Date().addingTimeInterval(-7 * 86400) }.count
        if stale > 0 { parts.append("\(stale) older than 7 days") }
        if let last = row.lastMeeting { parts.append("last meeting \(relativeDay(last))") }
        if !row.name.isEmpty,
           let milestone = PlanStore.shared.plan(row.name).milestones.filter({ !$0.done && $0.date != nil })
               .min(by: { ($0.date ?? "") < ($1.date ?? "") }) {
            parts.append("\(milestone.title): \(countdown(milestone.date, done: false))")
        }
        if parts.isEmpty { return row.isQuiet ? "Nothing open." : "No dates set." }
        return parts.joined(separator: " · ")
    }

    private func age(_ entry: ActionEntry) -> String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: entry.started),
                                                   to: Calendar.current.startOfDay(for: Date())).day ?? 0
        return days <= 0 ? "today" : days == 1 ? "1 day" : "\(days) days"
    }

    private func open(_ row: Row) {
        if row.name.isEmpty {
            UserDefaults.standard.set("", forKey: "commitmentProject")
            model.selection = LibraryModel.actionsID
        } else {
            UserDefaults.standard.set(row.name, forKey: "statusProject")
            model.selection = LibraryModel.projectID
        }
    }
}

// MARK: - Plan (milestones, risks and issues, people, scope changes, resources)

struct Milestone: Identifiable, Hashable {
    var id: String
    var title: String
    var date: String?
    var done: Bool
}

struct RiskItem: Identifiable, Hashable {
    var id: String
    var text: String
    /// "risk" or "issue"
    var kind: String
    /// "", "low", "medium" or "high": set by you.
    var severity: String
    /// "open" or "closed"
    var status: String
    var source: String
}

struct PlanPerson: Identifiable, Hashable {
    var name: String
    var role: String
    var id: String { name.lowercased() }
}

struct ScopeChange: Identifiable, Hashable {
    var decision: String
    var before: String
    var after: String
    var date: String
    var id: String { decision }
}

struct LinkItem: Identifiable, Hashable {
    var title: String
    var url: String
    var id: String { title + "|" + url }
}

struct SnippetItem: Identifiable, Hashable {
    var title: String
    var text: String
    var id: String { title + "|" + text }
}

struct ProjectPlan {
    var milestones: [Milestone] = []
    var risks: [RiskItem] = []
    var people: [PlanPerson] = []
    var scopeChanges: [ScopeChange] = []
    var links: [LinkItem] = []
    var snippets: [SnippetItem] = []
    var note = ""

    init() {}

    init(_ raw: [String: Any]) {
        func list(_ key: String) -> [[String: Any]] { raw[key] as? [[String: Any]] ?? [] }
        milestones = list("milestones").compactMap { m in
            guard let title = m["title"] as? String else { return nil }
            return Milestone(id: m["id"] as? String ?? UUID().uuidString, title: title, date: m["date"] as? String,
                             done: m["done"] as? Bool ?? false)
        }
        risks = list("risks").compactMap { r in
            guard let text = r["text"] as? String else { return nil }
            return RiskItem(id: r["id"] as? String ?? UUID().uuidString, text: text, kind: r["kind"] as? String ?? "risk",
                            severity: r["severity"] as? String ?? "", status: r["status"] as? String ?? "open",
                            source: r["source"] as? String ?? "")
        }
        people = list("people").compactMap { p in
            (p["name"] as? String).map { PlanPerson(name: $0, role: p["role"] as? String ?? "") }
        }
        scopeChanges = list("scope_changes").compactMap { c in
            guard let decision = c["decision"] as? String else { return nil }
            return ScopeChange(decision: decision, before: c["before"] as? String ?? "", after: c["after"] as? String ?? "",
                               date: c["date"] as? String ?? "")
        }
        links = list("links").compactMap { l in
            (l["url"] as? String).map { LinkItem(title: l["title"] as? String ?? $0, url: $0) }
        }
        snippets = list("snippets").compactMap { s in
            (s["text"] as? String).map { SnippetItem(title: s["title"] as? String ?? "Snippet", text: $0) }
        }
        note = raw["note"] as? String ?? ""
    }

    /// Back into the file's shape, keeping any keys this version doesn't know.
    func merged(into raw: [String: Any]) -> [String: Any] {
        var out = raw
        out["milestones"] = milestones.map { m -> [String: Any] in
            var d: [String: Any] = ["id": m.id, "title": m.title, "done": m.done]
            if let date = m.date { d["date"] = date }
            return d
        }
        out["risks"] = risks.map { ["id": $0.id, "text": $0.text, "kind": $0.kind, "severity": $0.severity,
                                    "status": $0.status, "source": $0.source] }
        out["people"] = people.map { ["name": $0.name, "role": $0.role] }
        out["scope_changes"] = scopeChanges.map { ["decision": $0.decision, "before": $0.before, "after": $0.after,
                                                   "date": $0.date] }
        out["links"] = links.map { ["title": $0.title, "url": $0.url] }
        out["snippets"] = snippets.map { ["title": $0.title, "text": $0.text] }
        out["note"] = note
        return out
    }
}

/// `<notes folder>/.projects/plans.json`, shared with ownscribe (plans.py) for the weekly update.
final class PlanStore: ObservableObject {
    static let shared = PlanStore()
    @Published private(set) var revision = 0
    private var raw: [String: Any] = [:]
    var root = "" {
        didSet { if root != oldValue { reload() } }
    }

    private var url: URL {
        URL(fileURLWithPath: root).appendingPathComponent(".projects/plans.json")
    }

    func reload() {
        guard !root.isEmpty else { return }
        if let data = try? Data(contentsOf: url),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            raw = object["projects"] as? [String: Any] ?? [:]
        } else {
            raw = [:]
        }
        revision += 1
    }

    func plan(_ project: String) -> ProjectPlan {
        ProjectPlan(raw[project] as? [String: Any] ?? [:])
    }

    func update(_ project: String, _ change: (inout ProjectPlan) -> Void) {
        guard !root.isEmpty, !project.isEmpty else { return }
        reload()  // someone (or ownscribe) may have written it since
        var plan = self.plan(project)
        change(&plan)
        raw[project] = plan.merged(into: raw[project] as? [String: Any] ?? [:])
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: ["projects": raw], options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
        revision += 1
    }

    static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
    }
}

/// Project › Plan: Milestones, Risks and issues, People, Resources.
struct PlanPage: View {
    enum PlanTab: String, CaseIterable, Identifiable {
        case milestones = "Milestones", risks = "Risks and issues", people = "People", resources = "Resources"
        var id: String { rawValue }
    }

    @ObservedObject var model: LibraryModel
    let project: String
    /// Open questions from the project's recent meetings: (text, "Standup, Mar 3").
    let suggestedRisks: [(String, String)]
    /// Names seen in the project's meetings.
    let seenPeople: [String]
    @ObservedObject private var store = PlanStore.shared
    @AppStorage("planSection") private var section = PlanTab.milestones.rawValue

    var body: some View {
        let plan = store.plan(project)
        VStack(alignment: .leading, spacing: 0) {
            Picker("", selection: $section) {
                ForEach(PlanTab.allCases) { Text($0.rawValue).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch PlanTab(rawValue: section) ?? .milestones {
                    case .milestones: MilestonesEditor(project: project, plan: plan)
                    case .risks: RisksEditor(project: project, plan: plan, suggested: suggestedRisks)
                    case .people: PlanPeopleEditor(project: project, plan: plan, seen: seenPeople)
                    case .resources: ResourcesEditor(project: project, plan: plan)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { store.root = model.rootPath; store.reload() }
    }
}

private let planDay: DateFormatter = {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate("EEE MMM d")
    return f
}()

/// "in 5 days", "today", "3 days past its date": a fact, not a verdict.
func countdown(_ day: String?, done: Bool) -> String {
    guard let day, let date = DigestModel.parseDay(day) else { return "no date" }
    let calendar = Calendar.current
    let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
    let when = planDay.string(from: date)
    if done { return when }
    if n == 0 { return "\(when) · today" }
    if n > 0 { return "\(when) · in \(n) day\(n == 1 ? "" : "s")" }
    return "\(when) · \(-n) day\(n == -1 ? "" : "s") past its date"
}

struct MilestonesEditor: View {
    let project: String
    let plan: ProjectPlan
    @State private var title = ""
    @State private var date = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("New milestone or key date", text: $title).textFieldStyle(.roundedBorder).onSubmit(add)
                DatePicker("", selection: $date, displayedComponents: .date).labelsHidden()
                Button("Add", action: add).disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if plan.milestones.isEmpty {
                Text("Key dates for this project: go-lives, sign-offs, deadlines. The next one shows on Home.")
                    .foregroundColor(.secondary)
            }
            ForEach(plan.milestones.sorted { ($0.date ?? "9999") < ($1.date ?? "9999") }) { m in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Toggle("", isOn: Binding(get: { m.done }, set: { value in
                        PlanStore.shared.update(project) { plan in
                            if let i = plan.milestones.firstIndex(where: { $0.id == m.id }) { plan.milestones[i].done = value }
                        }
                    }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    Text(m.title).strikethrough(m.done).foregroundColor(m.done ? .secondary : .primary)
                    Spacer()
                    let late = !m.done && (m.date ?? "9999") < DigestModel.dayString(Date())
                    Text(countdown(m.date, done: m.done))
                        .font(.callout.monospacedDigit())
                        .foregroundColor(late ? ProjectHealth.atRisk.color : .secondary)
                }
                .contextMenu {
                    Button("Remove") {
                        PlanStore.shared.update(project) { plan in plan.milestones.removeAll { $0.id == m.id } }
                    }
                }
            }
        }
    }

    private func add() {
        let text = title.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let day = DigestModel.dayString(date)
        PlanStore.shared.update(project) { plan in
            plan.milestones.append(Milestone(id: PlanStore.newID(), title: text, date: day, done: false))
        }
        title = ""
    }
}

struct RisksEditor: View {
    let project: String
    let plan: ProjectPlan
    let suggested: [(String, String)]
    @State private var text = ""
    @State private var kind = "risk"

    private let severities = ["low", "medium", "high"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("New risk or issue", text: $text).textFieldStyle(.roundedBorder).onSubmit { add(text, kind, "") }
                Picker("", selection: $kind) {
                    Text("Risk").tag("risk")
                    Text("Issue").tag("issue")
                }
                .labelsHidden()
                .fixedSize()
                Button("Add") { add(text, kind, "") }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("A risk might happen; an issue already has. You set the severity; TeamsWatcher never does.")
                .font(.caption).foregroundColor(.secondary)
            let items = plan.risks.sorted { ($0.status == "open" ? 0 : 1, $0.text) < ($1.status == "open" ? 0 : 1, $1.text) }
            ForEach(items) { risk in row(risk) }
            let known = Set(plan.risks.map { $0.text.lowercased() })
            let fresh = suggested.filter { !known.contains($0.0.lowercased()) }
            if !fresh.isEmpty {
                Text("Open questions from this project's calls").font(.headline).padding(.top, 8)
                ForEach(Array(fresh.prefix(12).enumerated()), id: \.offset) { _, pair in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pair.0)
                            Text(pair.1).font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("Add as risk") { add(pair.0, "risk", pair.1) }.buttonStyle(.link)
                        Button("Add as issue") { add(pair.0, "issue", pair.1) }.buttonStyle(.link)
                    }
                }
            }
        }
    }

    private func row(_ risk: RiskItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(risk.kind == "issue" ? "ISSUE" : "RISK")
                .font(.caption2.weight(.bold))
                .foregroundColor(risk.kind == "issue" ? ProjectHealth.atRisk.color : ProjectHealth.stalled.color)
                .frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(risk.text).strikethrough(risk.status == "closed")
                    .foregroundColor(risk.status == "closed" ? .secondary : .primary)
                if !risk.source.isEmpty { Text("from " + risk.source).font(.caption).foregroundColor(.secondary) }
            }
            Spacer()
            Menu {
                ForEach(severities, id: \.self) { s in
                    Button(s.capitalized) { set(risk) { $0.severity = s } }
                }
                Divider()
                Button("No Severity") { set(risk) { $0.severity = "" } }
            } label: {
                Text(risk.severity.isEmpty ? "Severity ▾" : risk.severity.capitalized + " ▾").font(.caption.weight(.semibold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Button(risk.status == "closed" ? "Reopen" : "Close") {
                set(risk) { $0.status = $0.status == "closed" ? "open" : "closed" }
            }
            .buttonStyle(.link)
        }
        .contextMenu {
            Button("Remove") { PlanStore.shared.update(project) { plan in plan.risks.removeAll { $0.id == risk.id } } }
        }
    }

    private func set(_ risk: RiskItem, _ change: @escaping (inout RiskItem) -> Void) {
        PlanStore.shared.update(project) { plan in
            if let i = plan.risks.firstIndex(where: { $0.id == risk.id }) { change(&plan.risks[i]) }
        }
    }

    private func add(_ value: String, _ kind: String, _ source: String) {
        let line = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        PlanStore.shared.update(project) { plan in
            plan.risks.append(RiskItem(id: PlanStore.newID(), text: line, kind: kind, severity: "", status: "open",
                                       source: source))
        }
        if value == text { text = "" }
    }
}

struct PlanPeopleEditor: View {
    let project: String
    let plan: ProjectPlan
    let seen: [String]
    @State private var name = ""

    static let roles = ["Sponsor", "Approver", "Decision maker", "Contributor", "Informed"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Add a person", text: $name).textFieldStyle(.roundedBorder).onSubmit { add(name) }
                Button("Add") { add(name) }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !plan.people.isEmpty && !plan.people.contains(where: { $0.role == "Approver" }) {
                Label("Nobody is named as approver.", systemImage: "exclamationmark.circle")
                    .foregroundColor(ProjectHealth.stalled.color)
            }
            ForEach(plan.people) { person in
                HStack {
                    Text(person.name)
                    Spacer()
                    Menu {
                        ForEach(Self.roles, id: \.self) { role in
                            Button(role) { setRole(person, role) }
                        }
                        Divider()
                        Button("No Role") { setRole(person, "") }
                    } label: {
                        Text(person.role.isEmpty ? "Role ▾" : person.role + " ▾").font(.callout)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                .contextMenu {
                    Button("Remove") {
                        PlanStore.shared.update(project) { plan in plan.people.removeAll { $0.id == person.id } }
                    }
                }
            }
            let known = Set(plan.people.map(\.id))
            let others = seen.filter { !known.contains($0.lowercased()) }
            if !others.isEmpty {
                Text("In this project's meetings").font(.headline).padding(.top, 8)
                FlowLayout(spacing: 6) {
                    ForEach(others.prefix(30), id: \.self) { person in
                        Button("+ " + person) { add(person) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private func setRole(_ person: PlanPerson, _ role: String) {
        PlanStore.shared.update(project) { plan in
            if let i = plan.people.firstIndex(where: { $0.id == person.id }) { plan.people[i].role = role }
        }
    }

    private func add(_ value: String) {
        let person = value.trimmingCharacters(in: .whitespaces)
        guard !person.isEmpty else { return }
        PlanStore.shared.update(project) { plan in
            if !plan.people.contains(where: { $0.id == person.lowercased() }) {
                plan.people.append(PlanPerson(name: person, role: ""))
            }
        }
        if value == name { name = "" }
    }
}

/// Project › Plan › Resources: links, snippets to copy, and a context note. Kept in plans.json.
struct ResourcesEditor: View {
    let project: String
    let plan: ProjectPlan
    @State private var linkTitle = ""
    @State private var linkURL = ""
    @State private var snippetTitle = ""
    @State private var snippetText = ""
    @State private var note = ""
    @State private var noteLoaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Links").font(.headline)
                HStack {
                    TextField("Title", text: $linkTitle).textFieldStyle(.roundedBorder).frame(width: 180)
                    TextField("https://… (SharePoint, Jira, status board)", text: $linkURL)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addLink)
                    Button("Add", action: addLink).disabled(linkURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if plan.links.isEmpty {
                    Text("Drop the project's usual places here: the SOW, the board, the shared folder.")
                        .font(.callout).foregroundColor(.secondary)
                }
                ForEach(plan.links) { link in
                    HStack {
                        Button(link.title) { open(link.url) }.buttonStyle(.link)
                        Text(link.url).font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }
                    .contextMenu {
                        Button("Copy Link") { copy(link.url) }
                        Button("Remove") {
                            PlanStore.shared.update(project) { plan in plan.links.removeAll { $0.id == link.id } }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Snippets").font(.headline)
                HStack(alignment: .top) {
                    TextField("Title", text: $snippetTitle).textFieldStyle(.roundedBorder).frame(width: 180)
                    TextField("Text to copy: a dial-in, an address, a standard reply", text: $snippetText, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(1...4)
                    Button("Add", action: addSnippet)
                        .disabled(snippetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ForEach(plan.snippets) { snippet in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snippet.title).fontWeight(.semibold)
                            Text(snippet.text).font(.callout).foregroundColor(.secondary).lineLimit(3)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Button("Copy") { copy(snippet.text) }.buttonStyle(.link)
                    }
                    .contextMenu {
                        Button("Remove") {
                            PlanStore.shared.update(project) { plan in plan.snippets.removeAll { $0.id == snippet.id } }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Context note").font(.headline)
                    Spacer()
                    if note != plan.note {
                        Button("Save Note") {
                            let text = note
                            PlanStore.shared.update(project) { plan in plan.note = text }
                        }
                        .keyboardShortcut("s", modifiers: .command)
                    }
                }
                TextEditor(text: $note)
                    .font(.body)
                    .frame(minHeight: 120)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                Text("Background you'd want before a call: who's who, history, what to avoid. Only for you.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .onAppear {
            if !noteLoaded { note = plan.note; noteLoaded = true }
        }
        .onDisappear {
            let text = note
            if text != PlanStore.shared.plan(project).note {
                PlanStore.shared.update(project) { plan in plan.note = text }
            }
        }
    }

    private func open(_ value: String) {
        if let url = URL(string: value), url.scheme != nil {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: (value as NSString).expandingTildeInPath))
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func addLink() {
        var url = linkURL.trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { return }
        if !url.contains("://"), !url.hasPrefix("/"), !url.hasPrefix("~"), url.contains(".") { url = "https://" + url }
        let title = linkTitle.trimmingCharacters(in: .whitespaces)
        PlanStore.shared.update(project) { plan in
            plan.links.append(LinkItem(title: title.isEmpty ? url : title, url: url))
        }
        linkTitle = ""
        linkURL = ""
    }

    private func addSnippet() {
        let text = snippetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let title = snippetTitle.trimmingCharacters(in: .whitespaces)
        PlanStore.shared.update(project) { plan in
            plan.snippets.append(SnippetItem(title: title.isEmpty ? "Snippet" : title, text: text))
        }
        snippetTitle = ""
        snippetText = ""
    }
}

/// Writes a Markdown file per project into a folder you choose (`ownscribe export-markdown`).
enum MarkdownExport {
    static func run(_ model: LibraryModel, project: String? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = project.map { "Choose a folder for \($0).md" }
            ?? "Choose a folder for the project files (one Markdown file per project, plus Index.md)"
        if let last = UserDefaults.standard.string(forKey: "markdownExportFolder") {
            panel.directoryURL = URL(fileURLWithPath: last)
        }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        UserDefaults.standard.set(folder.path, forKey: "markdownExportFolder")
        var args = ["export-markdown", folder.path, "--json"]
        if let project { args += ["--project", project] }
        OwnscribeJSON.run(model.ownscribePath, args) { data in
            let files = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] } ?? []
            if files.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Nothing was exported"
                alert.informativeText = data == nil ? "ownscribe couldn't write the files. Try Settings › Troubleshooting."
                    : "There are no projects with meetings, commitments or a plan yet."
                alert.runModal()
            } else {
                NSWorkspace.shared.activateFileViewerSelecting(files.map { URL(fileURLWithPath: $0) })
            }
        }
    }
}

/// "Scope change" on a decision: what it was before and after. Set by you.
struct ScopeChangeSheet: View {
    let project: String
    let decision: String
    @Binding var shown: Bool
    @State private var before = ""
    @State private var after = ""

    var body: some View {
        let existing = PlanStore.shared.plan(project).scopeChanges.first { $0.decision == decision }
        VStack(alignment: .leading, spacing: 12) {
            Text("Scope change").font(.headline)
            Text(decision).foregroundColor(.secondary)
            TextField("Before", text: $before).textFieldStyle(.roundedBorder)
            TextField("After", text: $after).textFieldStyle(.roundedBorder)
            HStack {
                if existing != nil {
                    Button("Not a Scope Change") {
                        PlanStore.shared.update(project) { plan in plan.scopeChanges.removeAll { $0.decision == decision } }
                        shown = false
                    }
                }
                Spacer()
                Button("Cancel") { shown = false }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    PlanStore.shared.update(project) { plan in
                        plan.scopeChanges.removeAll { $0.decision == decision }
                        plan.scopeChanges.append(ScopeChange(decision: decision, before: before, after: after,
                                                             date: DigestModel.dayString(Date())))
                    }
                    shown = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460)
        .onAppear {
            before = existing?.before ?? ""
            after = existing?.after ?? ""
        }
    }
}
