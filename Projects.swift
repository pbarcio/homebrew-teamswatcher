// Project Status: one page per project with what its recent meetings decided, left open and
// assigned, and a button that drafts the week's status email for the client.

import AppKit
import SwiftUI

struct ProjectStatusView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    @AppStorage("statusProject") private var chosen = ""
    @AppStorage("statusDays") private var days = 30
    @State private var showUpdate = false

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
            PageHeader(title: project.isEmpty ? "Project Status" : project, subtitle: subtitle) {
                HStack(spacing: 8) {
                    if model.projectFilter?.isEmpty ?? true, model.knownProjects.count > 1 {
                        Picker("", selection: Binding(get: { project }, set: { chosen = $0 })) {
                            ForEach(model.knownProjects, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    Picker("", selection: $days) {
                        Text("Last 7 days").tag(7)
                        Text("Last 30 days").tag(30)
                        Text("Last 90 days").tag(90)
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button {
                        showUpdate = true
                    } label: {
                        Label("Draft Weekly Update", systemImage: "envelope")
                    }
                    .disabled(project.isEmpty)
                    .help("Write this week's status email for the client from the project's meetings")
                }
            }
            Divider()
            if project.isEmpty {
                EmptyNote(title: "No projects yet",
                          detail: "Add projects in Settings › Projects, or put a meeting in a project from its "
                              + "right-click menu. Each project then gets a status page here.")
            } else if recent.isEmpty {
                EmptyNote(title: "No meetings in the last \(days) days",
                          detail: meetings.first.map { "The last one was \(relativeDay($0.date)): \($0.title)." }
                              ?? "Meetings put in \(project) show up here.")
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14, alignment: .top)],
                              alignment: .leading, spacing: 14) {
                        card("Open Action Items", symbol: "checklist", count: openActions.count) { actionsList }
                        card("Decisions", symbol: "checkmark.seal", count: decisions.count) {
                            itemList(decisions, empty: "No decisions recorded.")
                        }
                        card("Open Questions", symbol: "questionmark.circle", count: questions.count) {
                            itemList(questions, empty: "Nothing left open.")
                        }
                        card("Meetings", symbol: "calendar", count: recent.count) { meetingsList }
                    }
                    .padding(16)
                }
            }
        }
        .sheet(isPresented: $showUpdate) {
            ProjectUpdateSheet(ownscribePath: model.ownscribePath, project: project) { folder in
                showUpdate = false
                model.selection = folder
            }
        }
    }

    private var subtitle: String {
        guard !project.isEmpty else { return "Pick a project to see where it stands." }
        let n = recent.count
        var parts = ["\(n) meeting\(n == 1 ? "" : "s") in the last \(days) days"]
        if let last = meetings.first { parts.append("last \(relativeDay(last.date))") }
        let people = Set(recent.flatMap(\.people)).count
        if people > 0 { parts.append("\(people) people") }
        return parts.joined(separator: " · ")
    }

    // MARK: Content

    private var decisions: [(IndexEntry, IndexItem)] {
        recent.flatMap { entry in entry.decisions.map { (entry, $0) } }
    }

    private var questions: [(IndexEntry, IndexItem)] {
        recent.flatMap { entry in entry.questions.map { (entry, $0) } }
    }

    private var openActions: [(IndexEntry, IndexAction)] {
        meetings.prefix(40).flatMap { entry in entry.actions.filter { !$0.done }.map { (entry, $0) } }
    }

    private var actionsList: some View {
        let byOwner = Dictionary(grouping: openActions) { pair in
            let owner = pair.1.owner?.trimmingCharacters(in: .whitespaces) ?? ""
            return owner.isEmpty ? "No owner" : owner
        }
        let owners = byOwner.keys.sorted { a, b in
            if MyName.owns(a) != MyName.owns(b) { return MyName.owns(a) }
            if (a == "No owner") != (b == "No owner") { return b == "No owner" }
            return byOwner[a]!.count > byOwner[b]!.count
        }
        return VStack(alignment: .leading, spacing: 10) {
            if owners.isEmpty { Text("Nothing open.").foregroundColor(.secondary) }
            ForEach(owners, id: \.self) { owner in
                VStack(alignment: .leading, spacing: 4) {
                    Text(MyName.owns(owner) ? "\(owner) (you)" : owner).font(.caption.bold()).foregroundColor(.secondary)
                    ForEach(byOwner[owner]!.prefix(8), id: \.1.id) { entry, action in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "circle").font(.caption2).foregroundColor(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(action.text).fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 6) {
                                    if let due = action.due_date ?? action.due { Text(due).foregroundColor(.orange) }
                                    MeetingLink(model: model, folder: entry.folder, label: entry.dayTitle, at: action.at)
                                }
                                .font(.caption)
                            }
                        }
                    }
                    if byOwner[owner]!.count > 8 {
                        Text("and \(byOwner[owner]!.count - 8) more").font(.caption).foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private func itemList(_ items: [(IndexEntry, IndexItem)], empty: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty { Text(empty).foregroundColor(.secondary) }
            ForEach(Array(items.prefix(12).enumerated()), id: \.offset) { _, pair in
                VStack(alignment: .leading, spacing: 1) {
                    Text(pair.1.text).fixedSize(horizontal: false, vertical: true)
                    MeetingLink(model: model, folder: pair.0.folder, label: pair.0.dayTitle, at: pair.1.at)
                        .font(.caption)
                }
            }
            if items.count > 12 {
                Text("and \(items.count - 12) more").font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private var meetingsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(recent.prefix(10)) { entry in
                HStack {
                    MeetingLink(model: model, folder: entry.folder, label: entry.dayTitle)
                    Spacer()
                    Text("\(Int(entry.duration / 60)) min").font(.caption).foregroundColor(.secondary).monospacedDigit()
                }
            }
        }
    }

    private func card<Content: View>(_ title: String, symbol: String, count: Int,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: symbol).font(.headline)
                Spacer()
                if count > 0 { Text("\(count)").foregroundColor(.secondary).monospacedDigit() }
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
    }
}

private func relativeDay(_ date: Date) -> String {
    let f = RelativeDateTimeFormatter()
    f.unitsStyle = .full
    return f.localizedString(for: date, relativeTo: Date())
}

/// The weekly status email, written by the local model and editable before it's sent.
struct ProjectUpdateSheet: View {
    let ownscribePath: String
    let project: String
    let openMeeting: (String) -> Void
    @StateObject private var draft = DraftModel()
    @State private var days = 7
    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Weekly Update · \(project)").font(.title3.bold())
                Spacer()
                Picker("", selection: $days) {
                    Text("This week").tag(7)
                    Text("Two weeks").tag(14)
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: days) { start() }
            }
            if let status = draft.status {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundColor(.secondary)
                }
            }
            if let error = draft.error { Text(error).foregroundColor(.red).textSelection(.enabled) }
            TextEditor(text: $draft.output)
                .font(.body)
                .frame(minHeight: 300)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12)))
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
                }
                .font(.caption)
            }
            HStack {
                Button("Write Again") { start() }.disabled(draft.busy)
                Spacer()
                Button("Close") { draft.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(copied ? "Copied" : "Copy") { copy() }.disabled(draft.output.isEmpty)
                Button("Open as Email") { openEmail() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.output.isEmpty || draft.busy)
            }
        }
        .padding(18)
        .frame(width: 640)
        .onAppear { start() }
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
