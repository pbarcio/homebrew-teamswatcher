// Prepare: one page for the meeting about to start. What you owe these people, what they owe you,
// their emails since last time, the questions still open and what was decided. From
// `ownscribe prep --json`, which matches names, the series and the project; no model, so it's quick.

import AppKit
import SwiftUI

struct PrepItem: Codable, Hashable {
    let id: String
    let folder: String
    let text: String
    let owner: String?
    let due_date: String?
    let at: Double?
    let source: String
    let from: String
    let started: String
}

struct PrepEmail: Codable, Hashable {
    let folder: String
    let subject: String
    let from: String
    let sent: String
    let preview: String
}

struct PrepQuestion: Codable, Hashable {
    let text: String
    let at: Double?
    let meeting: DigestMeetingRef
}

struct Prep: Codable {
    let title: String
    let project: String?
    let people: [String]
    let times: Int
    let last: DigestMeetingRef?
    let decisions: [IndexItem]
    let topics: [String]
    let you_owe: [PrepItem]
    let you_owe_count: Int
    let they_owe: [PrepItem]
    let they_owe_count: Int
    let emails: [PrepEmail]
    let emails_count: Int
    let questions: [PrepQuestion]

    /// "You owe 2 · they owe you 3 · 4 emails since · 2 open questions"
    var oneLine: String {
        var parts: [String] = []
        if you_owe_count > 0 { parts.append("you owe \(you_owe_count)") }
        if they_owe_count > 0 { parts.append("they owe you \(they_owe_count)") }
        if emails_count > 0 { parts.append("\(emails_count) email\(emails_count == 1 ? "" : "s") since last time") }
        if !questions.isEmpty { parts.append("\(questions.count) open question\(questions.count == 1 ? "" : "s")") }
        if parts.isEmpty, let last {
            return "Last time was \(shortDay.string(from: parseIndexDate(last.started)))"
        }
        let line = parts.joined(separator: " · ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    /// As plain text, to paste into a chat or an agenda.
    var text: String {
        var lines = [title]
        func add(_ heading: String, _ rows: [String]) {
            if !rows.isEmpty { lines += ["", heading] + rows.map { "• " + $0 } }
        }
        add("I owe", you_owe.map { $0.text + ($0.due_date.map { " (due \(DueText.day($0)))" } ?? "") })
        add("Waiting on", they_owe.map { ($0.owner.map { "\($0): " } ?? "") + $0.text })
        add("Still open", questions.map(\.text))
        add("Decided last time", decisions.map(\.text))
        return lines.joined(separator: "\n")
    }

    static func load(_ ownscribePath: String, _ meeting: CalendarMeeting, done: @escaping (Prep?) -> Void) {
        var args = ["prep", "--title", meeting.title, "--before", indexDateString(meeting.start), "--json"]
        for name in meeting.attendees.prefix(20) { args += ["--attendee", name] }
        if let fresh = UserDefaults.standard.string(forKey: "freshStart"), !fresh.isEmpty {
            args += ["--fresh-start", fresh]
        }
        OwnscribeJSON.run(ownscribePath, args) { data in done(OwnscribeJSON.decode(Prep.self, data)) }
    }
}

/// On Home's next meeting: the facts in a line and a way in. Shows nothing when there's nothing.
struct PrepLine: View {
    @ObservedObject var model: LibraryModel
    let meeting: CalendarMeeting
    @State private var prep: Prep?
    @State private var loadedKey = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let prep {
                Text(prep.oneLine).font(.ui(.body)).foregroundColor(Theme.text)
                Button { model.prepare(meeting) } label: { Label("Prepare", systemImage: "doc.text.magnifyingglass") }
                    .buttonStyle(PillButtonStyle(kind: .primary, large: true))
            }
        }
        .onAppear(perform: load)
        .onChange(of: meeting.id) { _, _ in load() }
        .onChange(of: model.revision) { _, _ in loadedKey = ""; load() }
    }

    private func load() {
        let key = meeting.id
        guard key != loadedKey else { return }
        loadedKey = key
        Prep.load(model.ownscribePath, meeting) { found in
            guard loadedKey == key else { return }
            prep = found
        }
    }
}

