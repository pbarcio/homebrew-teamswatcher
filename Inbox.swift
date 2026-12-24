// The Inbox: everything that needs sorting, in one list you can clear from the keyboard.
//
// New items from calls and emails, items that look done, emails Mail sync had no project for, and
// recordings with voices to name or no summary. ↑↓ to move, one letter to decide, Z to take it back.
// Nothing here is closed or filed without you.

import AppKit
import SwiftUI

/// An email to you with no project yet (`.emails/unsorted.json`, written by `ownscribe email sync`).
struct InboxEmail: Identifiable, Hashable {
    let id: String
    let path: String
    let subject: String
    let from: String
    let fromAddress: String
    let sent: Date?
    let preview: String
}

enum InboxRow: Identifiable, Hashable {
    case done(ActionEntry, Suggestion)
    case item(ActionEntry)
    case email(InboxEmail)
    case split(MeetingItem, MeetingItem)
    case voices(MeetingItem)
    case noSummary(MeetingItem)

    var id: String {
        switch self {
        case .done(let entry, _), .item(let entry): return "item|" + entry.key
        case .email(let email): return "email|" + email.id
        case .split(_, let second): return "split|" + second.id
        case .voices(let meeting), .noSummary(let meeting): return "meeting|" + meeting.id
        }
    }
}

struct Inbox {
    var done: [InboxRow] = []
    var items: [InboxRow] = []
    var emails: [InboxRow] = []
    var recordings: [InboxRow] = []
    /// Recordings from more than a month ago: listed when asked for, never counted.
    var older: [InboxRow] = []

    var count: Int { done.count + items.count + emails.count + recordings.count }
    var rows: [InboxRow] { done + items + emails + recordings }
    var sections: [(title: String, rows: [InboxRow])] {
        let all: [(title: String, rows: [InboxRow])] = [
            (title: "Looks done?", rows: done), (title: "New items", rows: items),
            (title: "Emails with no project", rows: emails), (title: "Recordings", rows: recordings),
        ]
        return all.filter { !$0.rows.isEmpty }
    }
}

struct InboxView: View {
    @ObservedObject var model: LibraryModel
    var openSettings: (() -> Void)?
    @State private var selected: String?
    @State private var choosing: InboxRow?
    @State private var showOlder = false
    @State private var undo: [UndoStep] = []
    @FocusState private var focused: Bool

    private struct UndoStep {
        let label: String
        let row: String
        let action: () -> Void
    }

