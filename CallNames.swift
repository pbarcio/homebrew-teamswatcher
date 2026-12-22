import SwiftUI

/// A call that got the name of one of Teams' background windows ("Teams NRC"), with the calendar
/// meetings it could be.
struct CallNameRow: Identifiable {
    let id: String  // the folder's path
    let title: String
    /// What Review Older Meetings added: "Label printing fix" in "Teams NRC · Label printing fix". Kept.
    let topic: String?
    let started: Date
    let options: [CalendarMeeting]
    var choice: String
    var on: Bool
    /// Why it isn't ticked, for the ones to look at.
    let doubt: String?

    var event: CalendarMeeting? { options.first { $0.id == choice } }
    var newTitle: String { [event?.title, topic].compactMap { $0 }.joined(separator: " · ") }
}

final class CallNamesModel: ObservableObject {
    @Published var rows: [CallNameRow] = []
    /// Calls with nothing in the calendar around them; they keep their name.
    @Published var unmatched = 0
    @Published var loading = true
    @Published var working = false
    @Published var message: String?
    /// The folders as they are now with the names they had, for Undo.
    @Published var undo: [(folder: String, title: String)] = []

    var ownscribePath = ""
    var busy: () -> Bool = { false }
    /// Called with each renamed folder's old and new path.
    var renamed: (([String: String]) -> Void)?

    static let wrongName = "teams nrc"

    var chosen: [CallNameRow] { rows.filter(\.on) }

    func load(root: URL, calendar: CalendarLink) {
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let calls = LibraryModel.scan(root).compactMap { meeting -> (MeetingItem, String?)? in
                let parts = meeting.title.components(separatedBy: " · ")
                guard parts[0].lowercased() == Self.wrongName else { return nil }
                return (meeting, parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil)
            }
            var rows: [CallNameRow] = []
            for (meeting, topic) in calls {
                let options = calendar.candidates(at: meeting.started).filter { $0.title.lowercased() != Self.wrongName }
                guard let first = options.first else { continue }
                let doubt = Self.doubt(first, others: options.dropFirst().filter(\.isOnline).count, started: meeting.started)
                rows.append(CallNameRow(id: meeting.id, title: meeting.title, topic: topic, started: meeting.started,
                                        options: options, choice: first.id, on: doubt == nil, doubt: doubt))
            }
            let found = rows
            DispatchQueue.main.async {
                self.rows = found
                self.unmatched = calls.count - found.count
                self.loading = false
            }
        }
    }

    /// nil when the call is clearly that meeting: online, the only one then, and joined around its start.
    private static func doubt(_ event: CalendarMeeting, others: Int, started: Date) -> String? {
        if !event.isOnline { return "No online link in the calendar" }
        if others > 0 { return "\(others + 1) online meetings then" }
        let late = Int(started.timeIntervalSince(event.start) / 60)
        if late > 15 { return "Started \(late) min into the meeting" }
        if late < -5 { return "Started \(-late) min before the meeting" }
        return nil
    }

    func apply() {
        let picked = chosen
        run(picked.map { ($0.id, $0.newTitle) }) { moved in
            let titles = Dictionary(picked.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
            self.undo = moved.compactMap { old, new in titles[old].map { (folder: new, title: $0) } }
            self.rows.removeAll { moved[$0.id] != nil }
        }
    }

    func undoAll(then done: @escaping () -> Void) {
        run(undo.map { ($0.folder, $0.title) }) { moved in
            self.undo.removeAll { moved[$0.folder] != nil }
            done()
        }
    }

    private func run(_ pairs: [(String, String)], done: @escaping ([String: String]) -> Void) {
        guard !pairs.isEmpty, !working else { return }
        guard !busy() else {
            message = "Wait until the current call or review of older meetings is finished, then try again."
            return
        }
        working = true
        message = nil
        OwnscribeJSON.run(ownscribePath, ["rename-many", "--json", "--"] + pairs.flatMap { [$0.0, $0.1] }) { data in
            self.working = false
            guard let results = OwnscribeJSON.decode([Renamed].self, data) else {
                self.message = "Couldn't rename them. Update ownscribe with ./install.sh --upgrade."
                return
            }
            let good = results.filter { $0.error == nil }
            let failed = results.count - good.count
            self.message = "Renamed \(good.count) call\(good.count == 1 ? "" : "s")."
                + (failed > 0 ? " \(failed) couldn't be renamed." : "")
            for row in results { if let error = row.error { log("Couldn't rename \(row.was): \(error)") } }
            let moved = Dictionary(good.map { ($0.was, $0.folder) }, uniquingKeysWith: { a, _ in a })
            done(moved)
            self.renamed?(moved)
        }
    }

    private struct Renamed: Decodable {
        let folder: String
        let was: String
        let error: String?
    }
}

/// Settings › Notes › Name Calls from the Calendar: every change listed before anything is renamed.
struct CallNamesView: View {
    @ObservedObject var model: CallNamesModel
    var reload: () -> Void
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Name calls from the calendar").font(.ui(.title2).weight(.bold))
                Text("“Teams NRC” is the name of a Teams window. These calls get the name of the calendar meeting they "
                     + "match. Untick any that are wrong; nothing changes until you choose Rename.")
                    .font(.ui(.callout)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(minWidth: 640, idealWidth: 720, minHeight: 420, idealHeight: 620)
        .background(Theme.bg)
    }

    @ViewBuilder private var content: some View {
        if model.loading {
            ProgressView("Checking your calendar…")
        } else if model.rows.isEmpty {
            Text(model.unmatched > 0 ? "No more matches in your calendar." : "No calls are named “Teams NRC”.")
                .foregroundColor(.secondary)
        } else {
            List {
                ForEach($model.rows) { $row in
                    CallNameLine(row: $row)
                }
            }
            .listStyle(.inset)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let message = model.message { Text(message).font(.ui(.callout)) }
                if model.unmatched > 0 {
                    Text("\(model.unmatched) with nothing in the calendar at that time keep their name.")
                        .font(.ui(.caption)).foregroundColor(.secondary)
                }
            }
            Spacer()
            if model.working { ProgressView().controlSize(.small) }
            if !model.undo.isEmpty {
                Button("Undo") { model.undoAll(then: reload) }.disabled(model.working)
            }
            Button("Close", action: close).keyboardShortcut(.cancelAction)
            Button("Rename \(model.chosen.count)") { model.apply() }
                .keyboardShortcut(.defaultAction)
                .disabled(model.working || model.chosen.isEmpty)
        }
    }
}

private struct CallNameLine: View {
    @Binding var row: CallNameRow

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("Rename", isOn: $row.on).labelsHidden().toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.newTitle).fontWeight(.medium)
                Text("\(row.started.formatted(date: .abbreviated, time: .shortened)) · now “\(row.title)”")
                    .font(.ui(.caption)).foregroundColor(.secondary)
                if let doubt = row.doubt {
                    Label(doubt, systemImage: "questionmark.circle")
                        .font(.ui(.caption)).foregroundColor(Theme.warnText)
                }
            }
            Spacer(minLength: 8)
            if row.options.count > 1 {
                Picker("Meeting", selection: $row.choice) {
                    ForEach(row.options) { event in
                        Text("\(event.start.formatted(date: .omitted, time: .shortened)) \(event.title)").tag(event.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
                .onChange(of: row.choice) { row.on = true }
            }
        }
        .padding(.vertical, 4)
    }
}