struct PrepView: View {
    @ObservedObject var model: LibraryModel
    @State private var prep: Prep?
    @State private var loading = false
    @State private var copied = false

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        ScrollView {
            if let meeting = model.preparing {
                VStack(alignment: .leading, spacing: 22) {
                    header(meeting)
                    if let prep {
                        content(prep)
                    } else if loading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Nothing on record yet for this meeting or the people in it.")
                            .foregroundColor(.secondary)
                    }
                    if !meeting.notes.isEmpty {
                        section("From the invite", "calendar") {
                            Text(meeting.notes).font(.ui(.callout)).foregroundColor(.secondary)
                                .textSelection(.enabled).lineLimit(14)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                EmptyState(symbol: "calendar", title: "No meeting chosen",
                           detail: "Open Prepare from the next meeting on Home, or from its notification.")
            }
        }
        .background(Theme.bg)
        .onAppear(perform: load)
        .onChange(of: model.preparing) { _, _ in prep = nil; load() }
        .onChange(of: model.revision) { _, _ in load() }
    }

    private func header(_ meeting: CalendarMeeting) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(meeting.start > Date() ? "IN \(HomeView.until(meeting.start).uppercased())" : "NOW")
                    .font(.ui(.caption).weight(.bold)).tracking(1.4).foregroundColor(Theme.accentText)
                Text(meeting.title).font(.custom(Theme.fontFamily, size: 28 * Theme.scale).weight(.heavy)).tracking(-0.6)
                Text("\(Self.time.string(from: meeting.start)) – \(Self.time.string(from: meeting.end))"
                     + (meeting.attendees.isEmpty ? "" : " · with " + meeting.attendees.prefix(8).joined(separator: ", ")
                        + (meeting.attendees.count > 8 ? " +\(meeting.attendees.count - 8)" : "")))
                    .foregroundColor(.secondary)
            }
            Spacer()
            if let prep {
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prep.text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                .buttonStyle(.pill)
                .help("Copy it as text, for a chat or an agenda")
            }
        }
    }

    @ViewBuilder private func content(_ prep: Prep) -> some View {
        if !prep.you_owe.isEmpty {
            section("You owe (\(prep.you_owe_count))", "hand.raised") { items(prep.you_owe, prep.you_owe_count) }
        }
        if !prep.they_owe.isEmpty {
            section("They owe you (\(prep.they_owe_count))", "hourglass") { items(prep.they_owe, prep.they_owe_count) }
        }
        if !prep.questions.isEmpty {
            section("Still open", "questionmark.circle") {
                ForEach(prep.questions, id: \.self) { question in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(question.text).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button(shortDay.string(from: parseIndexDate(question.meeting.started))) {
                            go(question.meeting.folder, question.at)
                        }
                        .buttonStyle(.link)
                        .font(.ui(.caption))
                    }
                }
            }
        }
        if !prep.emails.isEmpty {
            section("Emails since last time (\(prep.emails_count))", "envelope") {
                ForEach(prep.emails, id: \.folder) { email in
                    Button { model.readEmail(at: email.folder) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(email.subject).font(.ui(.body).weight(.medium)).lineLimit(1)
                            Text("\(email.from) · \(shortDay.string(from: parseIndexDate(email.sent)))"
                                 + (email.preview.isEmpty ? "" : " · " + email.preview))
                                .font(.ui(.caption)).foregroundColor(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        if let last = prep.last {
            section("Last time · \(shortDay.string(from: parseIndexDate(last.started)))", "clock.arrow.circlepath") {
                ForEach(Array(prep.decisions.enumerated()), id: \.offset) { _, decision in
                    Label(decision.text, systemImage: "checkmark.seal").textSelection(.enabled)
                }
                if !prep.topics.isEmpty {
                    Text("Talked about: " + prep.topics.prefix(6).joined(separator: " · "))
                        .font(.ui(.caption)).foregroundColor(.secondary)
                }
                Button("Open last time’s meeting") { go(last.folder, nil) }.buttonStyle(.link)
            }
        }
    }

    /// The live items, so ticking one off here is the same as anywhere else.
    @ViewBuilder private func items(_ rows: [PrepItem], _ count: Int) -> some View {
        ForEach(rows, id: \.self) { row in
            VStack(alignment: .leading, spacing: 2) {
                if let entry = model.action(LibraryModel.suggestionKey(folder: row.folder, id: row.id)) {
                    CompactActionRow(model: model, entry: entry)
                } else {
                    Text(row.text).font(.ui(.callout)).padding(.leading, 26)
                }
                if row.source != "typed", !row.from.isEmpty {
                    Text("from \(row.from) · \(shortDay.string(from: parseIndexDate(row.started)))")
                        .font(.ui(.caption)).foregroundColor(.secondary).lineLimit(1).padding(.leading, 26)
                }
            }
        }
        if count > rows.count {
            Text("and \(count - rows.count) more").font(.ui(.caption)).foregroundColor(.secondary)
        }
    }

    private func go(_ folder: String, _ at: Double?) {
        if let at { model.show(meetingID: folder, at: at) } else {
            model.selection = folder
            model.tab = .summary
        }
    }

    private func load() {
        guard let meeting = model.preparing else { return }
        loading = true
        Prep.load(model.ownscribePath, meeting) { found in
            guard model.preparing?.id == meeting.id else { return }
            loading = false
            prep = found
        }
    }

    private func section<Content: View>(_ title: String, _ symbol: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.custom(Theme.fontFamily, size: 16 * Theme.scale).weight(.heavy))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(padding: 16)
    }
}