    private enum Act { case keep, dismiss, done, mine, project, open }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return f
    }()

    private var rows: [InboxRow] { model.inbox.rows + (showOlder ? model.inbox.older : []) }

    var body: some View {
        let inbox = model.inbox
        return VStack(alignment: .leading, spacing: 0) {
            header(inbox)
            Divider()
            if let error = model.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text(error).font(.ui(.callout)).textSelection(.enabled)
                    Spacer()
                    Button { model.lastError = nil } label: { Image(systemName: "xmark").accessibilityLabel("Dismiss") }.buttonStyle(.borderless)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            if inbox.count == 0 && inbox.older.isEmpty {
                EmptyState(symbol: "tray", title: "All sorted",
                           detail: "New items from calls and emails, things that look done, emails with no project "
                               + "and voices to name show up here.")
            } else {
                list(inbox)
            }
        }
        .background(Theme.bg)
        .sheet(item: $choosing) { row in
            ProjectChooser(title: projectTitle(row), projects: model.knownProjects,
                           choose: { name in
                               choosing = nil
                               assign(row, name)
                               focused = true
                           },
                           cancel: { choosing = nil; focused = true })
        }
    }

    private func header(_ inbox: Inbox) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Inbox").font(.ui(.title2).bold())
                Text(model.filing > 0 ? "Filing \(model.filing) email\(model.filing == 1 ? "" : "s")…"
                                      : inbox.count == 0 ? "Nothing to sort" : "\(inbox.count) to sort")
                    .font(.ui(.caption)).foregroundColor(.secondary)
            }
            Spacer()
            if let last = undo.last {
                Button("Undo \(last.label)") { undoLast() }
                    .buttonStyle(.pill)
                    .help("Z")
            }
            Menu {
                Button("Keep All New Items") { keepAll(inbox.items) }.disabled(inbox.items.isEmpty)
                Button("Dismiss All Emails") { skipAll(inbox.emails) }.disabled(inbox.emails.isEmpty)
                Button("Dismiss Older Recordings") { dismissAll(inbox.older) }.disabled(inbox.older.isEmpty)
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("More actions")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func list(_ inbox: Inbox) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(inbox.sections, id: \.title) { section in
                        SectionHeader(title: section.title, count: section.rows.count).padding(.top, 12)
                        ForEach(section.rows) { row in rowView(row).id(row.id) }
                    }
                    if !inbox.older.isEmpty { older(inbox.older) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(phases: [.down, .repeat]) { press in key(press) }
            .onAppear {
                if selected == nil { selected = rows.first?.id }
                focused = true
            }
            .onChange(of: selected) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Text("↑↓ move   A keep   D dismiss   X done   M mine   P project   S later   O open   Z undo")
                .font(.ui(.caption)).foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(Theme.panel)
        }
    }

    @ViewBuilder private func older(_ rows: [InboxRow]) -> some View {
        SectionHeader(title: "Older recordings", count: rows.count).padding(.top, 16)
        HStack(spacing: 10) {
            Text("From more than a month ago, not counted. Review Older Meetings in Settings writes missing summaries "
                 + "in the background.")
                .font(.ui(.caption)).foregroundColor(.secondary)
            Spacer()
            if let openSettings { Button("Open Settings…", action: openSettings).buttonStyle(.link) }
            Button(showOlder ? "Hide" : "Show") { showOlder.toggle() }.buttonStyle(.link)
        }
        if showOlder {
            ForEach(rows) { row in rowView(row).id(row.id) }
        }
    }

    // MARK: Rows

    private func rowView(_ row: InboxRow) -> some View {
        let isSelected = selected == row.id
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol(row)).foregroundColor(isSelected ? Theme.accentText : Theme.dim)
                .frame(width: 20).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title(row)).font(.ui(.body).weight(.medium)).foregroundColor(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let more = detail(row) {
                    Text(more).font(.ui(.callout)).foregroundColor(.secondary).lineLimit(isSelected ? 5 : 1)
                }
                Text(source(row)).font(.ui(.caption)).foregroundColor(.secondary).lineLimit(1)
                if isSelected { buttons(row).padding(.top, 4) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(isSelected ? Theme.accentSoft : Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? Theme.accent.opacity(0.5) : Theme.line))
        .contentShape(Rectangle())
        .onTapGesture {
            selected = row.id
            focused = true
        }
    }

    private func symbol(_ row: InboxRow) -> String {
        switch row {
        case .done: return "questionmark.circle"
        case .item(let entry): return entry.isEmail ? "envelope.badge" : "checklist"
        case .email: return "envelope"
        case .split: return "link"
        case .voices: return "person.crop.circle.badge.questionmark"
        case .noSummary: return "doc.badge.plus"
        }
    }

    private func title(_ row: InboxRow) -> String {
        switch row {
        case .done(let entry, _), .item(let entry): return entry.text
        case .email(let email): return email.subject
        case .split(let first, let second): return "\(first.title)  +  \(second.title)"
        case .voices(let meeting), .noSummary(let meeting): return meeting.title
        }
    }

    private func detail(_ row: InboxRow) -> String? {
        switch row {
        case .done(_, let suggestion): return "“\(suggestion.evidence)”"
        case .email(let email): return email.preview.isEmpty ? nil : email.preview
        default: return nil
        }
    }

    private func source(_ row: InboxRow) -> String {
        switch row {
        case .done(_, let suggestion):
            return "\(suggestion.sourceKind == "email" ? "Email" : "Meeting"): \(suggestion.sourceTitle), "
                + String(suggestion.sourceDate.prefix(10))
        case .item(let entry):
            var parts: [String] = []
            switch model.owed(entry) {
            case .mine: parts.append("you")
            case .nobody: parts.append("no owner yet")
            case .theirs: parts.append(entry.owner ?? "")
            }
            if let due = entry.dueDate ?? entry.due { parts.append(DueText.label(due).replacingOccurrences(of: "Due ", with: "due ")) }
            let project = model.projectOf(entry)
            if !project.isEmpty { parts.append(project) }
            parts.append(model.sourceLabel(entry, format: Self.day))
            return parts.joined(separator: " · ")
        case .email(let email):
            return email.from + (email.sent.map { " · " + Self.day.string(from: $0) } ?? "")
        case .split: return "Looks like one call cut in two"
        case .voices(let meeting), .noSummary(let meeting): return MeetingRow.subtitle(meeting)
        }
    }

    /// The selected row's buttons, main one first; the same as the keys.
    @ViewBuilder private func buttons(_ row: InboxRow) -> some View {
        HStack(spacing: 8) {
            switch row {
            case .done:
                button("Mark Done", .done, row, main: true)
                button("Not Yet", .dismiss, row)
                button("Open", .open, row)
            case .item(let entry):
                button("Keep", .keep, row, main: true)
                if model.owed(entry) != .mine { button("Mine", .mine, row) }
                button("Project…", .project, row)
                button("Done", .done, row)
                button("Not a Commitment", .dismiss, row)
                button("Open", .open, row)
            case .email(let email):
                button("File Under…", .project, row, main: true)
                button("Dismiss", .dismiss, row)
                button("Open in Mail", .open, row)
                Button("Never from \(email.from.isEmpty ? "This Sender" : email.from)") {
                    advance(from: row)
                    model.skipUnsorted(email, sender: true)
                }
                .buttonStyle(PillButtonStyle(kind: .quiet))
            case .split:
                button("Join", .keep, row, main: true).disabled(model.busyMessage != nil)
                button("Not the Same", .dismiss, row)
            case .voices:
                button("Name Speakers…", .keep, row, main: true)
                button("Dismiss", .dismiss, row)
                button("Open", .open, row)
            case .noSummary:
                button("Create Summary", .keep, row, main: true).disabled(model.busyMessage != nil)
                button("Dismiss", .dismiss, row)
                button("Open", .open, row)
            }
        }
    }

    private func button(_ title: String, _ act: Act, _ row: InboxRow, main: Bool = false) -> some View {
        Button(title) { perform(act, row) }.buttonStyle(PillButtonStyle(kind: main ? .primary : .ghost))
    }

    // MARK: Keys

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        if press.key == .upArrow { move(-1); return .handled }
        if press.key == .downArrow { move(1); return .handled }
        let letter = press.key == .return ? "a" : press.key == .delete ? "d" : press.characters.lowercased()
        if letter == "k" { move(-1); return .handled }
        if letter == "j" || letter == "s" { move(1); return .handled }
        // Held down, a letter only moves: one press, one decision.
        guard press.phase == .down else { return .handled }
        if letter == "z" { undoLast(); return .handled }
        let acts: [String: Act] = ["a": .keep, "d": .dismiss, "x": .done, "m": .mine, "p": .project, "o": .open]
        guard let act = acts[letter] else { return .ignored }
        guard let row = rows.first(where: { $0.id == selected }) else {
            selected = rows.first?.id
            return .handled
        }
        perform(act, row)
        return .handled
    }

    private func move(_ step: Int) {
        let rows = self.rows
        guard !rows.isEmpty else { return }
        guard let i = rows.firstIndex(where: { $0.id == selected }) else {
            selected = rows.first?.id
            return
        }
        selected = rows[min(max(i + step, 0), rows.count - 1)].id
    }

    /// Selects the row after *row*, which is about to leave the list.
    private func advance(from row: InboxRow) {
        let rows = self.rows
        guard let i = rows.firstIndex(where: { $0.id == row.id }) else { return }
        selected = i + 1 < rows.count ? rows[i + 1].id : i > 0 ? rows[i - 1].id : nil
    }

    // MARK: Deciding

    private func perform(_ act: Act, _ row: InboxRow) {
        switch (row, act) {
        case (.done(let entry, _), .done), (.done(let entry, _), .keep), (.item(let entry), .done):
            decide(row, "Done", entry) { model.setDone(entry, true) }
        case (.done(let entry, _), .dismiss):
            advance(from: row)
            model.rejectSuggestion(entry)
        case (.done(_, let suggestion), .open):
            model.openSuggestionSource(suggestion)
        case (.item(let entry), .keep):
            decide(row, "Keep", entry) { model.keep(entry) }
        case (.item(let entry), .dismiss):
            decide(row, "Not a Commitment", entry) { model.dismissItem(entry) }
        case (.item(let entry), .mine):
            decide(row, "Mine", entry) {
                // Already yours: the same as Keep.
                if model.owed(entry) == .mine { model.keep(entry) } else { model.setOwner(entry, model.myName) }
            }
        case (.item, .project), (.email, .project), (.email, .keep):
            choosing = row
        case (.item(let entry), .open):
            model.openSource(entry)
        case (.email(let email), .dismiss):
            advance(from: row)
            model.skipUnsorted(email)
        case (.email(let email), .open):
            NSWorkspace.shared.open(URL(fileURLWithPath: email.path))
        case (.split(let first, let second), .keep):
            model.merge(first, second)
        case (.split(_, let second), .dismiss):
            advance(from: row)
            model.dismissReview([second])
        case (.voices(let meeting), .keep):
            model.nameSpeakers(meetingID: meeting.id)
        case (.noSummary(let meeting), .keep):
            guard let transcript = MeetingFiles.transcript(meeting.folder) else { return }
            model.run(["summarize", transcript.path], message: "Summarizing \(meeting.title)…")
        case (.voices(let meeting), .dismiss), (.noSummary(let meeting), .dismiss):
            advance(from: row)
            model.dismissReview([meeting])
        case (.voices(let meeting), .open), (.noSummary(let meeting), .open), (.split(let meeting, _), .open):
            model.selection = meeting.id
            model.tab = .summary
        default:
            NSSound.beep()
        }
    }

    /// Does it, moves on, and remembers how the item was for Undo.
    private func decide(_ row: InboxRow, _ label: String, _ entry: ActionEntry, _ change: () -> Void) {
        advance(from: row)
        change()
        undo.append(UndoStep(label: label, row: row.id) { model.restore(entry) })
        if undo.count > 50 { undo.removeFirst() }
    }

    private func undoLast() {
        guard let last = undo.popLast() else { NSSound.beep(); return }
        last.action()
        selected = last.row
    }

    private func assign(_ row: InboxRow, _ project: String) {
        if !project.isEmpty, !model.knownProjects.contains(project) {
            ProjectsFile.save(ProjectsFile.load() + [ProjectRule(name: project, keywords: "")])
        }
        switch row {
        case .item(let entry):
            decide(row, "Project", entry) { model.setItemProject(entry, project) }
        case .email(let email):
            advance(from: row)
            model.fileUnsorted(email, project: project)
        default:
            break
        }
    }

    private func projectTitle(_ row: InboxRow) -> String {
        if case .email = row { return "File this email under" }
        return "Move this item to"
    }

    private func keepAll(_ rows: [InboxRow]) {
        for case .item(let entry) in rows { model.keep(entry) }
        selected = self.rows.first?.id
    }

    private func skipAll(_ rows: [InboxRow]) {
        model.skipUnsorted(rows.compactMap { row -> InboxEmail? in
            if case .email(let email) = row { return email }
            return nil
        })
        selected = self.rows.first?.id
    }

    private func dismissAll(_ rows: [InboxRow]) {
        model.dismissReview(rows.compactMap { row -> MeetingItem? in
            switch row {
            case .voices(let meeting), .noSummary(let meeting), .split(_, let meeting): return meeting
            default: return nil
            }
        })
        selected = self.rows.first?.id
    }
}

