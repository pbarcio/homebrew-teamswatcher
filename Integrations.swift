import AppKit
import EventKit
import SwiftUI
import UniformTypeIdentifiers

// The calendar (meeting names and who was invited), Apple Reminders (action items),
// exports (copy, PDF, Word) and the project list. All of it stays on this Mac: the
// calendar is read through macOS, which already has your Outlook and Teams meetings when
// your work account is added in Calendar or Internet Accounts.

// MARK: - Calendar

struct CalendarMeeting: Identifiable, Hashable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let attendees: [String]
    let location: String
    let isOnline: Bool
    /// The event's description: the agenda, or the Outlook invite's text.
    var notes: String = ""
}

final class CalendarLink {
    private let store = EKEventStore()
    private(set) var calendarAllowed = false
    private(set) var remindersAllowed = false

    static var calendarStatus: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    /// Asks macOS for calendar access (once; macOS remembers the answer).
    func requestCalendar(done: @escaping (Bool) -> Void = { _ in }) {
        if Self.calendarStatus == .fullAccess {
            calendarAllowed = true
            done(true)
            return
        }
        store.requestFullAccessToEvents { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.calendarAllowed = granted
                done(granted)
            }
        }
    }

    func requestReminders(done: @escaping (Bool) -> Void) {
        if EKEventStore.authorizationStatus(for: .reminder) == .fullAccess {
            remindersAllowed = true
            done(true)
            return
        }
        store.requestFullAccessToReminders { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.remindersAllowed = granted
                done(granted)
            }
        }
    }

    /// Timed meetings (not all-day events) between *from* and *to*, by start time.
    func meetings(from: Date, to: Date) -> [CalendarMeeting] {
        guard calendarAllowed || Self.calendarStatus == .fullAccess else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.status != .canceled && !Self.declined($0) }
            .sorted { $0.startDate < $1.startDate }
            .map(Self.make)
    }

    func meetings(on day: Date) -> [CalendarMeeting] {
        let start = Calendar.current.startOfDay(for: day)
        return meetings(from: start, to: start.addingTimeInterval(86400))
    }

    /// The meetings a call starting at *date* could be, likeliest first: under way (or over by less
    /// than 10 minutes) or starting within 15 minutes. Online meetings (with a Teams, Zoom or Meet
    /// link) come first, then the closest start.
    func candidates(at date: Date) -> [CalendarMeeting] {
        meetings(from: date.addingTimeInterval(-6 * 3600), to: date.addingTimeInterval(15 * 60))
            .filter { $0.start.addingTimeInterval(-15 * 60) <= date && date <= $0.end.addingTimeInterval(10 * 60) }
            .sorted { a, b in
                if a.isOnline != b.isOnline { return a.isOnline }
                return abs(a.start.timeIntervalSince(date)) < abs(b.start.timeIntervalSince(date))
            }
    }

    private static func declined(_ event: EKEvent) -> Bool {
        event.attendees?.first(where: { $0.isCurrentUser })?.participantStatus == .declined
    }

    private static func make(_ event: EKEvent) -> CalendarMeeting {
        let people = (event.attendees ?? [])
            .filter { !$0.isCurrentUser && $0.participantType != .room && $0.participantType != .resource }
            .compactMap(personName)
        let organizer = event.organizer.flatMap { $0.isCurrentUser ? nil : personName($0) }
        let attendees = ([organizer].compactMap { $0 } + people).reduce(into: [String]()) { list, name in
            if !list.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { list.append(name) }
        }
        let text = [event.location, event.notes, event.url?.absoluteString].compactMap { $0 }.joined(separator: " ").lowercased()
        let online = ["teams.microsoft.com", "zoom.us", "meet.google.com", "webex.com", "teams.live.com"]
            .contains { text.contains($0) }
        return CalendarMeeting(id: "\(event.calendarItemIdentifier)|\(event.startDate.timeIntervalSince1970)",
                               title: event.title ?? "Meeting", start: event.startDate, end: event.endDate,
                               attendees: attendees, location: event.location ?? "", isOnline: online,
                               notes: Self.inviteText(event.notes ?? ""))
    }

    /// The invite's own words: without the Teams or Zoom join block that Outlook adds at the end.
    static func inviteText(_ notes: String) -> String {
        var lines: [String] = []
        for line in notes.components(separatedBy: .newlines) {
            let lower = line.lowercased()
            if lower.contains("microsoft teams meeting") || lower.contains("join zoom meeting")
                || lower.contains("join the meeting now") || lower.hasPrefix("_____") { break }
            lines.append(line)
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "Sarah Lee", or "sarah.lee" from sarah.lee@example.com when there's no name.
    private static func personName(_ participant: EKParticipant) -> String? {
        if let name = participant.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty, !name.contains("@") {
            return name
        }
        let address = participant.url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
        guard let local = address.split(separator: "@").first, !local.isEmpty else { return nil }
        return local.split(whereSeparator: { $0 == "." || $0 == "_" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    // MARK: Reminders

    /// Adds action items to Reminders (the default list), with the meeting in the notes.
    /// Returns how many were added.
    @discardableResult
    func addReminders(_ items: [ActionEntry]) -> Int {
        guard let list = store.defaultCalendarForNewReminders() else { return 0 }
        var added: [ActionEntry] = []
        for item in items {
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = list
            reminder.title = item.text
            var notes = item.isTyped ? "Added in TeamsWatcher, \(Self.day.string(from: item.started))"
                : item.isEmail ? "From the email “\(item.meetingTitle)” (\(item.sender ?? "")), \(Self.day.string(from: item.started))"
                : "From “\(item.meetingTitle)”, \(Self.day.string(from: item.started))"
            if let owner = item.owner { notes += "\nOwner: \(owner)" }
            if let due = item.due { notes += "\nDue: \(due)" }
            reminder.notes = notes
            if let dueDate = item.dueDate, let date = Self.isoDay.date(from: dueDate) {
                reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: date)
            }
            if (try? store.save(reminder, commit: false)) != nil { added.append(item) }
        }
        do {
            try store.commit()
        } catch {
            log("Couldn't add to Reminders: \(error.localizedDescription)")
            store.reset()
            return 0
        }
        added.forEach(RemindersAdded.mark)  // only once they're really there, so they can be tried again
        return added.count
    }

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        return f
    }()

    private static let isoDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

/// Which action items were sent to Reminders already, so they aren't added twice.
enum RemindersAdded {
    private static let key = "actionItemsInReminders"

    static func contains(_ item: ActionEntry) -> Bool {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id(item))
    }

    static func mark(_ item: ActionEntry) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        list.append(id(item))
        UserDefaults.standard.set(Array(list.suffix(2000)), forKey: key)
    }

    private static func id(_ item: ActionEntry) -> String { "\(item.meetingID)|\(item.id)" }
}

// MARK: - Today

/// The Today page: works without the calendar. What you owe today and overdue, new items from
/// the last day's calls to sort, what others owe you that has gone quiet, then today's and the
/// last day's meetings with their summaries. With the calendar on, today's calendar comes first.
// MARK: - Exports

enum MeetingExport {
    /// The meeting as one document: title, date, summary, action items and chapters.
    static func document(meeting: MeetingItem, summary: String?, actions: [ActionEntry],
                         chapters: [ChapterItem]) -> NSAttributedString {
        let doc = NSMutableAttributedString()
        doc.append(NSAttributedString(string: meeting.title + "\n", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.black]))
        let when = meeting.started.formatted(date: .complete, time: .shortened)
        doc.append(NSAttributedString(string: when + "\n\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.darkGray]))
        if let summary {
            doc.append(DocumentBuilder.summary(summary.replacingOccurrences(of: "# Meeting Summary", with: "")))
        }
        if !actions.isEmpty, !(summary ?? "").lowercased().contains("## action items") {
            doc.append(DocumentBuilder.summary("## Action Items\n" + actions.map { "- " + line($0) }.joined(separator: "\n")))
        }
        doc.append(DocumentBuilder.chapters(chapters))
        return printable(doc)
    }

    /// Black text on white, without the app's in-window links, for files and other apps.
    static func printable(_ text: NSAttributedString) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: copy.length)
        copy.removeAttribute(.link, range: whole)
        copy.removeAttribute(.backgroundColor, range: whole)
        copy.enumerateAttribute(.foregroundColor, in: whole) { value, range, _ in
            let color = value as? NSColor
            let secondary = color == .secondaryLabelColor || color == .tertiaryLabelColor
            copy.addAttribute(.foregroundColor, value: secondary ? NSColor.darkGray : NSColor.black, range: range)
        }
        return copy
    }

    static func line(_ item: ActionEntry) -> String {
        var text = item.text
        let extra = [item.owner, (item.dueDate ?? item.due).map { DueText.day($0) }].compactMap { $0 }
        if !extra.isEmpty { text += " (" + extra.joined(separator: ", ") + ")" }
        return text
    }

    /// Plain text for a chat: Teams, Slack or an email. Headings in bold (**…**), bullets as •.
    static func chatText(meeting: MeetingItem, summary: String?, actions: [ActionEntry]) -> String {
        var lines = ["**\(meeting.title)** · \(meeting.started.formatted(date: .abbreviated, time: .shortened))", ""]
        for raw in (summary ?? "").replacingOccurrences(of: "# Meeting Summary", with: "").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                if lines.last != "" { lines.append("") }
                lines.append("**" + line.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) + "**")
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                lines.append("• " + line.dropFirst(2))
            } else {
                lines.append(line)
            }
        }
        let open = actions.filter { !$0.done }
        if !open.isEmpty, !(summary ?? "").lowercased().contains("## action items") {
            lines += ["", "**Action items**"] + open.map { "• " + line($0) }
        }
        var text = lines.joined(separator: "\n")
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Copies the meeting as formatted text (for Teams, Outlook, Word) and plain text (for Slack).
    static func copy(meeting: MeetingItem, summary: String?, actions: [ActionEntry], chapters: [ChapterItem]) {
        let rich = document(meeting: meeting, summary: summary, actions: actions.filter { !$0.done }, chapters: [])
        let board = NSPasteboard.general
        board.clearContents()
        if let rtf = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]) {
            board.setData(rtf, forType: .rtf)
        }
        board.setString(chatText(meeting: meeting, summary: summary, actions: actions), forType: .string)
    }

    /// Asks where to save, then writes the meeting as a PDF or a Word document.
    static func save(_ kind: UTType, meeting: MeetingItem, summary: String?, actions: [ActionEntry],
                     chapters: [ChapterItem]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [kind]
        let safe = meeting.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let day = meeting.started.formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = "\(day) \(safe).\(kind == .pdf ? "pdf" : "docx")"
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let doc = document(meeting: meeting, summary: summary, actions: actions, chapters: chapters)
        let ok = kind == .pdf ? writePDF(doc, to: url) : writeWord(doc, to: url)
        if ok {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            tellFailed("Couldn't save the file", "Check that there's space on the disk and that you can save in "
                + "“\(url.deletingLastPathComponent().lastPathComponent)”, then try again.")
        }
    }

    static func writeWord(_ doc: NSAttributedString, to url: URL) -> Bool {
        guard let data = try? doc.data(from: NSRange(location: 0, length: doc.length),
                                       documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        else { return false }
        return SafeFile.write(data, to: url)
    }

    /// A4 or Letter (from the Mac's settings), with margins, paginated.
    static func writePDF(_ doc: NSAttributedString, to url: URL) -> Bool {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.jobDisposition = .save
        info.dictionary().setObject(url, forKey: NSPrintInfo.AttributeKey.jobSavingURL.rawValue as NSString)
        let operation = printing(doc, info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        return operation.run() && FileManager.default.fileExists(atPath: url.path)
    }

    /// The Print window for a meeting.
    static func printOut(meeting: MeetingItem, summary: String?, actions: [ActionEntry], chapters: [ChapterItem]) {
        let doc = document(meeting: meeting, summary: summary, actions: actions, chapters: chapters)
        let operation = printing(doc, NSPrintInfo.shared.copy() as! NSPrintInfo)
        operation.jobTitle = meeting.title
        operation.run()
    }

    private static func printing(_ doc: NSAttributedString, _ info: NSPrintInfo) -> NSPrintOperation {
        info.topMargin = 54
        info.bottomMargin = 54
        info.leftMargin = 54
        info.rightMargin = 54
        info.isVerticallyCentered = false
        info.isHorizontallyCentered = false
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        view.appearance = NSAppearance(named: .aqua)
        view.backgroundColor = .white
        view.textStorage?.setAttributedString(doc)
        view.sizeToFit()
        return NSPrintOperation(view: view, printInfo: info)
    }
}

/// Says what went wrong and what to do about it.
func tellFailed(_ title: String, _ message: String) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = message
    NSApp.activate()
    alert.runModal()
}

