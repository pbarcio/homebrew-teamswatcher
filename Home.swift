// Home: what needs you now. Your day on the left (what's next in the calendar, with what happened
// last time, and the calls you've had), what to do on the right (due, new to sort, looks done,
// gone quiet), and only the projects with something going on. Facts only: nothing is judged or
// closed for you.

import AppKit
import SwiftUI

struct HomeView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var insights: InsightsModel
    @State private var calendarMeetings: [CalendarMeeting] = []
    @State private var allowed = CalendarLink.calendarStatus == .fullAccess
    @State private var gists: [String: String] = [:]
    @State private var adding = false

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEE MMM d")
        return f
    }()

    private var calendar: Calendar { .current }
    private var todayString: String { DigestModel.dayString(Date()) }
    private var today: [MeetingItem] {
        model.meetings.filter { calendar.isDateInToday($0.started) }.sorted { $0.started < $1.started }
    }

    /// The meetings of the most recent day before today that has any.
    private var lastDay: (Date, [MeetingItem])? {
        guard let latest = model.meetings.first(where: { !calendar.isDateInToday($0.started) && $0.started < Date() })
        else { return nil }
        let day = calendar.startOfDay(for: latest.started)
        let meetings = model.meetings.filter { calendar.isDate($0.started, inSameDayAs: day) }
        return (day, meetings.sorted { $0.started < $1.started })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { geo in
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                    header
                    hero(wide: geo.size.width >= 940)
                    Group {
                        if geo.size.width >= 940 {
                            VStack(alignment: .leading, spacing: 26) {
                                HStack(alignment: .top, spacing: 32) {
                                    dayColumn.frame(maxWidth: .infinity, alignment: .topLeading)
                                    todoColumn.frame(maxWidth: .infinity, alignment: .topLeading)
                                }
                                projectsStrip
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 26) {
                                dayColumn
                                todoColumn
                                projectsStrip
                            }
                        }
                    }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(Theme.bg)
        .onAppear {
            load()
            ProjectStatusStore.shared.reload()
            PlanStore.shared.root = model.rootPath
            PlanStore.shared.reload()
        }
        .onChange(of: model.revision) { _, _ in load() }
        .onChange(of: model.meetings.count) { _, _ in load() }
        .sheet(isPresented: $adding) {
            QuickAddForm(projects: model.knownProjects, myName: model.myName,
                         save: { text, owner, project, due in
                             model.addTyped(text: text, owner: owner, project: project, dueDate: due)
                             adding = false
                         },
                         cancel: { adding = false })
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Date().formatted(.dateTime.weekday(.wide).month(.wide).day()).uppercased())
                    .font(.ui(.caption).weight(.bold)).tracking(1.2).foregroundColor(Theme.accentText)
                Text(Self.greeting).font(.custom(Theme.fontFamily, size: 30 * Theme.scale).weight(.heavy)).tracking(-0.8)
                    .foregroundColor(Theme.text)
            }
            Spacer()
            countChip("You owe", model.openIOweCount) { model.selection = LibraryModel.actionsID }
            countChip("Waiting on", model.openWaitingCount) { model.selection = LibraryModel.waitingID }
            if model.toReview.count > 0 {
                countChip("To review", model.toReview.count) { model.selection = LibraryModel.reviewID }
            }
            Button {
                MarkdownExport.run(model)
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.pill)
            .help("Export: write a Markdown file per project into a folder you choose")
            Button {
                adding = true
            } label: {
                Label("Add", systemImage: "plus")
            }
            .buttonStyle(.pillPrimary)
            .help("Add a commitment (⌃⌥T from any app)")
        }
    }

    private static var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        return hour < 12 ? "Good morning" : (hour < 18 ? "Good afternoon" : "Good evening")
    }

    /// "You owe  12" as a Stories chip: a pill with the count in a bubble.
    private func countChip(_ title: String, _ count: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).foregroundColor(Theme.muted)
                Text("\(count)").monospacedDigit().foregroundColor(Theme.text)
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Capsule().fill(Theme.panel2))
            }
            .font(.ui(.callout).weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(Theme.panel))
            .overlay(Capsule().strokeBorder(Theme.line))
        }
        .buttonStyle(.plain)
    }

    // MARK: Hero: the next meeting, or the latest call

    @ViewBuilder private func hero(wide: Bool) -> some View {
        let now = Date()
        let upcoming = allowed ? calendarMeetings.filter { $0.end > now } : []
        if let next = upcoming.first {
            heroLayout(wide: wide, label: next.start <= now ? "Happening now" : "Up next · in " + Self.until(next.start),
                       side: Array(upcoming.dropFirst().prefix(3))) {
                Text(next.title).font(.custom(Theme.fontFamily, size: 30 * Theme.scale).weight(.heavy)).tracking(-0.8)
                    .foregroundColor(Theme.text).lineLimit(2)
                Text("\(Self.time.string(from: next.start)) – \(Self.time.string(from: next.end))"
                     + (next.attendees.isEmpty ? "" : " · with " + next.attendees.prefix(4).joined(separator: ", ")
                        + (next.attendees.count > 4 ? " +\(next.attendees.count - 4)" : "")))
                    .font(.ui(.body)).foregroundColor(Theme.muted).lineLimit(2)
                BriefCard(ownscribePath: model.ownscribePath, title: next.title, before: next.start,
                          startExpanded: true) { folder, at in
                    if let at { model.show(meetingID: folder, at: at) } else { model.selection = folder }
                }
                if let recorded = recording(of: next) {
                    Button { model.selection = recorded.id; model.tab = .summary } label: {
                        Label("Open recording", systemImage: "waveform")
                    }
                    .buttonStyle(PillButtonStyle(kind: .primary, large: true))
                }
            }
        } else if let latest = (today.last ?? lastDay?.1.last) {
            heroLayout(wide: wide, label: calendar.isDateInToday(latest.started) ? "Latest call" : "Last call · "
                       + Self.day.string(from: latest.started), side: []) {
                Text(latest.title).font(.custom(Theme.fontFamily, size: 30 * Theme.scale).weight(.heavy)).tracking(-0.8)
                    .foregroundColor(Theme.text).lineLimit(2)
                if let gist = gists[latest.id], !gist.isEmpty {
                    Text(gist).font(.ui(.body)).foregroundColor(Theme.muted).lineLimit(3).textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    Button { model.selection = latest.id; model.tab = .summary } label: {
                        Label("Open", systemImage: "doc.text")
                    }
                    .buttonStyle(PillButtonStyle(kind: .primary, large: true))
                    if latest.hasSummary {
                        Button("Follow-up Email") { model.selection = latest.id; model.tab = .followup }
                            .buttonStyle(PillButtonStyle(kind: .ghost, large: true))
                    }
                    if latest.openActions > 0 {
                        Text("\(latest.openActions) open").pill(Theme.warnText)
                    }
                }
            }
        }
    }

    private func heroLayout<Content: View>(wide: Bool, label: String, side: [CalendarMeeting],
                                           @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 10) {
                Text(label.uppercased() + " ›").font(.ui(.caption).weight(.bold)).tracking(1.4)
                    .foregroundColor(Theme.accentText)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if wide && !side.isEmpty {
                Rectangle().fill(Theme.line).frame(width: 1)
                VStack(alignment: .leading, spacing: 14) {
                    Text("LATER TODAY").font(.ui(.caption).weight(.bold)).tracking(1.4).foregroundColor(Theme.muted)
                    ForEach(side) { meeting in
                        HStack(alignment: .top, spacing: 10) {
                            Text(Self.time.string(from: meeting.start)).monospacedDigit()
                                .font(.ui(.callout).weight(.semibold)).foregroundColor(Theme.accentText)
                                .frame(width: 64, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(meeting.title).font(.ui(.body).weight(.semibold)).lineLimit(2)
                                if !meeting.attendees.isEmpty {
                                    Text(meeting.attendees.prefix(3).joined(separator: ", "))
                                        .font(.ui(.caption)).foregroundColor(Theme.dim).lineLimit(1)
                                }
                            }
                        }
                    }
                }
                .frame(width: 280, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .heroCard()
    }

    // MARK: Your day

    private var dayColumn: some View {
        VStack(alignment: .leading, spacing: 24) {
            if model.calendar != nil { upNextSection }
            callsSection
        }
    }

    @ViewBuilder private var upNextSection: some View {
        let now = Date()
        let upcoming = Array(calendarMeetings.filter { $0.end > now }.dropFirst())
        let earlier = calendarMeetings.filter { $0.end <= now }
        section("Later today", "calendar") {
            if !allowed {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Allow calendar access to see your next meetings here, each with what was left open "
                         + "last time. Your work calendar needs to be in the Calendar app (System Settings › "
                         + "Internet Accounts).")
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Allow Calendar Access") {
                        model.calendar?.requestCalendar { granted in
                            allowed = granted
                            load()
                            if !granted {
                                NSWorkspace.shared.open(URL(string:
                                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                            }
                        }
                    }
                }
            } else if upcoming.isEmpty {
                Text(calendarMeetings.isEmpty ? "No meetings in your calendar today."
                                              : "Nothing after that in your calendar today.")
                    .foregroundColor(.secondary)
            } else {
                ForEach(upcoming) { meeting in
                    calendarRow(meeting, first: false)
                }
            }
            if allowed, !earlier.isEmpty {
                DisclosureGroup("Earlier today (\(earlier.count))") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(earlier) { meeting in
                            HStack(spacing: 10) {
                                Text(Self.time.string(from: meeting.start)).monospacedDigit()
                                    .foregroundColor(.secondary)
                                    .frame(width: 70, alignment: .leading)
                                Text(meeting.title).lineLimit(1)
                                Spacer()
                                if let recorded = recording(of: meeting) {
                                    Button("Open") { model.selection = recorded.id; model.tab = .summary }
                                        .buttonStyle(.link)
                                } else {
                                    Text("not recorded").font(.ui(.caption)).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.ui(.callout))
            }
        }
    }

    private func recording(of meeting: CalendarMeeting) -> MeetingItem? {
        model.meetings.first { $0.started >= meeting.start.addingTimeInterval(-15 * 60) && $0.started <= meeting.end }
    }

    private func calendarRow(_ meeting: CalendarMeeting, first: Bool) -> some View {
        let now = Date()
        let live = meeting.start <= now && now <= meeting.end
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(Self.time.string(from: meeting.start)) – \(Self.time.string(from: meeting.end))")
                    .monospacedDigit()
                    .frame(width: 120, alignment: .leading)
                Text(meeting.title).font(.ui(.headline)).lineLimit(2)
                if live {
                    Text("now").font(.ui(.caption).bold()).foregroundColor(.red)
                } else if first {
                    Text("in " + Self.until(meeting.start)).font(.ui(.caption)).foregroundColor(.secondary)
                }
                Spacer()
                if let recorded = recording(of: meeting) {
                    Button("Open recording") { model.selection = recorded.id; model.tab = .summary }
                        .buttonStyle(.link)
                }
            }
            if !meeting.attendees.isEmpty {
                Text("With " + meeting.attendees.prefix(6).joined(separator: ", ")
                     + (meeting.attendees.count > 6 ? " and \(meeting.attendees.count - 6) more" : ""))
                    .font(.ui(.callout))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .padding(.leading, 130)
            }
            BriefCard(ownscribePath: model.ownscribePath, title: meeting.title, before: meeting.start,
                      startExpanded: first || meeting.start.timeIntervalSince(now) < 2 * 3600) { folder, at in
                if let at { model.show(meetingID: folder, at: at) } else { model.selection = folder }
            }
            .padding(.leading, 130)
        }
        .padding(.bottom, 4)
    }

    /// "25 min", "2 h 10 min".
    static func until(_ date: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSinceNow / 60))
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// Today's calls (or the last day's, before any today): the gist and what to do next with each.
    @ViewBuilder private var callsSection: some View {
        if !today.isEmpty {
            section("Today's calls", "record.circle") {
                ForEach(today) { callRow($0) }
            }
        } else if let (day, meetings) = lastDay {
            section(calendar.isDateInYesterday(day) ? "Yesterday's calls" : "Last calls: " + Self.day.string(from: day),
                    "clock.arrow.circlepath") {
                ForEach(meetings) { callRow($0) }
            }
        } else if model.meetings.isEmpty {
            Text("Nothing recorded yet. Calls in Teams, Zoom or Webex are recorded and transcribed on their own.")
                .foregroundColor(.secondary)
        }
    }

    private func callRow(_ meeting: MeetingItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Self.time.string(from: meeting.started))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .frame(width: 70, alignment: .leading)
                Button(meeting.title) { model.selection = meeting.id; model.tab = .summary }
                    .buttonStyle(.link)
                    .font(.ui(.body).weight(.medium))
                    .lineLimit(1)
                if meeting.openActions > 0 {
                    Text("\(meeting.openActions) open").font(.ui(.caption)).foregroundColor(.orange)
                }
                Spacer()
            }
            Group {
                if let gist = gists[meeting.id], !gist.isEmpty {
                    Text(gist).foregroundColor(.secondary).textSelection(.enabled).lineLimit(4)
                } else if !meeting.hasSummary {
                    Text("No summary yet.").foregroundColor(.secondary).italic()
                }
            }
            .font(.ui(.callout))
            .padding(.leading, 80)
            HStack(spacing: 14) {
                if meeting.hasSummary {
                    Button("Follow-up Email") { model.selection = meeting.id; model.tab = .followup }
                }
                if meeting.unnamed > 0 {
                    Button(meeting.unnamed == 1 ? "Name 1 voice" : "Name \(meeting.unnamed) voices") {
                        model.selection = meeting.id
                        model.speakersSheet = meeting.id
                    }
                }
            }
            .buttonStyle(.link)
            .font(.ui(.caption))
            .padding(.leading, 80)
        }
    }

    // MARK: What needs you

    private var todoColumn: some View {
        VStack(alignment: .leading, spacing: 24) {
            dueSection
            sortSection
            looksDoneSection
            quietSection
        }
    }

    private func daysOld(_ entry: ActionEntry) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: entry.started),
                                to: calendar.startOfDay(for: Date())).day ?? 0
    }

    /// Overdue and due today; with nothing due, the newest things you owe without a date.
    @ViewBuilder private var dueSection: some View {
        let mine = model.iOwe.filter(model.isActive)
        let overdue = mine.filter { ($0.dueDate ?? "9999") < todayString }.sorted { ($0.dueDate ?? "") < ($1.dueDate ?? "") }
        let dueToday = mine.filter { $0.dueDate == todayString }
        if overdue.isEmpty && dueToday.isEmpty {
            let undated = mine.filter { $0.dueDate == nil }.sorted { $0.started > $1.started }
            section("Nothing due today", "hand.raised") {
                if undated.isEmpty {
                    Text(mine.isEmpty ? "You don't owe anything right now." : "Everything you owe has a later date.")
                        .foregroundColor(.secondary)
                } else {
                    Text("The newest things you owe without a date:").font(.ui(.caption)).foregroundColor(.secondary)
                    group(nil, Array(undated.prefix(5)), color: .secondary)
                }
            }
        } else {
            section("Due", "hand.raised") {
                if !overdue.isEmpty { group("Overdue", overdue, color: .red) }
                if !dueToday.isEmpty { group("Today", dueToday, color: .orange) }
            }
        }
    }

    /// New from the latest calls and from emails of the last two days: sort while they're fresh.
    @ViewBuilder private var sortSection: some View {
        let calls = Set((today + (lastDay?.1 ?? [])).map(\.id))
        let since = Date().addingTimeInterval(-2 * 86400)
        let fresh = model.actions.filter { entry in
            model.isActive(entry) && (calls.contains(entry.meetingID) || (entry.isEmail && entry.started >= since))
        }
        if !fresh.isEmpty {
            section("New from recent calls and emails (\(fresh.count))", "sparkles") {
                Text("Check the owner while it's fresh. Nothing here is closed for you.")
                    .font(.ui(.caption)).foregroundColor(.secondary)
                ForEach(fresh.prefix(12), id: \.self) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            CompactActionRow(model: model, entry: entry)
                            Spacer()
                            if model.owed(entry) != .mine {
                                Button("Mine") { model.setOwner(entry, model.myName) }
                                    .buttonStyle(.link)
                                    .help("Put your name on it")
                            }
                            Button("Not a commitment") { model.dismissItem(entry) }
                                .buttonStyle(.link)
                                .foregroundColor(.secondary)
                        }
                        source(entry)
                    }
                }
                if fresh.count > 12 {
                    Button("All in I Owe") { model.selection = LibraryModel.actionsID }.buttonStyle(.link)
                }
            }
        }
    }

    /// Open items a later meeting or email seems to settle: confirm or say no, one click each.
    @ViewBuilder private var looksDoneSection: some View {
        let pending = model.actions.compactMap { entry in model.suggestion(for: entry).map { (entry, $0) } }
        if !pending.isEmpty {
            section("Looks done? (\(pending.count))", "questionmark.circle") {
                ForEach(pending.prefix(8), id: \.0) { entry, suggestion in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.text).font(.ui(.body).weight(.medium))
                        LooksDoneRow(model: model, entry: entry, suggestion: suggestion)
                        DoneNoteView(model: model, entry: entry)
                    }
                }
            }
        }
    }

    /// What others owe you that has gone quiet for a week or more, oldest first, with a nudge.
    @ViewBuilder private var quietSection: some View {
        let quiet = model.waitingOn.filter { model.isActive($0) && daysOld($0) >= 7 }.sorted { $0.started < $1.started }
        if !quiet.isEmpty {
            section("Waiting a week or more (\(quiet.count))", "hourglass") {
                ForEach(quiet.prefix(6), id: \.self) { entry in
                    HStack(alignment: .firstTextBaseline) {
                        CompactActionRow(model: model, entry: entry)
                        Spacer()
                        Text("\(daysOld(entry)) days").font(.ui(.caption).monospacedDigit()).foregroundColor(.orange)
                        Button("Nudge…") { model.draftNudge(entry) }
                            .buttonStyle(.link)
                            .help("Write a short reminder to copy into Outlook or Teams")
                    }
                }
                if quiet.count > 6 {
                    Button("All \(quiet.count) in Waiting On") { model.selection = LibraryModel.waitingID }
                        .buttonStyle(.link)
                }
            }
        }
    }

    private func group(_ title: String?, _ items: [ActionEntry], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.ui(.caption).bold()).foregroundColor(color) }
            ForEach(items, id: \.self) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    CompactActionRow(model: model, entry: entry)
                    source(entry)
                }
            }
        }
    }

    @ViewBuilder private func source(_ entry: ActionEntry) -> some View {
        if entry.isTyped {
            Text("added by you · \(Self.day.string(from: entry.started))")
                .font(.ui(.caption))
                .foregroundColor(.secondary)
                .padding(.leading, 26)
        } else {
            Button("from " + model.sourceLabel(entry, format: Self.day)) { model.openSource(entry) }
                .buttonStyle(.link)
                .font(.ui(.caption))
                .padding(.leading, 26)
        }
    }

    // MARK: Projects with something going on

    private struct ActiveProject: Identifiable {
        let name: String
        var id: String { name }
        let owe: Int
        let overdue: Int
        let waiting: Int
        let lastMeeting: Date?
    }

    /// Projects with a meeting in the last two weeks, or something you owe that's due within a week.
    private var activeProjects: (active: [ActiveProject], quiet: Int) {
        let since = Date().addingTimeInterval(-14 * 86400)
        let soon = DigestModel.dayString(Date().addingTimeInterval(7 * 86400))
        var last: [String: Date] = [:]
        for entry in insights.entries {
            guard let name = entry.project, !name.isEmpty else { continue }
            if last[name].map({ entry.date > $0 }) ?? true { last[name] = entry.date }
        }
        let owe = model.iOwe.filter(model.isActive)
        let waiting = model.waitingOn.filter(model.isActive)
        var active: [ActiveProject] = []
        for name in model.knownProjects {
            let mine = owe.filter { model.projectOf($0) == name }
            let recent = last[name].map { $0 >= since } ?? false
            let dueSoon = mine.contains { ($0.dueDate ?? "9999") <= soon }
            guard recent || dueSoon else { continue }
            active.append(ActiveProject(name: name, owe: mine.count,
                                        overdue: mine.filter { ($0.dueDate ?? "9999") < todayString }.count,
                                        waiting: waiting.filter { model.projectOf($0) == name }.count,
                                        lastMeeting: last[name]))
        }
        active.sort { ($0.lastMeeting ?? .distantPast) > ($1.lastMeeting ?? .distantPast) }
        return (active, model.knownProjects.count - active.count)
    }

    @ViewBuilder private var projectsStrip: some View {
        let (active, quiet) = activeProjects
        if !model.knownProjects.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Active projects", count: active.isEmpty ? nil : active.count) {
                    model.selection = LibraryModel.projectID
                }
                if active.isEmpty {
                    Text("No project has had a meeting in the last two weeks.").foregroundColor(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], alignment: .leading,
                              spacing: 12) {
                        ForEach(active) { projectCard($0) }
                    }
                }
                if quiet > 0 {
                    Button("\(quiet) other project\(quiet == 1 ? "" : "s") without a meeting in two weeks · Project Status") {
                        model.selection = LibraryModel.projectID
                    }
                    .buttonStyle(.link)
                    .font(.ui(.caption))
                }
            }
        }
    }

    private func projectCard(_ project: ActiveProject) -> some View {
        Button {
            UserDefaults.standard.set(project.name, forKey: "statusProject")
            UserDefaults.standard.set("Overview", forKey: "statusTab")
            model.selection = LibraryModel.projectID
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(project.name).font(.ui(.headline)).lineLimit(1)
                    StatusChip(project: project.name)
                    Spacer(minLength: 0)
                }
                Text(facts(project)).font(.ui(.caption)).foregroundColor(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .panel(padding: 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Plain facts, never a verdict.
    private func facts(_ project: ActiveProject) -> String {
        var parts: [String] = []
        if project.owe > 0 { parts.append("you owe \(project.owe)" + (project.overdue > 0 ? " (\(project.overdue) overdue)" : "")) }
        if project.waiting > 0 { parts.append("waiting on \(project.waiting)") }
        if let last = project.lastMeeting { parts.append("last meeting \(relativeDay(last))") }
        if let milestone = PlanStore.shared.plan(project.name).milestones.filter({ !$0.done && $0.date != nil })
            .min(by: { ($0.date ?? "") < ($1.date ?? "") }) {
            parts.append("\(milestone.title): \(countdown(milestone.date, done: false))")
        }
        return parts.isEmpty ? "Nothing open." : parts.joined(separator: " · ")
    }

    // MARK: Helpers

    private func load() {
        calendarMeetings = model.calendar?.meetings(on: Date()) ?? []
        var wanted = today
        if let (_, meetings) = lastDay { wanted += meetings }
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [String: String] = [:]
            for meeting in wanted {
                if let url = MeetingFiles.summary(meeting.folder),
                   let text = try? String(contentsOf: url, encoding: .utf8) {
                    found[meeting.id] = Self.gist(of: text)
                }
            }
            DispatchQueue.main.async { gists = found }
        }
    }

    /// The summary's first paragraph (under "## Summary" when there is one).
    static func gist(of markdown: String) -> String {
        let lines = markdown.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var start = lines.firstIndex { $0.lowercased().hasPrefix("## summary") || $0.lowercased() == "## overview" }
            .map { $0 + 1 } ?? 0
        while start < lines.count, lines[start].isEmpty || lines[start].hasPrefix("#") { start += 1 }
        var paragraph: [String] = []
        for line in lines[min(start, lines.count)...] {
            if line.isEmpty || line.hasPrefix("#") { if !paragraph.isEmpty { break } else { continue } }
            paragraph.append(line.replacingOccurrences(of: "**", with: ""))
        }
        let text = paragraph.joined(separator: " ")
        return text.count > 420 ? String(text.prefix(400)) + "…" : text
    }

    private func section<Content: View>(_ title: String, _ symbol: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.accentText)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.accentSoft))
                Text(title).font(.custom(Theme.fontFamily, size: 16 * Theme.scale).weight(.heavy)).tracking(-0.2)
                Spacer(minLength: 0)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(padding: 16)
    }
}