/// Type a few letters, Return: the project. A name that doesn't exist yet makes a new one.
struct ProjectChooser: View {
    let title: String
    let projects: [String]
    let choose: (String) -> Void
    let cancel: () -> Void
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var typed: String { query.trimmingCharacters(in: .whitespaces) }

    private var matches: [String] {
        guard !typed.isEmpty else { return projects }
        let found = projects.filter { $0.localizedCaseInsensitiveContains(typed) }
        // Names that start with it first ("te" → Tela before Latex).
        let key = typed.lowercased()
        return found.filter { $0.lowercased().hasPrefix(key) } + found.filter { !$0.lowercased().hasPrefix(key) }
    }

    var body: some View {
        let matches = self.matches
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.ui(.headline))
            TextField("Project", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { pick() }
                .onChange(of: query) { _, _ in highlighted = 0 }
                .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(matches.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(matches.enumerated()), id: \.element) { i, name in
                        Button { choose(name) } label: {
                            Text(name)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 6)
                                    .fill(i == highlighted ? Theme.accentSoft : Color.clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if matches.isEmpty && !typed.isEmpty {
                        Button("New project “\(typed)”") { choose(typed) }.buttonStyle(.link).padding(8)
                    }
                }
            }
            .frame(height: 220)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Choose") { pick() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(matches.isEmpty && typed.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 340)
        .onAppear { focused = true }
    }

    private func pick() {
        let matches = self.matches
        if matches.indices.contains(highlighted) { choose(matches[highlighted]) }
        else if !typed.isEmpty { choose(typed) }
    }
}