/// Copy, PDF, Word and Reminders, for a meeting's page.
struct ShareMenu: View {
    @ObservedObject var model: LibraryModel
    let meeting: MeetingItem
    let summary: String?
    let chapters: [ChapterItem]
    @State private var copied = false

    var actions: [ActionEntry] { model.actions(of: meeting.id) }

    var body: some View {
        Menu {
            Button("Copy Summary (for Teams, Slack or email)") {
                MeetingExport.copy(meeting: meeting, summary: summary, actions: actions, chapters: chapters)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
            }
            .disabled(summary == nil && actions.isEmpty)
            Divider()
            Button("Save as PDF…") {
                MeetingExport.save(.pdf, meeting: meeting, summary: summary, actions: actions, chapters: chapters)
            }
            Button("Save as Word Document…") {
                MeetingExport.save(UTType("org.openxmlformats.wordprocessingml.document") ?? .rtf,
                                   meeting: meeting, summary: summary, actions: actions, chapters: chapters)
            }
            Divider()
            let open = actions.filter { !$0.done && !RemindersAdded.contains($0) }
            Button(open.isEmpty ? "Action Items Are in Reminders" : "Add \(open.count) Action Item\(open.count == 1 ? "" : "s") to Reminders") {
                model.addToReminders(open)
            }
            .disabled(open.isEmpty)
        } label: {
            Image(systemName: copied ? "checkmark" : "square.and.arrow.up")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Copy or save this meeting, or send its action items to Reminders")
    }
}

// MARK: - Projects

struct ProjectRule: Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// Comma-separated, as typed in Settings.
    var keywords: String
}

/// ~/.config/ownscribe/projects.json, shared with ownscribe (projects.py).
enum ProjectsFile {
    static var url: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/ownscribe/projects.json")
    }

    static func load() -> [ProjectRule] {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["projects"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            return ProjectRule(name: name, keywords: ((item["keywords"] as? [String]) ?? []).joined(separator: ", "))
        }
    }

    static func save(_ rules: [ProjectRule]) {
        let list: [[String: Any]] = rules.compactMap { rule in
            let name = rule.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            let words = rule.keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return ["name": name, "keywords": words]
        }
        guard var file = SafeFile.object(url) else { return }  // can't be opened: leave it as it is
        file["projects"] = list
        guard let data = try? JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        SafeFile.write(data, to: url)
    }

    static var names: [String] { load().map(\.name) }
}

/// "Project: Northwind ▾" on a meeting's page.
struct ProjectPicker: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    let meeting: MeetingItem

    var body: some View {
        let entry = model.entry(meeting.id)
        let current = entry?.project ?? ""
        Menu {
            ForEach(model.knownProjects, id: \.self) { name in
                Button {
                    model.setProject(meeting, name)
                } label: {
                    if name == current { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            Button("New Project…") {
                if let name = askName() { model.setProject(meeting, name) }
            }
            Divider()
            Button("No Project") { model.setProject(meeting, "") }
            Button("Automatic (from the name)") { model.setProject(meeting, nil) }
                .disabled(entry?.manual_project == nil)
        } label: {
            Label(current.isEmpty ? "No project" : current, systemImage: "folder")
                .font(.ui(.caption))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(model.busyMessage != nil)
        .help(entry?.manual_project == nil && !current.isEmpty
              ? "Worked out from the meeting's name. Choose to change it."
              : "Put this meeting under a project.")
    }

    private func askName() -> String? {
        let alert = NSAlert()
        alert.messageText = "New Project"
        alert.informativeText = "A client, team or piece of work. Meetings with the same name go under it too."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
