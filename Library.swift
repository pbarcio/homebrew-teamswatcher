// The TeamsWatcher window: every meeting in one place.
//
// Reads the recording folders directly (fast, no ownscribe process needed to browse):
// Transcript.md, Summary.md, actions.json and speakers.json. Uses ownscribe only to do
// things: ask about a meeting, name speakers, create a missing summary.

import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Data

struct MeetingItem: Identifiable, Hashable {
    let id: String  // the folder's path
    let folder: URL
    let title: String
    let started: Date
    var hasSummary: Bool
    var hasSpeakers: Bool
    var openActions: Int
    var unnamed: Int
    /// "call", "room" (in person) or "memo", from meeting.json.
    var kind = "call"
    /// Taken off the Inbox by hand (meeting.json "review_dismissed").
    var dismissed = false

    var kindLabel: String { kind == "room" ? "In person" : kind == "memo" ? "Memo" : "Call" }
    var kindSymbol: String { kind == "room" ? "person.2" : kind == "memo" ? "waveform" : "video" }
}

struct TranscriptLine: Identifiable {
    let id = UUID()
    let start: Double
    var text: String
    var translation: String?
}

struct TranscriptTurn: Identifiable {
    let id = UUID()
    let speaker: String?
    let start: Double
    var lines: [TranscriptLine]
    var isBookmark = false
    /// A note typed for the bookmark during the call.
    var note: String?
}

struct ActionEntry: Identifiable, Hashable {
    let id: String
    let text: String
    var owner: String?
    let due: String?
    var dueDate: String?
    let at: Double?
    var done: Bool
    let meetingID: String
    let meetingTitle: String
    let started: Date
    /// Set by hand on the item; nil means "the meeting's project".
    var project: String? = nil
    /// "meeting", "email", or "typed" for items added with quick add.
    var source = "meeting"
    /// For an email's items: who sent it.
    var sender: String? = nil
    /// "<folder name>|<id>" of an item this one waits for. Set by you.
    var blockedBy: String? = nil
    /// What you did, typed when closing it ("Sent the runbook to Dev").
    var doneNote: String? = nil
    /// YYYY-MM-DD it was ticked off.
    var doneAt: String? = nil
    /// YYYY-MM-DD: out of the lists until then.
    var snoozedUntil: String? = nil
    /// YYYY-MM-DD it was last changed by hand.
    var touched: String? = nil
    /// Brought back from before the fresh-start date.
    var kept = false
    /// The model missed it; you typed it in on the meeting's page.
    var added = false

    /// The key other items use to point at this one.
    var key: String { LibraryModel.suggestionKey(folder: meetingID, id: id) }
    var isTyped: Bool { source == "typed" }
    var isEmail: Bool { source == "email" }
    var isMeeting: Bool { source == "meeting" }
}

/// Writes the small files that TeamsWatcher and ownscribe keep. The new one takes the old one's place in
/// one step, so a crash or a full disk never leaves half a file.
enum SafeFile {
    @discardableResult
    static func write(_ data: Data, to url: URL) -> Bool {
        do {
            try data.write(to: url.resolvingSymlinksInPath(), options: .atomic)
            return true
        } catch {
            let problem = "Couldn't save \(url.path): \(error.localizedDescription)"
            DispatchQueue.main.async { log(problem) }
            return false
        }
    }

    /// What's in *url*, to change and write back: empty when there's no file yet, and nil when it can't be
    /// opened, so it isn't written over. A damaged one is kept under another name first.
    static func object(_ url: URL) -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return object }
        return data.isEmpty || keepDamaged(url) != nil ? [:] : nil
    }

    /// Copies a file that can't be read to "<name>.damaged-<when it was last changed>.<ext>", once.
    static func keepDamaged(_ url: URL) -> URL? {
        let fm = FileManager.default
        let changed = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? Date()
        let copy = url.deletingPathExtension()
            .appendingPathExtension("damaged-\(stampFormatter.string(from: changed))")
            .appendingPathExtension(url.pathExtension)
        if fm.fileExists(atPath: copy.path) { return copy }
        guard (try? fm.copyItem(at: url, to: copy)) != nil else { return nil }
        let note = "\(url.path) was damaged: kept as \(copy.lastPathComponent)"
        DispatchQueue.main.async { log(note) }
        return copy
    }
}

/// The small JSON files in the recording folders, kept parsed until they change (by date and size),
/// so reloading the lists only reads what's new.
enum JSONCache {
    private struct Kept {
        let seconds: Int
        let nanoseconds: Int
        let size: Int64
        let object: [String: Any]
    }

    private static let lock = NSLock()
    private static var kept: [String: Kept] = [:]

    static func object(_ url: URL) -> [String: Any]? {
        let path = url.path
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let seconds = Int(info.st_mtimespec.tv_sec), nanoseconds = Int(info.st_mtimespec.tv_nsec)
        let size = Int64(info.st_size)
        lock.lock()
        let known = kept[path]
        lock.unlock()
        if let known, known.seconds == seconds, known.nanoseconds == nanoseconds, known.size == size {
            return known.object
        }
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        lock.lock()
        kept[path] = Kept(seconds: seconds, nanoseconds: nanoseconds, size: size, object: object)
        lock.unlock()
        return object
    }
}

/// An email dragged in (`.emails/<folder>/email.json` in the notes folder).
struct EmailItem: Identifiable, Hashable {
    let folder: URL
    var id: String { folder.path }
    let subject: String
    let from: String
    let fromAddress: String
    let to: [String]
    let sent: Date?
    var project: String
    let preview: String
    var message: URL { folder.appendingPathComponent("message.eml") }
}

enum EmailsFile {
    static func folder(_ root: URL) -> URL { root.appendingPathComponent(".emails", isDirectory: true) }

    static func info(_ folder: URL) -> [String: Any]? {
        JSONCache.object(folder.appendingPathComponent("email.json"))
    }

    private static let sentFormats: [DateFormatter] = ["yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"]
        .map { format in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = .autoupdatingCurrent
            f.dateFormat = format
            return f
        }

    static func parseSent(_ value: String?) -> Date? {
        guard let value else { return nil }
        for format in sentFormats {
            if let date = format.date(from: value) { return date }
        }
        return nil
    }

    /// Emails to you that Mail sync found no project for (`.emails/unsorted.json`), newest first.
    static func unsorted(_ root: URL) -> [InboxEmail] {
        let rows = JSONCache.object(folder(root).appendingPathComponent("unsorted.json"))?["emails"] as? [[String: Any]]
        return (rows ?? []).compactMap { row -> InboxEmail? in
            guard let id = row["id"] as? String, let path = row["path"] as? String else { return nil }
            return InboxEmail(id: id, path: path, subject: row["subject"] as? String ?? "(no subject)",
                              from: row["from"] as? String ?? "", fromAddress: row["from_address"] as? String ?? "",
                              sent: parseSent(row["sent"] as? String), preview: row["preview"] as? String ?? "")
        }
    }

    /// Every imported email, newest first.
    static func scan(_ root: URL) -> [EmailItem] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder(root), includingPropertiesForKeys: nil,
                                                                     options: [.skipsHiddenFiles])) ?? []
        return folders.compactMap { url -> EmailItem? in
            guard let info = info(url) else { return nil }
            return EmailItem(folder: url, subject: info["subject"] as? String ?? "(no subject)",
                             from: info["from"] as? String ?? "", fromAddress: info["from_address"] as? String ?? "",
                             to: info["to"] as? [String] ?? [],
                             sent: parseSent(info["sent"] as? String) ?? parseSent(info["imported"] as? String),
                             project: info["project"] as? String ?? "", preview: info["preview"] as? String ?? "")
        }
        .sorted { ($0.sent ?? .distantPast) > ($1.sent ?? .distantPast) }
    }

    /// Files an email under another project ("" = none).
    static func setProject(_ email: EmailItem, _ project: String) -> Bool {
        guard var info = info(email.folder) else { return false }
        info["project"] = project.isEmpty ? NSNull() : project
        guard let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
        else { return false }
        return SafeFile.write(data, to: email.folder.appendingPathComponent("email.json"))
    }
}

/// Commitments typed in by hand, kept like a meeting's actions.json in a hidden folder of the
/// notes folder (`.commitments/actions.json`), so ownscribe reads them too.
enum TypedCommitments {
    static let folderName = ".commitments"
    static func folder(_ root: URL) -> URL { root.appendingPathComponent(folderName, isDirectory: true) }

    /// Adds one item and returns its id (nil if it couldn't be saved).
    @discardableResult
    static func add(root: URL, text: String, owner: String?, project: String?, dueDate: String?) -> String? {
        let dir = Self.folder(root)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var item: [String: Any] = ["text": text, "created": DigestModel.dayString(Date())]
        if let owner, !owner.isEmpty { item["owner"] = owner }
        if let project, !project.isEmpty { item["project"] = project }
        if let dueDate { item["due_date"] = dueDate }
        return ActionsFile.append(dir, item)
    }
}

/// "Looks done?": a later meeting or email seems to settle an open item (from `ownscribe
/// commitments suggest`). Only ever shown as a question.
struct Suggestion: Hashable {
    let folder: String
    let itemID: String
    let evidence: String
    let sourceKind: String
    let sourceRef: String
    let sourceTitle: String
    let sourceDate: String
}

/// Who an item is owed by, from its owner: you, someone else, or nobody yet.
enum Owed { case mine, theirs, nobody }

/// A topic of the meeting and where it starts (chapters.json).
struct ChapterItem: Identifiable, Hashable {
    var id: Double { start }
    let start: Double
    let title: String
    let gist: String
}

enum MeetingFiles {
    static func first(_ folder: URL, _ names: [String]) -> URL? {
        names.map { folder.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    static func transcript(_ f: URL) -> URL? { first(f, ["Transcript.md", "transcript.md"]) }
    static func summary(_ f: URL) -> URL? { first(f, ["Summary.md", "summary.md"]) }
    static func notes(_ f: URL) -> URL? { first(f, ["Notes.md", f.lastPathComponent + ".md"]) }
    static func audio(_ f: URL) -> URL? { first(f, ["recording.wav", "recording.flac", "recording.m4a"]) }
    static func followup(_ f: URL) -> URL? { first(f, ["Follow-up.md"]) }
    static func chapters(_ f: URL) -> [ChapterItem] {
        guard let data = try? Data(contentsOf: f.appendingPathComponent("chapters.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["chapters"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row -> ChapterItem? in
            guard let title = row["title"] as? String, !title.isEmpty else { return nil }
            let start = (row["start"] as? NSNumber)?.doubleValue ?? 0
            return ChapterItem(start: start, title: title, gist: (row["gist"] as? String) ?? "")
        }
        .sorted { $0.start < $1.start }
    }

    /// The summary template recorded in meeting.json ("project", "one-on-one", ...).
    static func template(_ f: URL) -> String? {
        guard let data = try? Data(contentsOf: f.appendingPathComponent("meeting.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object["template"] as? String
    }
}

/// Summary templates, as ownscribe names them (see `ownscribe templates`).
let summaryTemplates: [(name: String, label: String)] = [
    ("meeting", "General meeting"), ("one-on-one", "One-on-one"), ("standup", "Stand-up"),
    ("client", "Client or vendor call"), ("project", "Project check-in"), ("brief", "Brief bullets"),
]

func summaryTemplateLabel(_ name: String?) -> String {
    guard let name else { return "General meeting" }
    return summaryTemplates.first { $0.name == name }?.label ?? name
}

/// A follow-up email draft: "Subject: …", a blank line, then the body.
struct FollowUpDraft {
    var subject: String
    var body: String

    init(subject: String, body: String) {
        self.subject = subject
        self.body = body
    }

    init?(text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }
        var subject = ""
        if rest.lowercased().hasPrefix("subject:") {
            let line = rest.prefix { $0 != "\n" }
            subject = String(line.dropFirst("subject:".count)).trimmingCharacters(in: .whitespaces)
            rest = String(rest.dropFirst(line.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.init(subject: subject, body: rest)
    }

    var text: String { "Subject: \(subject)\n\n\(body)\n" }

    /// The body as plain text for an email: **bold** markers removed.
    var plainBody: String { body.replacingOccurrences(of: "**", with: "") }
}

enum FolderNames {
    private static let patterns: [(NSRegularExpression, Bool)] = [
        (try! NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2}) [A-Za-z]{3} (\d{2})\.(\d{2})(?: – (.*?))?(?: \(\d+\))?$"#), false),
        (try! NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2}) (\d{2})(\d{2})(?: - (.*?))?(?: \(\d+\))?$"#), false),
        (try! NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2})_(\d{2})(\d{2})(?:_(.*))?$"#), true),
    ]

    /// Start time and title from a recording folder's name (current and older formats).
    static func parse(_ name: String) -> (Date, String?)? {
        let range = NSRange(name.startIndex..., in: name)
        for (regex, slug) in patterns {
            guard let m = regex.firstMatch(in: name, range: range) else { continue }
            func group(_ i: Int) -> String? {
                guard let r = Range(m.range(at: i), in: name) else { return nil }
                return String(name[r])
            }
            var parts = DateComponents()
            parts.year = Int(group(1) ?? "")
            parts.month = Int(group(2) ?? "")
            parts.day = Int(group(3) ?? "")
            parts.hour = Int(group(4) ?? "")
            parts.minute = Int(group(5) ?? "")
            guard let date = Calendar.current.date(from: parts) else { return nil }
            var title = group(6)?.trimmingCharacters(in: .whitespaces)
            if slug, let t = title { title = t.replacingOccurrences(of: "-", with: " ").capitalized(with: nil) }
            return (date, title?.isEmpty == false ? title : nil)
        }
        return nil
    }
}

enum TranscriptParser {
    private static let time = #"\[(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\]"#
    private static let header = try! NSRegularExpression(pattern: #"^\*\*([^*]+)\*\*\s+"# + time + #"\s*$"#)
    private static let stamped = try! NSRegularExpression(pattern: "^" + time + #"\s*(.*)$"#)

    private static func seconds(_ m: NSTextCheckingResult, _ s: String, from: Int) -> Double {
        func g(_ i: Int) -> Int {
            guard let r = Range(m.range(at: i), in: s) else { return 0 }
            return Int(s[r]) ?? 0
        }
        return Double(g(from) * 3600 + g(from + 1) * 60 + g(from + 2))
    }

    private static func text(_ m: NSTextCheckingResult, _ s: String, _ i: Int) -> String {
        guard let r = Range(m.range(at: i), in: s) else { return "" }
        return String(s[r])
    }

    /// Turns from a Transcript.md written by ownscribe, plus its duration line.
    static func parse(_ markdown: String) -> (turns: [TranscriptTurn], duration: String?, languages: String?) {
        var turns: [TranscriptTurn] = []
        var duration: String?
        var languages: String?
        var awaitingBody = false
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("# ") { continue }
            if line.hasPrefix("**Duration:**") {
                duration = line.replacingOccurrences(of: "**Duration:**", with: "").trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.hasPrefix("**Language:**") {
                languages = line.replacingOccurrences(of: "**Language:**", with: "").trimmingCharacters(in: .whitespaces)
                continue
            }
            let range = NSRange(line.startIndex..., in: line)
            if line.hasPrefix("> ★") {
                // "> ★ Bookmark [mm:ss]" or "> ★ Bookmark [mm:ss] — note typed during the call"
                let rest = line.replacingOccurrences(of: "> ★ Bookmark ", with: "")
                var start = 0.0
                var note: String?
                if let m = stamped.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                    start = seconds(m, rest, from: 1)
                    let tail = text(m, rest, 4).trimmingCharacters(in: .whitespaces)
                    if tail.hasPrefix("—") {
                        let n = tail.dropFirst().trimmingCharacters(in: .whitespaces)
                        note = n.isEmpty ? nil : n
                    }
                }
                turns.append(TranscriptTurn(speaker: nil, start: start, lines: [], isBookmark: true, note: note))
                continue
            }
            if line.hasPrefix("> ↳") {
                let translation = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if var turn = turns.last, !turn.lines.isEmpty {
                    turn.lines[turn.lines.count - 1].translation = translation
                    turns[turns.count - 1] = turn
                }
                continue
            }
            if let m = header.firstMatch(in: line, range: range) {
                turns.append(TranscriptTurn(speaker: text(m, line, 1).trimmingCharacters(in: .whitespaces),
                                            start: seconds(m, line, from: 2), lines: []))
                awaitingBody = true
                continue
            }
            if let m = stamped.firstMatch(in: line, range: range) {
                let entry = TranscriptLine(start: seconds(m, line, from: 1), text: text(m, line, 4))
                if turns.isEmpty || turns[turns.count - 1].isBookmark {
                    let speaker = turns.last(where: { !$0.isBookmark })?.speaker
                    turns.append(TranscriptTurn(speaker: speaker, start: entry.start, lines: []))
                }
                turns[turns.count - 1].lines.append(entry)
                awaitingBody = false
                continue
            }
            // Body line under a speaker header, or loose text.
            if turns.isEmpty { turns.append(TranscriptTurn(speaker: nil, start: 0, lines: [])) }
            let start = awaitingBody ? turns[turns.count - 1].start : (turns[turns.count - 1].lines.last?.start ?? 0)
            turns[turns.count - 1].lines.append(TranscriptLine(start: start, text: line))
            awaitingBody = false
        }
        return (turns.filter { $0.isBookmark || !$0.lines.isEmpty }, duration, languages)
    }
}

/// Seconds from "1:02:03", "12:34" or "01:05".
func parseClock(_ text: String?) -> Double? {
    guard let parts = text?.trimmingCharacters(in: .whitespaces).split(separator: ":").map({ Int($0) }),
          (2...3).contains(parts.count), parts.allSatisfy({ $0 != nil }) else { return nil }
    return Double(parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 })
}

func clockString(_ seconds: Double) -> String {
    let total = Int(seconds)
    let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

enum ActionsFile {
    static func url(_ folder: URL) -> URL { folder.appendingPathComponent("actions.json") }

    static func read(_ folder: URL) -> [[String: Any]] {
        JSONCache.object(url(folder))?["items"] as? [[String: Any]] ?? []
    }

    /// Counts your changes, so a reload that was reading the files meanwhile knows to read them again.
    /// Main thread only.
    private(set) static var edits = 0

    private static func save(_ object: [String: Any], _ folder: URL) -> Bool {
        guard let out = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              SafeFile.write(out, to: url(folder)) else { return false }
        edits += 1
        return true
    }

    /// Sets (or, with nil, removes) one field of one item, keeping everything else in the file.
    static func setField(_ folder: URL, id: String, _ key: String, _ value: Any?) -> Bool {
        guard let data = try? Data(contentsOf: url(folder)),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var items = object["items"] as? [[String: Any]],
              let index = items.firstIndex(where: { $0["id"] as? String == id }) else { return false }
        // What the model had said, the first time you change it, so the next lists learn from it.
        if let was = ["owner": "owner_was", "due_date": "due_was"][key], items[index][was] == nil {
            let old = items[index][key] as? String ?? ""
            if old != (value as? String ?? "") { items[index][was] = old }
        }
        if let value { items[index][key] = value } else { items[index].removeValue(forKey: key) }
        if key != "touched" { items[index]["touched"] = DigestModel.dayString(Date()) }  // keeps it from going stale
        object["items"] = items
        return save(object, folder)
    }

    /// Puts back several fields at once (nil removes one), for Undo.
    static func setFields(_ folder: URL, id: String, _ fields: [String: Any?]) -> Bool {
        guard let data = try? Data(contentsOf: url(folder)),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var items = object["items"] as? [[String: Any]],
              let index = items.firstIndex(where: { $0["id"] as? String == id }) else { return false }
        for (key, value) in fields {
            if let value { items[index][key] = value } else { items[index].removeValue(forKey: key) }
        }
        object["items"] = items
        return save(object, folder)
    }

    /// Adds an item to a folder's list and returns its id (nil if it couldn't be saved).
    @discardableResult
    static func append(_ folder: URL, _ fields: [String: Any]) -> String? {
        let url = Self.url(folder)
        var object: [String: Any] = ["version": 1, "items": []]
        if FileManager.default.fileExists(atPath: url.path) {
            // A list that can't be read is left alone, never replaced.
            guard let data = try? Data(contentsOf: url),
                  let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            object = existing
        }
        var items = object["items"] as? [[String: Any]] ?? []
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(8))
        var item: [String: Any] = ["id": id, "done": false, "dismissed": false]
        item.merge(fields) { _, new in new }
        items.append(item)
        object["items"] = items
        return save(object, folder) ? id : nil
    }

    /// Puts the items in the order of *ids*; items not named keep their places.
    static func reorder(_ folder: URL, ids: [String]) -> Bool {
        guard let data = try? Data(contentsOf: url(folder)),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["items"] as? [[String: Any]] else { return false }
        let named = Set(ids)
        let byID = Dictionary(items.compactMap { item in (item["id"] as? String).map { ($0, item) } },
                              uniquingKeysWith: { a, _ in a })
        var queue = ids.compactMap { byID[$0] }[...]
        let reordered = items.map { item -> [String: Any] in
            guard let id = item["id"] as? String, named.contains(id), let next = queue.popFirst() else { return item }
            return next
        }
        object["items"] = reordered
        return save(object, folder)
    }

    /// Sets "done" on one item in place, keeping everything else in the file.
    static func setDone(_ folder: URL, id: String, done: Bool) -> Bool {
        guard let data = try? Data(contentsOf: url(folder)),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var items = object["items"] as? [[String: Any]] else { return false }
        guard let index = items.firstIndex(where: { $0["id"] as? String == id }) else { return false }
        items[index]["done"] = done
        // When it was ticked off; the note stays if it's reopened, for next time.
        if done {
            if items[index]["done_at"] == nil { items[index]["done_at"] = DigestModel.dayString(Date()) }
        } else {
            items[index].removeValue(forKey: "done_at")
        }
        object["items"] = items
        return save(object, folder)
    }
}

// MARK: - Model

final class LibraryModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case summary = "Summary", transcript = "Transcript", followup = "Follow-up Email", ask = "Ask"
        var id: String { rawValue }
    }

    /// I Owe (the old Action Items page's ID, so links to it still work) and Waiting On.
    static let actionsID = "__actions__"
    static let waitingID = "__waiting__"
    static let homeID = "__home__"
    static let liveID = "__live__"
    static let peopleID = "__people__"
    static let todayID = "__today__"
    static let askAllID = "__ask__"
    static let reviewID = "__review__"
    static let projectID = "__project__"
    static let prepID = "__prep__"
    static let settingsID = "__settings__"

    @Published var meetings: [MeetingItem] = [] { didSet { meetingsVersion += 1 } }
    @Published var selection: String?
    @Published var searchText = "" {
        didSet {
            guard searchText != oldValue else { return }
            if !searchText.isEmpty { buildIndexIfNeeded() }
            searchPause?.cancel()
            // Clearing the box shows everything at once; typing filters after a short pause.
            if searchText.isEmpty { searchQuery = ""; return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.searchQuery = self.searchText
            }
            searchPause = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
    }
    /// What the list is filtered by: the search box, once the typing pauses.
    @Published private(set) var searchQuery = ""
    private var searchPause: DispatchWorkItem?
    @Published var tab: Tab = .summary
    @Published var actions: [ActionEntry] = [] { didSet { actionsVersion += 1 } }
    /// Emails dragged in, newest first.
    @Published var emails: [EmailItem] = []
    /// "Looks done?" suggestions, by "<folder name>|<item id>".
    @Published var suggestions: [String: Suggestion] = [:] { didSet { suggestionsVersion += 1 } }
    /// Emails to you that Mail sync found no project for: sorted in the Inbox.
    @Published var unsorted: [InboxEmail] = [] { didSet { unsortedVersion += 1 } }
    /// Emails being filed from the Inbox right now.
    @Published var filing = 0
    private var filingQueue: [(email: InboxEmail, project: String)] = []
    private var filingNow = false
    /// Filed or skipped here, so a list read before that was saved doesn't bring them back.
    private var handledEmails: Set<String> = []
    /// The meeting on the Prepare page (from its notification or Home).
    @Published var preparing: CalendarMeeting?
    /// Meetings whose action items you've checked, by the date and time in the folder's name.
    @Published var checkedStamps: Set<String> = []
    private var recheck: [String: DispatchWorkItem] = [:]
    /// Go up when what they count changes: the lists below are worked out once per change.
    private var meetingsVersion = 0
    private var actionsVersion = 0
    private var suggestionsVersion = 0
    private var unsortedVersion = 0
    /// Posts a notification (set by the app).
    var notify: ((String, String) -> Void)?
    /// Emails dropped on the window, waiting for a project to be chosen.
    @Published var pendingEmails: [URL] = []
    /// An email open in the reader sheet (from a commitment, a suggestion or a person's page).
    @Published var readingEmail: EmailItem?
    var pendingEmailProject = ""
    @Published var showDoneActions = false
    @Published var indexReady = false
    /// Where the transcript should scroll to (seconds), set by clicking an action item's time.
    @Published var scrollTarget: Double?
    @Published var busyMessage: String?
    /// What went wrong with the last background command, shown until dismissed.
    @Published var lastError: String?
    /// Goes up each time an ownscribe run finishes, so open views reload their files.
    @Published var revision = 0
    /// A call is being recorded: the sidebar shows "Live now".
    @Published var liveActive = false
    @Published var liveTitle: String?
    /// The live call page (macOS 26 and later), supplied by the app.
    var liveView: (() -> AnyView)?
    /// When the call being recorded started (for "last time in this meeting").
    var liveStarted: Date?
    /// Decisions, people and topics across meetings, and the weekly digest.
    let insights = InsightsModel()
    let digest = DigestModel()
    /// The calendar and Reminders (shared with the app).
    var eventKit = CalendarLink()
    var calendarEnabled = false
    var calendar: CalendarLink? { calendarEnabled ? eventKit : nil }
    /// The meeting whose speakers are being named, shown as a sheet over the window.
    @Published var speakersSheet: String?
    /// Correct Spelling…: the meeting it was opened on, and the words to replace.
    @Published var correction: (meetingID: String, wrong: String)?
    /// Questions across every meeting (the sidebar's Ask).
    lazy var askAll: AskModel = {
        let model = AskModel()
        model.ownscribePath = ownscribePath
        model.openSource = { [weak self] in self?.open($0) }
        return model
    }()
    /// Show only this project's meetings ("" = meetings in no project; nil = all).
    @Published var projectFilter: String?
    private var insightsWatcher: AnyCancellable?
    private var freshStartWatcher: AnyCancellable?

    init() {
        // The sidebar's project filter reads the index: redraw when it changes.
        insightsWatcher = insights.$entries.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
        // Items from before the Inbox existed aren't "new": it starts with the last three days.
        if UserDefaults.standard.string(forKey: "inboxStart") == nil {
            UserDefaults.standard.set(DigestModel.dayString(Date().addingTimeInterval(-3 * 86400)), forKey: "inboxStart")
        }
        // Redraw the lists when the fresh-start date is changed in Settings.
        var lastFresh = UserDefaults.standard.string(forKey: "freshStart") ?? ""
        freshStartWatcher = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                let now = UserDefaults.standard.string(forKey: "freshStart") ?? ""
                guard now != lastFresh else { return }
                lastFresh = now
                self?.objectWillChange.send()
            }
    }

    var rootPath = "" {
        didSet { PeopleStore.shared.root = rootPath }
    }
    var ownscribePath = ""
    var openNotes: ((String) -> Void)?
    /// Opens Settings on Notes, for Review Older Meetings.
    var openSettings: (() -> Void)?
    /// The Settings page and what's on it, supplied by the app.
    var settings: SettingsModel?
    var settingsView: (() -> AnyView)?
    /// folder → lowercased transcript + summary, and the files' dates they were read at
    private var index: [String: (stamp: String, text: String)] = [:]
    private var indexing = false
    private var indexVersion = 0
    private var reloads = 0
    private var askModels: [String: AskModel] = [:]
    private var speakersModels: [String: SpeakersModel] = [:]

    var selectedMeeting: MeetingItem? { meetings.first { $0.id == selection } }

    /// One reload at a time, so an earlier one never ends up on top of a later one.
    private let loader = DispatchQueue(label: "TeamsWatcher library", qos: .userInitiated)

    func reload(then done: (() -> Void)? = nil) {
        let root = URL(fileURLWithPath: rootPath)
        let edits = ActionsFile.edits
        loader.async { [weak self] in
            let found = Self.scan(root)
            let emails = EmailsFile.scan(root)
            let actions = Self.loadActions(found, root: root, emails: emails)
            let unsorted = EmailsFile.unsorted(root)
            let checked = Self.readChecked(root)
            DispatchQueue.main.async {
                guard let self else { return }
                if ActionsFile.edits != edits {
                    // You ticked something off while this was reading: it may hold how it was before.
                    self.reload(then: done)
                    return
                }
                // Only what changed, so an open page isn't redrawn for nothing.
                if self.meetings != found { self.meetings = found }
                if self.actions != actions { self.actions = actions }
                if self.emails != emails { self.emails = emails }
                let waiting = unsorted.filter { !self.handledEmails.contains($0.id) }
                if self.unsorted != waiting { self.unsorted = waiting }
                if self.checkedStamps != checked { self.checkedStamps = checked }
                self.refreshSuggestions()
                self.reloads += 1
                if self.indexReady { self.indexReady = false }
                if !self.searchText.isEmpty { self.buildIndexIfNeeded() }
                if self.selection == nil { self.selection = Self.homeID }
                self.insights.refresh(self.ownscribePath)
                done?()
            }
        }
    }

    static func scan(_ root: URL) -> [MeetingItem] {
        let fm = FileManager.default
        func children(_ url: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles])) ?? []
        }
        var folders: [URL] = []
        for child in children(root) {
            let name = child.lastPathComponent
            if name.count == 4, Int(name) != nil {
                for month in children(child) where month.lastPathComponent.range(of: #"^\d{4}-\d{2}"#, options: .regularExpression) != nil {
                    folders += children(month)
                }
            } else {
                folders.append(child)
            }
        }
        var items: [MeetingItem] = []
        for folder in folders {
            guard let (date, title) = FolderNames.parse(folder.lastPathComponent) else { continue }
            let transcript = MeetingFiles.transcript(folder)
            let summary = MeetingFiles.summary(folder)
            guard transcript != nil || summary != nil || MeetingFiles.notes(folder) != nil else { continue }
            let actions = ActionsFile.read(folder)
            var unnamed = 0
            var hasSpeakers = false
            if let record = JSONCache.object(folder.appendingPathComponent("speakers.json")),
               let speakers = record["speakers"] as? [[String: Any]] {
                hasSpeakers = !speakers.isEmpty
                unnamed = speakers.filter {
                    !($0["named"] as? Bool ?? false) && !($0["ignored"] as? Bool ?? false)
                        && (($0["label"] as? String) ?? "").hasPrefix("Speaker ")
                }.count
            }
            var kind = "call"
            var dismissed = false
            if let info = JSONCache.object(folder.appendingPathComponent("meeting.json")) {
                if let value = info["kind"] as? String, ["room", "memo"].contains(value) { kind = value }
                dismissed = info["review_dismissed"] as? Bool ?? false
            }
            items.append(MeetingItem(id: folder.path, folder: folder, title: title ?? "Recording", started: date,
                                     hasSummary: summary != nil, hasSpeakers: hasSpeakers,
                                     openActions: actions.filter { !($0["done"] as? Bool ?? false) && !($0["dismissed"] as? Bool ?? false) }.count,
                                     unnamed: unnamed, kind: kind, dismissed: dismissed))
        }
        return items.sorted { $0.started > $1.started }
    }

    static func loadActions(_ meetings: [MeetingItem], root: URL, emails: [EmailItem]? = nil) -> [ActionEntry] {
        func entries(_ folder: URL, meetingID: String, title: String, started: Date, source: String) -> [ActionEntry] {
            ActionsFile.read(folder).compactMap { raw -> ActionEntry? in
                guard let text = raw["text"] as? String, let id = raw["id"] as? String,
                      !(raw["dismissed"] as? Bool ?? false) else { return nil }
                let created = (raw["created"] as? String).flatMap { DigestModel.parseDay($0) }
                return ActionEntry(id: id, text: text, owner: raw["owner"] as? String, due: raw["due"] as? String,
                                   dueDate: raw["due_date"] as? String, at: (raw["at"] as? NSNumber)?.doubleValue,
                                   done: raw["done"] as? Bool ?? false, meetingID: meetingID,
                                   meetingTitle: title, started: created ?? started,
                                   project: raw["project"] as? String, source: source,
                                   blockedBy: (raw["blocked_by"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                   doneNote: (raw["done_note"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                   doneAt: raw["done_at"] as? String,
                                   snoozedUntil: raw["snoozed_until"] as? String,
                                   touched: raw["touched"] as? String,
                                   kept: raw["kept"] as? Bool ?? false, added: raw["added"] as? Bool ?? false)
            }
        }
        let fromMeetings = meetings.flatMap { meeting in
            entries(meeting.folder, meetingID: meeting.id, title: meeting.title, started: meeting.started,
                    source: "meeting")
        }
        let typedFolder = TypedCommitments.folder(root)
        let typed = entries(typedFolder, meetingID: typedFolder.path, title: "Added by you", started: Date(),
                            source: "typed")
            .sorted { $0.started > $1.started }
        let fromEmails = (emails ?? EmailsFile.scan(root)).flatMap { email -> [ActionEntry] in
            entries(email.folder, meetingID: email.id, title: email.subject, started: email.sent ?? Date(),
                    source: "email").map { found -> ActionEntry in
                var item = found
                if item.project == nil, !email.project.isEmpty { item.project = email.project }
                item.sender = email.from
                return item
            }
        }
        return typed + fromMeetings + fromEmails
    }

    /// Reads the transcripts and summaries for the search field; after the first time, only those that changed.
    private func buildIndexIfNeeded() {
        guard !indexReady, !indexing else { return }
        indexing = true
        let meetings = self.meetings, kept = index, asOf = reloads
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var built: [String: (stamp: String, text: String)] = [:]
            for meeting in meetings {
                let files = [MeetingFiles.transcript(meeting.folder), MeetingFiles.summary(meeting.folder)].compactMap { $0 }
                let stamp = files.map { url -> String in
                    let values = try? FileManager.default.attributesOfItem(atPath: url.path)
                    let date = (values?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
                    return "\(url.lastPathComponent)|\(date)|\((values?[.size] as? NSNumber)?.intValue ?? 0)"
                }.joined(separator: "|")
                if let known = kept[meeting.id], known.stamp == stamp {
                    built[meeting.id] = known
                    continue
                }
                var text = ""
                for url in files { text += ((try? String(contentsOf: url, encoding: .utf8)) ?? "") + "\n" }
                built[meeting.id] = (stamp, text.lowercased())
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.index = built
                self.indexVersion += 1
                self.indexing = false
                if self.reloads == asOf { self.indexReady = true } else { self.buildIndexIfNeeded() }
            }
        }
    }

    struct FilterKey: Equatable {
        let meetings: Int, index: Int, entries: Int
        let query: String
        let project: String?
    }
    private var filteredCache: (key: FilterKey, meetings: [MeetingItem])?

    /// Changes whenever `filtered` would.
    var filterKey: FilterKey {
        // The search index only matters while searching.
        let query = searchQuery.trimmingCharacters(in: .whitespaces).lowercased()
        return FilterKey(meetings: meetingsVersion, index: query.isEmpty ? 0 : indexVersion,
                         entries: insights.generation, query: query, project: projectFilter)
    }

    /// Meetings matching the search: title, or (once indexed) anything said or summarized.
    var filtered: [MeetingItem] {
        let key = filterKey
        let query = key.query
        if let filteredCache, filteredCache.key == key { return filteredCache.meetings }
        var found = meetings
        if let projectFilter { found = found.filter { (entry($0.id)?.project ?? "") == projectFilter } }
        if !query.isEmpty {
            let words = query.split(separator: " ").map(String.init)
            found = found.filter { meeting in
                let title = meeting.title.lowercased()
                let text = index[meeting.id]?.text ?? ""
                return words.allSatisfy { title.contains($0) || text.range(of: $0, options: .literal) != nil }
            }
        }
        filteredCache = (key, found)
        return found
    }

    var openActionCount: Int { actions.filter { !$0.done }.count }

    /// Each meeting's length in seconds and its index entry, from the meetings index.
    private var entryCache: (count: Int, entries: [String: IndexEntry]) = (-1, [:])
    func entry(_ id: String) -> IndexEntry? {
        if entryCache.count != insights.generation {
            entryCache = (insights.generation,
                          Dictionary(insights.entries.map { ($0.folder, $0) }, uniquingKeysWith: { a, _ in a }))
        }
        return entryCache.entries[id]
    }

    /// Takes meetings off the Inbox (they stay in the list); saved in each meeting.json.
    func dismissReview(_ items: [MeetingItem]) {
        for item in items {
            let url = item.folder.appendingPathComponent("meeting.json")
            guard var info = SafeFile.object(url) else {
                lastError = "“\(item.title)” couldn't be changed: its meeting.json can't be opened."
                continue
            }
            info["review_dismissed"] = true
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                SafeFile.write(data, to: url)
            }
            if let i = meetings.firstIndex(where: { $0.id == item.id }) { meetings[i].dismissed = true }
        }
    }

    /// Back-to-back recordings that look like one call cut in two: the second started within
    /// 10 minutes of the first ending, and they share a title or one is just a join.
    var splitCalls: [(first: MeetingItem, second: MeetingItem)] {
        let calls = meetings.filter { $0.kind == "call" && !$0.dismissed }.sorted { $0.started < $1.started }
        var pairs: [(MeetingItem, MeetingItem)] = []
        for (a, b) in zip(calls, calls.dropFirst()) {
            let length = entry(a.id)?.duration ?? 0
            let gap = b.started.timeIntervalSince(a.started) - length
            guard gap < 10 * 60, b.started.timeIntervalSince(a.started) < 4 * 3600 else { continue }
            let base = { (t: String) in t.components(separatedBy: " · ")[0].lowercased() }
            let joinish = { (t: String) in ["meeting join", "join", "recording", "microsoft teams"].contains(t.lowercased()) }
            if base(a.title) == base(b.title) || joinish(a.title) || joinish(b.title) {
                pairs.append((a, b))
            }
        }
        return pairs.reversed()
    }

    /// Joins two recordings of one call; the summary is written again for the whole call.
    func merge(_ first: MeetingItem, _ second: MeetingItem) {
        let alert = NSAlert()
        alert.messageText = "Join these into one meeting?"
        alert.informativeText = "“\(second.title)” is added after “\(first.title)”, and its folder goes to the Trash. "
            + "The summary is written again for the whole call."
        alert.addButton(withTitle: "Join")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        releaseAudio?()
        run(["merge", first.folder.path, second.folder.path, "--summarize"], message: "Joining the recordings…",
            follow: first)
    }
    var unnamedVoiceCount: Int { meetings.reduce(0) { $0 + $1.unnamed } }

    /// Called before a meeting's files go away or move, so its audio isn't held open.
    var releaseAudio: (() -> Void)?

    /// Moves a meeting's folder to the Trash, after asking. It can be put back from there.
    func moveToTrash(_ meeting: MeetingItem) {
        let alert = NSAlert()
        alert.messageText = "Move “\(meeting.title)” to the Trash?"
        alert.informativeText = "Its transcript, summary, notes, action items and audio go to the Trash. "
            + "You can put it back from there until the Trash is emptied."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        releaseAudio?()
        do {
            try FileManager.default.trashItem(at: meeting.folder, resultingItemURL: nil)
        } catch {
            let failed = NSAlert()
            failed.messageText = "Couldn't move it to the Trash"
            failed.informativeText = error.localizedDescription
            failed.runModal()
            return
        }
        if selection == meeting.id {
            let visible = filtered
            let index = visible.firstIndex { $0.id == meeting.id } ?? 0
            let next = visible.indices.contains(index + 1) ? visible[index + 1]
                : index > 0 ? visible[index - 1] : nil
            selection = next?.id
        }
        meetings.removeAll { $0.id == meeting.id }
        actions.removeAll { $0.meetingID == meeting.id }
        reload()
    }

    /// Asks for a new title, then renames the recording (its folder and notes).
    func rename(_ meeting: MeetingItem) {
        let alert = NSAlert()
        alert.messageText = "Rename Meeting"
        alert.informativeText = "The folder and notes get the new name. The date and time stay."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = meeting.title
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != meeting.title else { return }
        releaseAudio?()
        run(["rename", meeting.folder.path, title], message: "Renaming…", follow: meeting)
    }

    /// Opens a meeting with its Name Speakers sheet.
    func nameSpeakers(meetingID: String) {
        selection = meetingID
        speakersSheet = meetingID
    }

    /// Meetings in the index, in the project chosen in the sidebar.
    var visibleEntries: [IndexEntry] {
        guard let projectFilter else { return insights.entries }
        return insights.entries.filter { ($0.project ?? "") == projectFilter }
    }

    /// Projects from Settings, and any set on a meeting.
    var knownProjects: [String] {
        var names = ProjectsFile.names
        for entry in insights.entries {
            if let name = entry.project, !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Puts a meeting under *name* ("" = no project, nil = automatic). A new name is added
    /// to the project list, so meetings with it in their name go under it too.
    func setProject(_ meeting: MeetingItem, _ name: String?) {
        if let name, !name.isEmpty, !ProjectsFile.names.contains(name) {
            ProjectsFile.save(ProjectsFile.load() + [ProjectRule(name: name, keywords: "")])
        }
        let args: [String] = name == nil ? ["--auto"] : name!.isEmpty ? ["--none"] : [name!]
        run(["project", meeting.folder.path] + args, message: "Saving…")
    }

    func addToReminders(_ items: [ActionEntry]) {
        guard !items.isEmpty else { return }
        eventKit.requestReminders { [weak self] granted in
            guard let self else { return }
            guard granted else {
                let alert = NSAlert()
                alert.messageText = "TeamsWatcher can't add to Reminders"
                alert.informativeText = "Allow it in System Settings → Privacy & Security → Reminders, then try again."
                alert.addButton(withTitle: "Open System Settings")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(URL(string:
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!)
                }
                return
            }
            self.eventKit.addReminders(items)
            self.objectWillChange.send()
        }
    }

    /// Transcribes audio or video files as new meetings, one after another.
    func importFiles(_ urls: [URL], memo: Bool = false) {
        guard let url = urls.first else { return }
        let rest = Array(urls.dropFirst())
        let more = rest.isEmpty ? "" : " (\(rest.count) more after this)"
        run(["import", url.path] + (memo ? ["--memo"] : []),
            message: "Transcribing \(url.lastPathComponent)…\(more)") { [weak self] in
            self?.importFiles(rest, memo: memo)
        }
    }

    func chooseFilesToImport(memo: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = true
        panel.prompt = "Transcribe"
        panel.message = memo ? "Choose voice memos to write up as notes."
                             : "Choose recordings of meetings (audio or video) to transcribe and summarize."
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls, memo: memo)
    }

    /// The meeting's folder, or where it went if it was renamed since the list was read (Review
    /// Older Meetings adds topics to titles): same date and time, a longer title. Reloads then.
    func folder(_ meetingID: String) -> URL {
        let url = URL(fileURLWithPath: meetingID)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent()
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        // "2026-11-20 Fri 09.30 – Teams NRC" → "… – Teams NRC · Routing fix", or a new title at the same time.
        let stamp = name.components(separatedBy: " – ").first.map { $0 + " – " } ?? name
        let sameTime = siblings.filter { $0.hasPrefix(stamp) }
        guard let moved = siblings.first(where: { $0.hasPrefix(name + " · ") }) ?? (sameTime.count == 1 ? sameTime[0] : nil)
        else { return url }
        DispatchQueue.main.async { [weak self] in self?.reload() }
        return parent.appendingPathComponent(moved)
    }

    func setDone(_ entry: ActionEntry, _ done: Bool) {
        guard ActionsFile.setDone(folder(entry.meetingID), id: entry.id, done: done) else { return }
        if let i = actions.firstIndex(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            actions[i].done = done
            actions[i].doneAt = done ? (actions[i].doneAt ?? DigestModel.dayString(Date())) : nil
        }
        if !done, notingKey == entry.key { notingKey = nil }
        if let m = meetings.firstIndex(where: { $0.id == entry.meetingID }) {
            meetings[m].openActions = actions.filter { $0.meetingID == entry.meetingID && !$0.done }.count
        }
    }

    /// The item whose "what did you do?" field is open (by key), right after ticking it off.
    @Published var notingKey: String?

    /// Ticks an item off (and asks what you did, in a field under it you can skip), or reopens it.
    func complete(_ entry: ActionEntry, _ done: Bool) {
        setDone(entry, done)
        if done { notingKey = entry.key }
    }

    /// What you did to close an item (empty clears it).
    func setDoneNote(_ entry: ActionEntry, _ note: String) {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ActionsFile.setField(folder(entry.meetingID), id: entry.id, "done_note", text.isEmpty ? nil : text)
        else { return }
        if let i = actions.firstIndex(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            actions[i].doneNote = text.isEmpty ? nil : text
        }
    }

    /// Gives an action item a due date (nil clears it).
    func setDue(_ entry: ActionEntry, _ date: Date?) {
        let value = date.map { DigestModel.dayString($0) }
        guard ActionsFile.setField(folder(entry.meetingID), id: entry.id, "due_date", value) else { return }
        if let i = actions.firstIndex(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            actions[i].dueDate = value
            actions[i].touched = DigestModel.dayString(Date())
        }
    }

    /// Gives an action item to someone (nil: nobody).
    func setOwner(_ entry: ActionEntry, _ owner: String?) {
        guard ActionsFile.setField(folder(entry.meetingID), id: entry.id, "owner", owner) else { return }
        if let i = actions.firstIndex(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            actions[i].owner = owner
            actions[i].touched = DigestModel.dayString(Date())
        }
        checkAgain(entry.meetingID)
    }

    // MARK: Commitments

    /// The name to put on things you owe: your name from Settings › Recording (or your Mac account's).
    var myName: String { Self.myName }
    static var myName: String {
        let me = MyName.value.trimmingCharacters(in: .whitespaces)
        if !me.isEmpty { return me }
        return NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me"
    }

    /// Yours (MyName.owns, or "you"), someone else's, or nobody's yet.
    func owed(_ entry: ActionEntry) -> Owed {
        let owner = (entry.owner ?? "").trimmingCharacters(in: .whitespaces)
        if owner.isEmpty { return .nobody }
        if MyName.owns(owner) || owner.lowercased() == "you" || owner == Self.myName { return .mine }
        return .theirs
    }

    /// The item's project: set on it by hand, else its meeting's ("" = none).
    func projectOf(_ entry: ActionEntry) -> String {
        if let project = entry.project { return project }
        return entry.isTyped ? "" : (self.entry(entry.meetingID)?.project ?? "")
    }

    // MARK: Lists worked out once

    /// Everything the lists below depend on besides the files: a new day, the fresh-start date, your name.
    private struct ListsKey: Equatable {
        let actions: Int
        let day: Date
        let fresh: String?
        let me: String
        let account: String
    }

    private struct Lists {
        var mine: [ActionEntry] = []
        var theirs: [ActionEntry] = []
        var activeMine = 0
        var activeTheirs = 0
        var byMeeting: [String: [ActionEntry]] = [:]
        var byKey: [String: ActionEntry] = [:]
    }

    private var listsCache: (key: ListsKey, lists: Lists)?
    private var listsKey: ListsKey {
        ListsKey(actions: actionsVersion, day: Calendar.current.startOfDay(for: Date()), fresh: freshStart,
                 me: MyName.value, account: Self.myName)
    }

    private var lists: Lists {
        let key = listsKey
        if let listsCache, listsCache.key == key { return listsCache.lists }
        var lists = Lists()
        for entry in actions {
            let theirs = owed(entry) == .theirs
            if theirs { lists.theirs.append(entry) } else { lists.mine.append(entry) }
            if isActive(entry) { if theirs { lists.activeTheirs += 1 } else { lists.activeMine += 1 } }
            lists.byMeeting[entry.meetingID, default: []].append(entry)
            lists.byKey[entry.key] = entry
        }
        listsCache = (key, lists)
        return lists
    }

    /// What you owe (including items nobody has been given yet), and what others owe you.
    var iOwe: [ActionEntry] { lists.mine }
    var waitingOn: [ActionEntry] { lists.theirs }
    var openIOweCount: Int { lists.activeMine }
    var openWaitingCount: Int { lists.activeTheirs }
    func actions(of meetingID: String) -> [ActionEntry] { lists.byMeeting[meetingID] ?? [] }
    /// An item by its "<folder name>|<id>" key.
    func action(_ key: String) -> ActionEntry? { lists.byKey[key] }

    // MARK: Inbox

    private struct InboxKey: Equatable {
        let lists: ListsKey
        let meetings: Int, suggestions: Int, unsorted: Int, entries: Int
    }
    private var inboxCache: (key: InboxKey, inbox: Inbox)?

    /// Everything waiting to be sorted, in one list. New items leave it by themselves after two weeks
    /// (they stay in I Owe and Waiting On); older recordings are listed but not counted.
    var inbox: Inbox {
        let key = InboxKey(lists: listsKey, meetings: meetingsVersion, suggestions: suggestionsVersion,
                           unsorted: unsortedVersion, entries: insights.generation)
        if let inboxCache, inboxCache.key == key { return inboxCache.inbox }
        var inbox = Inbox()
        let start = max(UserDefaults.standard.string(forKey: "inboxStart") ?? "",
                        DigestModel.dayString(Date().addingTimeInterval(-14 * 86400)))
        for entry in actions where isActive(entry) {
            if let suggestion = suggestion(for: entry) {
                inbox.done.append(.done(entry, suggestion))
            } else if entry.touched == nil, !entry.added, !entry.isTyped, DigestModel.dayString(entry.started) >= start {
                inbox.items.append(.item(entry))
            }
        }
        inbox.emails = unsorted.map { InboxRow.email($0) }
        let recent = Date().addingTimeInterval(-30 * 86400)
        for pair in splitCalls {
            let row = InboxRow.split(pair.first, pair.second)
            if pair.second.started >= recent { inbox.recordings.append(row) } else { inbox.older.append(row) }
        }
        for meeting in meetings where !meeting.dismissed {
            let row: InboxRow
            if meeting.unnamed > 0 { row = .voices(meeting) }
            else if !meeting.hasSummary, MeetingFiles.transcript(meeting.folder) != nil { row = .noSummary(meeting) }
            else { continue }
            if meeting.started >= recent { inbox.recordings.append(row) } else { inbox.older.append(row) }
        }
        inboxCache = (key, inbox)
        return inbox
    }

    /// "Keep": it's right as it is, so it's no longer new.
    func keep(_ entry: ActionEntry) {
        let today = DigestModel.dayString(Date())
        guard ActionsFile.setField(folder(entry.meetingID), id: entry.id, "touched", today) else { return }
        update(entry) { $0.touched = today }
    }

    /// Undo in the Inbox: the item as it was before.
    func restore(_ entry: ActionEntry) {
        let fields: [String: Any?] = ["owner": entry.owner, "project": entry.project, "touched": entry.touched,
                                      "done": entry.done, "done_at": entry.doneAt, "dismissed": false]
        guard ActionsFile.setFields(folder(entry.meetingID), id: entry.id, fields) else { return }
        if actions.contains(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            update(entry) { $0 = entry }
        } else {
            actions.insert(entry, at: actions.firstIndex { $0.meetingID == entry.meetingID } ?? 0)
        }
        countOpen(entry.meetingID)
        checkAgain(entry.meetingID)
    }

    private func countOpen(_ meetingID: String) {
        guard let m = meetings.firstIndex(where: { $0.id == meetingID }) else { return }
        meetings[m].openActions = actions.filter { $0.meetingID == meetingID && !$0.done }.count
    }

    /// Files an unsorted email under *project*. Several in a row are filed together, in the background:
    /// finding what they commit you to takes the local model a little while.
    func fileUnsorted(_ email: InboxEmail, project: String) {
        handledEmails.insert(email.id)
        unsorted.removeAll { $0.id == email.id }
        filingQueue.append((email, project))
        filing += 1
        fileNext()
    }

    private func fileNext() {
        guard !filingNow, let project = filingQueue.first?.project else { return }
        let batch = filingQueue.filter { $0.project == project }.map(\.email)
        filingQueue.removeAll { $0.project == project }
        filingNow = true
        let args = ["email", "unsorted", "--project", project, "--json"] + batch.flatMap { ["--file", $0.id] }
        OwnscribeJSON.run(ownscribePath, args) { [weak self] data in
            guard let self else { return }
            self.filingNow = false
            self.filing -= batch.count
            let result = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let failed = (result?["filed"] as? [[String: Any]] ?? []).filter { $0["status"] as? String == "failed" }
            if result == nil {
                for email in batch { self.handledEmails.remove(email.id) }  // back in the Inbox
                self.lastError = "The emails couldn't be filed. They're still in the Inbox."
            } else if !failed.isEmpty {
                self.lastError = "\(failed.count) email\(failed.count == 1 ? "" : "s") couldn't be read: moved or deleted in Mail."
            }
            if self.filingQueue.isEmpty { self.reload() } else { self.fileNext() }
        }
    }

    /// Takes an email off the Inbox; with *sender*, that address is never listed again.
    func skipUnsorted(_ email: InboxEmail, sender: Bool = false) {
        skipUnsorted(unsorted.filter { $0.id == email.id || (sender && $0.fromAddress == email.fromAddress) },
                     sender: sender)
    }

    func skipUnsorted(_ emails: [InboxEmail], sender: Bool = false) {
        guard !emails.isEmpty else { return }
        let gone = Set(emails.map(\.id))
        handledEmails.formUnion(gone)
        unsorted.removeAll { gone.contains($0.id) }
        OwnscribeJSON.run(ownscribePath, ["email", "unsorted", "--json"] + gone.flatMap { ["--skip", $0] }
                                          + (sender ? ["--ignore-sender"] : [])) { _ in }
    }

    /// Mail sync ran: only the unsorted emails may have changed.
    func reloadUnsorted() {
        let waiting = EmailsFile.unsorted(URL(fileURLWithPath: rootPath)).filter { !handledEmails.contains($0.id) }
        if waiting != unsorted { unsorted = waiting }
    }

    // MARK: Checked meetings (Settings › Notes › Quality scores against them)

    /// "2026-11-20 Fri 09.30": the part of a folder's name that a rename keeps.
    static func stamp(_ meetingID: String) -> String {
        (meetingID as NSString).lastPathComponent.components(separatedBy: " – ")[0]
    }

    static func readChecked(_ root: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent(".checked").path)) ?? []
        return Set(names.filter { $0.hasSuffix(".json") && $0 != "results.json" }.map { String($0.dropLast(5)) })
    }

    func isChecked(_ meetingID: String) -> Bool { checkedStamps.contains(Self.stamp(meetingID)) }

    /// Marks a meeting's action items, as they are now, as the right answer (or takes that back).
    func setChecked(_ meetingID: String, _ on: Bool) {
        if on { checkedStamps.insert(Self.stamp(meetingID)) } else { checkedStamps.remove(Self.stamp(meetingID)) }
        OwnscribeJSON.run(ownscribePath, ["score", on ? "--check" : "--uncheck", folder(meetingID).path, "--json"]) {
            [weak self] data in
            guard let self, data == nil else { return }
            self.checkedStamps = Self.readChecked(URL(fileURLWithPath: self.rootPath))
            self.lastError = "Couldn't save that. Update ownscribe with ./install.sh --upgrade."
        }
    }

    /// A checked meeting's list was corrected again: the right answer follows, a moment later.
    private func checkAgain(_ meetingID: String) {
        guard isChecked(meetingID) else { return }
        recheck[meetingID]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isChecked(meetingID) else { return }
            self.setChecked(meetingID, true)
        }
        recheck[meetingID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// An action item the model missed, typed in on the meeting's page. It teaches the next lists.
    func addMissed(_ meeting: MeetingItem, text: String, owner: String?) {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        let today = DigestModel.dayString(Date())
        var item: [String: Any] = ["text": line, "added": true, "touched": today]
        if let owner, !owner.isEmpty { item["owner"] = owner }
        guard let id = ActionsFile.append(folder(meeting.id), item) else {
            tellFailed("Couldn't save that", "“\(line)” wasn't added. Check that your meetings folder is there and that the disk isn't full.")
            return
        }
        let entry = ActionEntry(id: id, text: line, owner: owner, due: nil, dueDate: nil, at: nil, done: false,
                                meetingID: meeting.id, meetingTitle: meeting.title, started: meeting.started,
                                touched: today, added: true)
        actions.insert(entry, at: actions.lastIndex { $0.meetingID == meeting.id }.map { $0 + 1 } ?? actions.count)
        countOpen(meeting.id)
        checkAgain(meeting.id)
    }

    // MARK: Ask and Prepare

    /// Opens what an answer cites: the moment in the call, the email, or where a commitment came from.
    func open(_ source: AskSource) {
        if source.kind == "email" || source.origin == "email" {
            readEmail(at: source.folder)
        } else if source.origin == "typed" {
            let mine = action(Self.suggestionKey(folder: source.folder, id: source.item)).map { owed($0) != .theirs } ?? true
            selection = mine ? Self.actionsID : Self.waitingID
        } else if let start = source.start {
            show(meetingID: source.folder, at: start)
        } else {
            selection = source.folder
            tab = .summary
        }
    }

    /// Opens the one-page prep for a calendar meeting.
    func prepare(_ meeting: CalendarMeeting) {
        preparing = meeting
        selection = Self.prepID
    }

    // MARK: Keeping the lists calm (nothing here closes anything)

    /// Where an open item sits: in the lists, snoozed, gone stale, or from before the fresh start.
    enum Shelf: String { case current, snoozed, stale, older }

    /// Days without a date or a change before an item counts as stale.
    static let staleDays = 60

    /// YYYY-MM-DD from Settings: open items from meetings and emails before it are set aside.
    var freshStart: String? {
        let value = UserDefaults.standard.string(forKey: "freshStart") ?? ""
        return value.isEmpty ? nil : value
    }

    func shelf(_ entry: ActionEntry) -> Shelf {
        let today = DigestModel.dayString(Date())
        if let until = entry.snoozedUntil, until > today { return .snoozed }
        let started = DigestModel.dayString(entry.started)
        if let fresh = freshStart, started < fresh, !entry.kept, !entry.isTyped,
           (entry.touched ?? "") < fresh { return .older }
        if entry.dueDate == nil, owed(entry) != .theirs {
            let last = max(entry.touched ?? "", started)
            let cutoff = DigestModel.dayString(Date().addingTimeInterval(-Double(Self.staleDays) * 86400))
            if last < cutoff { return .stale }
        }
        return .current
    }

    /// Open and in the lists: counted, shown on Home, notified about.
    func isActive(_ entry: ActionEntry) -> Bool { !entry.done && shelf(entry) == .current }

    private func update(_ entry: ActionEntry, _ change: (inout ActionEntry) -> Void) {
        if let i = actions.firstIndex(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            change(&actions[i])
        }
    }

    /// Out of the lists until *date* (nil: back now).
    func snooze(_ entry: ActionEntry, until date: Date?) {
        let value = date.map { DigestModel.dayString($0) }
        guard ActionsFile.setField(folder(entry.meetingID), id: entry.id, "snoozed_until", value) else { return }
        update(entry) {
            $0.snoozedUntil = value
            $0.touched = DigestModel.dayString(Date())
        }
    }

    /// Back into the lists: from stale (counts as a change) or from before the fresh start (kept).
    func bringBack(_ entry: ActionEntry) {
        let dir = folder(entry.meetingID)
        if shelf(entry) == .older {
            guard ActionsFile.setField(dir, id: entry.id, "kept", true) else { return }
            update(entry) { $0.kept = true }
        }
        let today = DigestModel.dayString(Date())
        _ = ActionsFile.setField(dir, id: entry.id, "touched", today)
        _ = ActionsFile.setField(dir, id: entry.id, "snoozed_until", nil)
        update(entry) {
            $0.touched = today
            $0.snoozedUntil = nil
        }
    }

    /// Snooze choices: tomorrow, next Monday, in two weeks, next month.
    static var snoozeChoices: [(String, Date)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let monday = cal.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)
            ?? today
        return [("Tomorrow", cal.date(byAdding: .day, value: 1, to: today) ?? today),
                ("Next Monday", monday),
                ("In Two Weeks", cal.date(byAdding: .day, value: 14, to: today) ?? today),
                ("Next Month", cal.date(byAdding: .month, value: 1, to: today) ?? today)]
    }

    /// Moves an item to a project ("" = no project) for this item only.
    func setItemProject(_ entry: ActionEntry, _ project: String) {
        guard ActionsFile.setField(folder(entry.meetingID), id: entry.id, "project", project) else { return }
        if let i = actions.firstIndex(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            actions[i].project = project
            actions[i].touched = DigestModel.dayString(Date())
        }
    }

    /// "Blocked by": this item waits for another one (nil clears it).
    func setBlockedBy(_ entry: ActionEntry, _ other: ActionEntry?) {
        let value = other?.key ?? ""
        guard ActionsFile.setField(folder(entry.meetingID), id: entry.id, "blocked_by", value) else { return }
        if let i = actions.firstIndex(where: { $0.id == entry.id && $0.meetingID == entry.meetingID }) {
            actions[i].blockedBy = other?.key
            actions[i].touched = DigestModel.dayString(Date())
        }
    }

    /// The item this one waits for, if it's still on the list.
    func blocker(of entry: ActionEntry) -> ActionEntry? {
        entry.blockedBy.flatMap { action($0) }
    }

    /// "Not a commitment": hidden everywhere, and kept hidden when the meeting's list is written again.
    func dismissItem(_ entry: ActionEntry) {
        guard ActionsFile.setField(folder(entry.meetingID), id: entry.id, "dismissed", true) else { return }
        actions.removeAll { $0.id == entry.id && $0.meetingID == entry.meetingID }
        countOpen(entry.meetingID)
        checkAgain(entry.meetingID)
    }

    // MARK: Closing the loop

    static func suggestionKey(folder: String, id: String) -> String {
        (folder as NSString).lastPathComponent + "|" + id
    }

    func suggestion(for entry: ActionEntry) -> Suggestion? {
        entry.done || suggestions.isEmpty ? nil : suggestions[Self.suggestionKey(folder: entry.meetingID, id: entry.id)]
    }

    /// Asks ownscribe which open items a later meeting or email seems to settle. Changes nothing.
    func refreshSuggestions() {
        OwnscribeJSON.run(ownscribePath, ["commitments", "suggest", "--json"]) { [weak self] data in
            guard let self, let data,
                  let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
            var found: [String: Suggestion] = [:]
            for row in rows {
                guard let folder = row["folder"] as? String, let id = row["id"] as? String else { continue }
                found[Self.suggestionKey(folder: folder, id: id)] = Suggestion(
                    folder: folder, itemID: id, evidence: row["evidence"] as? String ?? "",
                    sourceKind: row["source_kind"] as? String ?? "", sourceRef: row["source_ref"] as? String ?? "",
                    sourceTitle: row["source_title"] as? String ?? "", sourceDate: row["source_date"] as? String ?? "")
            }
            // A notification for each suggestion not seen before ("Priya's email may settle …").
            let seenKey = "suggestionsSeen"
            var seen = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
            for (key, suggestion) in found where !seen.contains(key + "|" + suggestion.sourceRef) {
                seen.insert(key + "|" + suggestion.sourceRef)
                if let entry = self.actions.first(where: { Self.suggestionKey(folder: $0.meetingID, id: $0.id) == key }) {
                    let from = suggestion.sourceKind == "email" ? "An email (\(suggestion.sourceTitle))"
                                                                : "“\(suggestion.sourceTitle)”"
                    self.notify?("Looks done?", "\(from) may settle “\(entry.text)”. Open TeamsWatcher to mark it done.")
                }
            }
            UserDefaults.standard.set(Array(seen.suffix(2000)), forKey: seenKey)
            if self.suggestions != found { self.suggestions = found }
        }
    }

    /// "No, not done": hidden for this piece of evidence.
    func rejectSuggestion(_ entry: ActionEntry) {
        let key = Self.suggestionKey(folder: entry.meetingID, id: entry.id)
        guard let suggestion = suggestions[key] else { return }
        suggestions.removeValue(forKey: key)
        OwnscribeJSON.run(ownscribePath, ["commitments", "reject", suggestion.folder, suggestion.itemID,
                                          suggestion.sourceRef]) { _ in }
    }

    /// Opens the meeting or email a suggestion came from.
    func openSuggestionSource(_ suggestion: Suggestion) {
        if suggestion.sourceKind == "email" {
            readEmail(at: suggestion.sourceRef)
        } else if let meeting = meetings.first(where: {
            $0.folder.lastPathComponent == URL(fileURLWithPath: suggestion.sourceRef).lastPathComponent }) {
            selection = meeting.id
            tab = .summary
        }
    }

    /// A short, friendly nudge for something someone owes you, to edit and send yourself.
    func nudgeText(_ entry: ActionEntry) -> String {
        let name = (entry.owner ?? "").split(separator: " ").first.map(String.init) ?? "there"
        let day = DateFormatter.localizedString(from: entry.started, dateStyle: .medium, timeStyle: .none)
        let source = entry.isEmail ? "your email on \(day)" : entry.isMeeting ? "our \(entry.meetingTitle) on \(day)"
                                                                            : "\(day)"
        var text = "Hi \(name),\n\nJust checking in on this one from \(source): \(entry.text)."
        if let due = entry.dueDate ?? entry.due { text += " We'd said \(DueText.day(due))." }
        text += " Is anything holding it up, or anything you need from me?\n\nThanks"
        return text
    }

    func draftNudge(_ entry: ActionEntry) {
        let alert = NSAlert()
        alert.messageText = "Nudge \(entry.owner ?? "them")"
        alert.informativeText = "Edit it, then copy it into Outlook or Teams. TeamsWatcher doesn't send anything."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 160))
        let view = NSTextView(frame: scroll.bounds)
        view.string = nudgeText(entry)
        view.font = NSFont.systemFont(ofSize: 13)
        view.isRichText = false
        view.autoresizingMask = [.width]
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Copy")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(view.string, forType: .string)
    }

    /// Opens where an item came from: the moment in the call, the email, or nothing for typed items.
    func openSource(_ entry: ActionEntry) {
        if entry.isEmail {
            readEmail(at: entry.meetingID)
        } else if entry.isMeeting {
            if let at = entry.at { show(meetingID: entry.meetingID, at: at) } else { selection = entry.meetingID; tab = .summary }
        }
    }

    /// Shows a filed email in TeamsWatcher's reader (or Mail, if it isn't in the list).
    func readEmail(at folder: String) {
        let path = URL(fileURLWithPath: folder).standardizedFileURL.path
        if let email = emails.first(where: { $0.folder.standardizedFileURL.path == path }) {
            readingEmail = email
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: folder).appendingPathComponent("message.eml"))
        }
    }

    /// Where an item came from, in a few words.
    func sourceLabel(_ entry: ActionEntry, format: DateFormatter) -> String {
        let day = format.string(from: entry.started)
        if entry.isTyped { return "Added by you · \(day)" }
        if entry.isEmail { return "Email from \(entry.sender ?? "someone") · \(day)" }
        return "\(entry.meetingTitle) · \(day)"
    }

    /// Emails dropped on the window or chosen: ask which project, then file them.
    func fileEmails(_ urls: [URL], project: String = "") {
        guard !urls.isEmpty else { return }
        pendingEmailProject = project.isEmpty ? (projectFilter ?? "") : project
        pendingEmails = urls
    }

    func chooseEmailsToFile(project: String = "") {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "eml") ?? .data]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose emails saved as .eml. You can also drag emails straight from Outlook or Mail onto the window."
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        fileEmails(panel.urls, project: project)
    }

    /// Runs `ownscribe email import` and says what happened, duplicates included.
    func importEmails(_ urls: [URL], project: String, extract: Bool) {
        pendingEmails = []
        guard busyMessage == nil else {
            lastError = "Wait for “\(busyMessage ?? "")” to finish, then try again."
            return
        }
        busyMessage = extract ? "Reading \(urls.count) email\(urls.count == 1 ? "" : "s") for commitments…"
                              : "Filing \(urls.count) email\(urls.count == 1 ? "" : "s")…"
        var args = ["email", "import"] + urls.map(\.path) + ["--json"]
        if !project.isEmpty { args += ["--project", project] }
        if !extract { args.append("--no-extract") }
        OwnscribeJSON.run(ownscribePath, args) { [weak self] data in
            guard let self else { return }
            self.busyMessage = nil
            guard let data else {
                self.lastError = "The emails couldn't be filed. Check that ownscribe is installed."
                return
            }
            var counts: [String: Int] = [:]
            var items = 0
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let status = object["status"] as? String else { continue }
                counts[status, default: 0] += 1
                items += object["items"] as? Int ?? 0
            }
            var parts: [String] = []
            if let n = counts["added"] { parts.append("\(n) added") }
            if items > 0 { parts.append("\(items) new commitment\(items == 1 ? "" : "s") found") }
            if let n = counts["updated"] {
                parts.append("\(n) newer email\(n == 1 ? "" : "s") in a thread already in: the thread was updated")
            }
            if let n = counts["older"] { parts.append("\(n) older than the version already in, skipped") }
            if let n = counts["duplicate"] { parts.append("\(n) already in (the same email), skipped") }
            if let n = counts["copy"] { parts.append("\(n) looked like a copy of one already in, skipped") }
            if let n = counts["unsupported"] { parts.append("\(n) not an .eml file") }
            if let n = counts["failed"] { parts.append("\(n) couldn't be read") }
            let alert = NSAlert()
            alert.messageText = "Emails filed"
            alert.informativeText = parts.joined(separator: "\n") + "\n\nThe originals weren't moved."
            alert.runModal()
            self.reload()
        }
    }

    /// Adds a typed commitment, then reloads the lists.
    func addTyped(text: String, owner: String?, project: String?, dueDate: String?) {
        let root = URL(fileURLWithPath: rootPath)
        guard TypedCommitments.add(root: root, text: text, owner: owner, project: project, dueDate: dueDate) != nil
        else {
            tellFailed("Couldn't save that", "“\(text)” wasn't added. Check that your meetings folder is there and that the disk isn't full.")
            return
        }
        reload()
    }

    /// Everyone action items have been given to, most items first.
    var actionOwners: [String] {
        let counts = Dictionary(grouping: actions.compactMap(\.owner).filter { !$0.isEmpty }, by: { $0 })
        return counts.sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
            .map(\.key)
    }

    /// Drag to reorder one meeting's action items: *visible* in their new order.
    func reorderActions(meetingID: String, _ visible: [ActionEntry]) {
        guard ActionsFile.reorder(folder(meetingID), ids: visible.map(\.id)) else { return }
        let positions = actions.indices.filter { i in visible.contains { $0.id == actions[i].id && $0.meetingID == meetingID } }
        for (slot, entry) in zip(positions, visible) { actions[slot] = entry }
    }

    /// ⌘[ and ⌘]: the meeting before or after the selected one in the list.
    func selectAdjacent(_ step: Int) {
        let list = filtered
        guard let current = list.firstIndex(where: { $0.id == selection }) else {
            selection = list.first?.id
            return
        }
        let next = current + step
        if list.indices.contains(next) { selection = list[next].id }
    }

    func show(meetingID: String, at seconds: Double?) {
        selection = meetingID
        tab = .transcript
        scrollTarget = seconds
    }

    func askModel(for meeting: MeetingItem) -> AskModel {
        if let model = askModels[meeting.id] { return model }
        let model = AskModel()
        model.ownscribePath = ownscribePath
        model.folder = meeting.id
        model.openSource = { [weak self] in self?.open($0) }
        askModels[meeting.id] = model
        return model
    }

    func speakersModel(for meeting: MeetingItem) -> SpeakersModel {
        if let model = speakersModels[meeting.id] { return model }
        let model = SpeakersModel()
        model.ownscribePath = ownscribePath
        model.onSaved = { [weak self] _ in
            self?.speakersModels[meeting.id] = nil
            self?.reload()
        }
        model.load(folder: meeting.id)
        speakersModels[meeting.id] = model
        return model
    }

    /// Makes *old* the same person as *new* in every meeting, action item and remembered voice.
    func mergePeople(_ old: String, into new: String) {
        run(["people", "merge", old, new], message: "Merging \(old) into \(new)…") { [weak self] in
            guard let self else { return }
            self.speakersModels = [:]
            self.insights.refresh(self.ownscribePath)
            self.revision += 1
        }
    }

    /// Runs ownscribe in the background, then reloads. With *follow*, stays on that meeting
    /// even if ownscribe renamed its folder (Create Summary retitles it).
    func run(_ args: [String], message: String, follow: MeetingItem? = nil, then done: (() -> Void)? = nil) {
        guard busyMessage == nil else {
            lastError = "Wait for “\(busyMessage ?? "")” to finish, then try again."
            return
        }
        guard FileManager.default.isExecutableFile(atPath: ownscribePath) else {
            lastError = "ownscribe wasn't found at \(ownscribePath)."
            return
        }
        busyMessage = message
        lastError = nil
        let before = Set(meetings.map(\.id))
        let path = ownscribePath
        // A meeting renamed since the list was read (Review Older Meetings adds topics): use its new folder.
        let root = rootPath
        let args = args.map { arg in
            arg.hasPrefix(root) && !FileManager.default.fileExists(atPath: arg) ? folder(arg).path : arg
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = shellPath
            process.environment = env
            let errors = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            process.standardInput = FileHandle.nullDevice
            var detail = ""
            var failed = false
            do {
                try process.run()
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                detail = String(decoding: data, as: UTF8.self)
                failed = process.terminationStatus != 0
            } catch {
                detail = error.localizedDescription
                failed = true
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busyMessage = nil
                if failed {
                    let lines = detail.split(separator: "\n").map(String.init)
                        .filter { !$0.hasPrefix("  ") && !$0.hasPrefix("Traceback") }
                    let tail = lines.suffix(2).joined(separator: " ").replacingOccurrences(of: "Error: ", with: "")
                    self.lastError = "\(message.replacingOccurrences(of: "…", with: "")) didn't work"
                        + (tail.isEmpty ? "." : ": \(tail)")
                    log("Command failed: ownscribe \(args.joined(separator: " ")): \(detail.suffix(800))")
                }
                self.revision += 1
                self.reload { [weak self] in
                    done?()
                    guard let self, let follow, !self.meetings.contains(where: { $0.id == follow.id }) else { return }
                    let sameTime = self.meetings.filter { $0.started == follow.started }
                    if let moved = sameTime.first(where: { !before.contains($0.id) }) ?? sameTime.first {
                        self.selection = moved.id
                    }
                }
            }
        }
    }
}

/// Where playback is, updated a few times a second. Kept apart from AudioPlayback so only
/// the playback bar and the transcript redraw as it moves, not the whole meeting page.
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
}

final class AudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playing = false
    @Published var folder: URL?
    /// 1, 1.25, 1.5 or 2.
    @Published var rate: Float = 1 { didSet { player?.rate = rate } }
    let clock = PlaybackClock()
    private var player: AVAudioPlayer?
    private var ticker: Timer?
    private var snippetObserver: NSObjectProtocol?

    override init() {
        super.init()
        snippetObserver = NotificationCenter.default.addObserver(forName: SnippetPlayer.willPlay, object: nil,
                                                                 queue: .main) { [weak self] _ in
            if self?.playing == true { self?.pause() }
        }
    }

    /// Opens *url* (if it isn't open already) without playing it.
    @discardableResult
    func load(_ url: URL) -> AVAudioPlayer? {
        if player?.url != url {
            stop()
            player = try? AVAudioPlayer(contentsOf: url)
            player?.enableRate = true
            player?.rate = rate
            player?.delegate = self
            player?.prepareToPlay()
            folder = url.deletingLastPathComponent()
            clock.duration = player?.duration ?? 0
            clock.time = 0
        }
        return player
    }

    /// Plays from a second before *seconds*, so the line starts cleanly.
    func play(_ url: URL, at seconds: Double) {
        guard let player = load(url) else { return }
        player.currentTime = min(max(0, seconds - 1), player.duration)
        resume()
    }

    func toggle() {
        guard let player else { return }
        if player.isPlaying { pause() } else { resume() }
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        player.currentTime = min(max(0, seconds), player.duration)
        clock.time = player.currentTime
    }

    func skip(_ seconds: Double) { seek(to: (player?.currentTime ?? 0) + seconds) }

    private func resume() {
        guard let player else { return }
        player.rate = rate
        player.play()
        playing = true
        clock.time = player.currentTime
        ticker?.invalidate()
        ticker = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let player = self.player else { return }
            self.clock.time = player.currentTime
        }
        RunLoop.main.add(ticker!, forMode: .common)
    }

    func pause() {
        player?.pause()
        playing = false
        ticker?.invalidate()
        ticker = nil
        if let player { clock.time = player.currentTime }
    }

    func stop() {
        player?.stop()
        playing = false
        ticker?.invalidate()
        ticker = nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        pause()
        clock.time = player.duration
    }

    /// Lets go of the file, so it is read again next time (after its audio was changed).
    func release() {
        stop()
        player = nil
        folder = nil
        clock.time = 0
        clock.duration = 0
    }
}

/// Under the meeting when its audio was kept: play/pause, back and forward 15 seconds, a
/// slider to scrub through the call, where you are, and the speed.
struct PlaybackBar: View {
    @ObservedObject var audio: AudioPlayback
    @ObservedObject var clock: PlaybackClock
    let url: URL
    /// Who spoke when, and bookmarks and action items, drawn as a strip over the controls.
    var segments: [SpeakerSegment] = []
    var pins: [TimelinePin] = []
    @State private var dragging: Double?
    @State private var fileDuration: Double = 0

    private var isMine: Bool { audio.folder?.path == url.deletingLastPathComponent().path }
    private var duration: Double { isMine && clock.duration > 0 ? clock.duration : fileDuration }
    private var time: Double { dragging ?? (isMine ? clock.time : 0) }

    var body: some View {
        VStack(spacing: 4) {
            if !segments.isEmpty || !pins.isEmpty {
                SpeakerTimeline(segments: segments, pins: pins, duration: max(duration, 1), time: time,
                                seek: { target in
                                    audio.load(url)
                                    audio.seek(to: target)
                                },
                                play: { target in audio.play(url, at: target) })
            }
            controls
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .onAppear {
            fileDuration = (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button { audio.load(url); audio.skip(-15) } label: { Image(systemName: "gobackward.15").accessibilityLabel("Back 15 seconds") }
                .help("Back 15 seconds")
            Button {
                if isMine { audio.toggle() } else { audio.play(url, at: 1) }
            } label: {
                Image(systemName: isMine && audio.playing ? "pause.fill" : "play.fill")
                    .frame(width: 18)
            }
            .help(isMine && audio.playing ? "Pause" : "Play")
            Button { audio.load(url); audio.skip(15) } label: { Image(systemName: "goforward.15").accessibilityLabel("Forward 15 seconds") }
                .help("Forward 15 seconds")
            Text(clockString(time)).monospacedDigit().foregroundColor(.secondary)
                .frame(minWidth: 44, alignment: .trailing)
            Slider(value: Binding(get: { time }, set: { dragging = $0 }),
                   in: 0...max(duration, 1)) { editing in
                guard !editing, let target = dragging else { return }
                audio.load(url)
                audio.seek(to: target)
                dragging = nil
            }
            .accessibilityLabel("Position in the recording")
            Text(clockString(duration)).monospacedDigit().foregroundColor(.secondary)
                .frame(minWidth: 44, alignment: .leading)
            Menu {
                ForEach([Float(1), 1.25, 1.5, 2], id: \.self) { speed in
                    Button { audio.rate = speed } label: {
                        if audio.rate == speed { Label(speedLabel(speed), systemImage: "checkmark") }
                        else { Text(speedLabel(speed)) }
                    }
                }
            } label: {
                Text(speedLabel(audio.rate)).monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Playback speed")
        }
    }

    private func speedLabel(_ speed: Float) -> String {
        speed == 1 ? "1×" : String(format: "%g×", speed)
    }
}

/// The transcript document with the line being played highlighted.
struct PlayingTranscript: View {
    @ObservedObject var clock: PlaybackClock
    /// This meeting's recording is the one loaded, and whether it's playing.
    let loaded: Bool
    let playing: Bool
    let text: NSAttributedString
    let contentKey: String
    var scrollRequest: (location: Int, id: UUID)?
    var onLink: ((URL) -> Void)?
    var selectionMenu: ((NSAttributedString) -> [NSMenuItem])?

    var body: some View {
        DocumentText(text: text, contentKey: contentKey, scrollRequest: scrollRequest, onLink: onLink,
                     selectionMenu: selectionMenu, playhead: loaded && (playing || clock.time > 0) ? clock.time : nil,
                     followPlayhead: playing)
    }
}

// MARK: - Views

/// Each page has its own heading, so the title isn't shown again above it (it still names the window
/// in the Window menu and Mission Control).
private struct NoToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        // Without the title, the toolbar's buttons need a spacer (macOS 26) to stay on the right.
        if #available(macOS 26, *) { content.toolbar(removing: .title) } else { content }
    }
}

/// What the sidebar shows, apart from the meetings themselves.
struct SidebarState: Equatable {
    var selection: String?
    var live = false
    var liveTitle: String?
    var liveStarted: Date?
    var preparing: String?
    var inbox = 0, iOwe = 0, waiting = 0
    var stillSearching = false
    /// Changes when the list of meetings does.
    var list: LibraryModel.FilterKey
    var kind: String
    var grouping: String
    /// "Today" and "Yesterday" move on at midnight.
    var day: Date
}

/// The sidebar's list. It doesn't watch the model: comparing hundreds of rows on every change anywhere
/// in the app made each click wait, so it's only redrawn when `state` is different.
struct SidebarList: View, Equatable {
    let model: LibraryModel
    let state: SidebarState
    let groups: [(String, [MeetingItem])]
    /// Sidebar sections the user collapsed, one name per line.
    @AppStorage("sidebarCollapsed") private var collapsedGroups = ""

    private var collapsed: Set<String> { Set(collapsedGroups.split(separator: "\n").map(String.init)) }

    static func == (a: SidebarList, b: SidebarList) -> Bool { a.model === b.model && a.state == b.state }

    var body: some View {
        List(selection: Binding(get: { state.selection }, set: { model.selection = $0 })) {
            if state.live {
                Label {
                    HStack {
                        Text(state.liveTitle.map { "Live now · \($0)" } ?? "Live now")
                            .fontWeight(.semibold).lineLimit(1)
                        Spacer()
                        if let started = state.liveStarted {
                            Text(timerInterval: started...Date.distantFuture, countsDown: false)
                                .monospacedDigit().font(.ui(.caption))
                        }
                    }
                    .foregroundColor(state.selection == LibraryModel.liveID ? .white : .red)
                } icon: {
                    Image(systemName: "record.circle").foregroundColor(state.selection == LibraryModel.liveID ? .white : .red)
                        .symbolEffect(.pulse, options: .repeating)
                }
                .tag(LibraryModel.liveID)
                .listRowBackground(RoundedRectangle(cornerRadius: 6).fill(state.selection == LibraryModel.liveID ? Color.red : Color.red.opacity(0.12)).padding(.horizontal, 8))
            }
            Section {
                Label("Home", systemImage: "house").tag(LibraryModel.homeID)
                if let title = state.preparing {
                    Label("Before \(title)", systemImage: "doc.text.magnifyingglass").lineLimit(1)
                        .tag(LibraryModel.prepID)
                        .help("What you owe these people, what they owe you, and what's still open")
                }
                Label {
                    HStack {
                        Text("Inbox")
                        Spacer()
                        let waiting = state.inbox
                        if waiting > 0 {
                            Text("\(waiting)")
                                .font(.ui(.caption).weight(.semibold)).monospacedDigit()
                                .foregroundColor(Theme.warnText)
                                .padding(.horizontal, 7)
                                .background(Capsule().fill(Theme.amber.opacity(0.2)))
                                    .accessibilityLabel("\(waiting) to sort")
                        }
                    }
                } icon: {
                    Image(systemName: "tray")
                }
                .tag(LibraryModel.reviewID)
                .help("Everything to sort: new items, things that look done, emails with no project, voices to name")
                Label("Ask", systemImage: "sparkle.magnifyingglass").tag(LibraryModel.askAllID)
                    .help("Ask about your calls, emails and commitments")
                Label {
                    HStack {
                        Text("I Owe")
                        Spacer()
                        if state.iOwe > 0 {
                            Text("\(state.iOwe)").foregroundColor(.secondary).monospacedDigit()
                        }
                    }
                } icon: {
                    Image(systemName: "checklist")
                }
                .tag(LibraryModel.actionsID)
                .help("What you owe, from calls and typed in (⌃⌥T adds one)")
                Label {
                    HStack {
                        Text("Waiting On")
                        Spacer()
                        if state.waiting > 0 {
                            Text("\(state.waiting)").foregroundColor(.secondary).monospacedDigit()
                        }
                    }
                } icon: {
                    Image(systemName: "hourglass")
                }
                .tag(LibraryModel.waitingID)
                .help("What other people owe you")
            }
            Section {
                Label("People", systemImage: "person.2").tag(LibraryModel.peopleID)
                Label("Project Status", systemImage: "folder.badge.gearshape").tag(LibraryModel.projectID)
            }
            ForEach(groups, id: \.0) { name, items in
                // The whole header row opens and closes the group, with the arrow always showing on the
                // left (the system's own arrow only appears on hover, at the far right, over the count).
                let open = !collapsed.contains(name)
                Section {
                    if open {
                        ForEach(items) { meeting in
                            MeetingRow(meeting: meeting, duration: model.entry(meeting.id)?.duration)
                                .tag(meeting.id)
                                .contextMenu { MeetingContextMenu(model: model, meeting: meeting) }
                        }
                    }
                } header: {
                    Button {
                        var set = collapsed
                        if NSEvent.modifierFlags.contains(.option) {  // like Finder: all groups at once
                            set = open ? Set(groups.map(\.0)) : []
                        } else if open { set.insert(name) } else { set.remove(name) }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            collapsedGroups = set.sorted().joined(separator: "\n")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .rotationEffect(.degrees(open ? 90 : 0))
                                .frame(width: 10)
                            Text(name)
                            Spacer()
                            Text("\(items.count)").monospacedDigit()
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(open ? "Collapse \(name) (⌥-click: all)" : "Expand \(name) (⌥-click: all)")
                }
            }
            if state.stillSearching {
                Text("Searching transcripts…").font(.ui(.caption)).foregroundColor(.secondary)
            }
        }
        .listStyle(.sidebar)
        .listItemTint(Theme.accent)
        .onDeleteCommand {
            if let meeting = model.selectedMeeting { model.moveToTrash(meeting) }
        }
    }
}

struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @StateObject private var audio = AudioPlayback()

    private static let monthFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        return f
    }()

    var body: some View {
        NavigationSplitView {
            SidebarList(model: model, state: sidebarState, groups: groups)
                .equatable()
            .safeAreaInset(edge: .top) { projectBar }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let settings = model.settings {
                    SettingsRow(settings: settings, selected: model.selection == LibraryModel.settingsID) {
                        model.selection = LibraryModel.settingsID
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 420)
        } detail: {
            Group {
            if model.selection == LibraryModel.liveID {
                if model.liveActive, let liveView = model.liveView {
                    VStack(spacing: 0) {
                        if let title = model.liveTitle {
                            BriefCard(ownscribePath: model.ownscribePath, title: title,
                                      before: model.liveStarted ?? Date()) { folder, at in
                                if let at { model.show(meetingID: folder, at: at) } else { model.selection = folder }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                        }
                        liveView()
                    }
                } else {
                    VStack(spacing: 8) {
                        Text("The call has ended.").font(.ui(.headline))
                        Text("It appears in the list once it's transcribed.").foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if model.selection == LibraryModel.homeID || model.selection == LibraryModel.todayID {
                HomeView(model: model, insights: model.insights)
            } else if model.selection == LibraryModel.actionsID {
                ActionItemsView(model: model, mode: .mine)
            } else if model.selection == LibraryModel.waitingID {
                ActionItemsView(model: model, mode: .theirs)
            } else if model.selection == LibraryModel.askAllID {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Ask").font(.ui(.title2).bold()).padding(16)
                    Divider()
                    AskView(model: model.askAll)
                }
            } else if model.selection == LibraryModel.reviewID {
                InboxView(model: model, openSettings: model.openSettings)
            } else if model.selection == LibraryModel.prepID {
                PrepView(model: model)
            } else if model.selection == LibraryModel.peopleID {
                PeopleView(model: model, insights: model.insights)
            } else if model.selection == LibraryModel.projectID {
                ProjectStatusView(model: model, insights: model.insights)
            } else if model.selection == LibraryModel.settingsID {
                model.settingsView?().scrollContentBackground(.hidden)
            } else if let meeting = model.selectedMeeting {
                MeetingDetailView(model: model, audio: audio, meeting: meeting)
            } else if model.meetings.isEmpty {
                EmptyState(symbol: "waveform.badge.mic", title: "No meetings yet",
                           detail: "Calls in Teams, Zoom or Webex are recorded and transcribed on their own. "
                               + "You can also import a recording or drop audio and video files here.",
                           action: ("Import Recording…", { model.chooseFilesToImport(memo: false) }))
            } else {
                EmptyState(symbol: "sidebar.left", title: "Choose a meeting",
                           detail: "Or press ⌃⇧Space in any app to search everything that was said.")
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
            .navigationTitle(pageTitle)
            .modifier(NoToolbarTitle())
            .toolbar {
                if #available(macOS 26, *) { ToolbarSpacer(.flexible) }
                ToolbarItem {
                    Menu {
                        Button("Import Recording…") { model.chooseFilesToImport(memo: false) }
                        Button("Import Voice Memo…") { model.chooseFilesToImport(memo: true) }
                    } label: {
                        Image(systemName: "square.and.arrow.down").accessibilityLabel("Import")
                    }
                    .help("Transcribe and summarize an audio or video file. You can also drop files on this window.")
                    .disabled(model.busyMessage != nil)
                }
                ToolbarItem {
                    Button { model.reload() } label: { Image(systemName: "arrow.clockwise").accessibilityLabel("Reload the meetings") }
                        .help("Reload the meetings")
                }
            }
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search meetings")
        .onAppear { model.releaseAudio = { [weak audio] in audio?.release() } }
        .sheet(isPresented: Binding(get: { !model.pendingEmails.isEmpty },
                                    set: { if !$0 { model.pendingEmails = [] } })) {
            EmailFilingSheet(model: model)
        }
        .sheet(item: $model.readingEmail) { email in
            VStack(spacing: 0) {
                EmailReader(model: model, email: email)
                Divider()
                HStack {
                    Spacer()
                    Button("Close") { model.readingEmail = nil }.keyboardShortcut(.cancelAction)
                }
                .padding(10)
            }
            .frame(width: 780, height: 640)
        }
        .frame(minWidth: 860, minHeight: 520)
    }

    /// For the window's title: what's on screen, in the Window menu and Mission Control too.
    private var pageTitle: String {
        if let page = AppDelegate.pages.first(where: { $0.id == model.selection }) { return page.title }
        switch model.selection {
        case LibraryModel.liveID: return "Live Call"
        case LibraryModel.settingsID: return "Settings"
        case LibraryModel.prepID: return "Prepare"
        default: return model.selectedMeeting?.title ?? "TeamsWatcher"
        }
    }

    /// "All meetings ▾": show one project's meetings, here and on the People and Project Status pages.
    private var projectBar: some View {
        let projects = model.knownProjects
        return HStack(spacing: 10) {
            if !projects.isEmpty {
                    Menu {
                        Button("All Meetings") { model.projectFilter = nil }
                        Divider()
                        ForEach(projects, id: \.self) { name in
                            Button(name) { model.projectFilter = name }
                        }
                        Divider()
                        Button("No Project") { model.projectFilter = "" }
                    } label: {
                        Label(model.projectFilter.map { $0.isEmpty ? "No project" : $0 } ?? "All meetings",
                              systemImage: "folder")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
            }
            Spacer()
            Menu {
                Picker("Group By", selection: $grouping) {
                    Text("Date").tag("date")
                    Text("Project").tag("project")
                    Text("Type").tag("type")
                }
                .pickerStyle(.inline)
                Divider()
                Picker("Show", selection: $kindFilter) {
                    Text("All Meetings").tag("all")
                    Text("Calls").tag("call")
                    Text("In Person").tag("room")
                    Text("Voice Memos").tag("memo")
                }
                .pickerStyle(.inline)
                Divider()
                Button("Expand All") { collapsedGroups = "" }
                Button("Collapse All") { collapsedGroups = groups.map(\.0).joined(separator: "\n") }
            } label: {
                Image(systemName: kindFilter == "all" ? "line.3.horizontal.decrease.circle"
                                                      : "line.3.horizontal.decrease.circle.fill")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Group and filter the meetings")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(.bar)  // rows scroll under it, not through it
    }

    /// Sidebar sections the user collapsed, one name per line.
    @AppStorage("sidebarCollapsed") private var collapsedGroups = ""
    /// How meetings are grouped: "date", "project" or "type".
    @AppStorage("sidebarGrouping") private var grouping = "date"
    /// Which meetings are listed: "all", "call", "room" or "memo".
    @AppStorage("sidebarKind") private var kindFilter = "all"

    private var sidebarState: SidebarState {
        SidebarState(selection: model.selection, live: model.liveActive && model.liveView != nil,
                     liveTitle: model.liveTitle, liveStarted: model.liveStarted,
                     preparing: model.preparing.flatMap { $0.end > Date() ? $0.title : nil },
                     inbox: model.inbox.count, iOwe: model.openIOweCount, waiting: model.openWaitingCount,
                     stillSearching: !model.searchText.isEmpty && !model.indexReady,
                     list: model.filterKey, kind: kindFilter, grouping: grouping,
                     day: Calendar.current.startOfDay(for: Date()))
    }

    /// The groups as last worked out, and what for.
    private final class GroupCache {
        var key: SidebarState?
        var groups: [(String, [MeetingItem])] = []
    }
    @State private var groupCache = GroupCache()

    private var groups: [(String, [MeetingItem])] {
        // Only the list, how it's grouped and the day matter here.
        let key = SidebarState(list: model.filterKey, kind: kindFilter, grouping: grouping,
                               day: Calendar.current.startOfDay(for: Date()))
        if groupCache.key != key {
            groupCache.groups = makeGroups()
            groupCache.key = key
        }
        return groupCache.groups
    }

    private func makeGroups() -> [(String, [MeetingItem])] {
        var meetings = model.filtered
        if kindFilter != "all" { meetings = meetings.filter { $0.kind == kindFilter } }
        let key: (MeetingItem) -> String
        switch grouping {
        case "project":
            key = { meeting in
                let project = model.entry(meeting.id)?.project ?? ""
                return project.isEmpty ? "No Project" : project
            }
        case "type":
            key = { $0.kind == "room" ? "In Person" : $0.kind == "memo" ? "Voice Memos" : "Calls" }
        default:
            key = { Self.dateGroup($0.started) }
        }
        var order: [String] = []
        var map: [String: [MeetingItem]] = [:]
        for meeting in meetings {
            let k = key(meeting)
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(meeting)
        }
        if grouping == "project" {
            order.sort { a, b in
                if a == "No Project" { return false }
                if b == "No Project" { return true }
                return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            }
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    /// Today, Yesterday, This Week, Last Week, then the month ("October 2026").
    static func dateGroup(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if let week = calendar.dateInterval(of: .weekOfYear, for: now) {
            if week.contains(date) { return "This Week" }
            if let last = calendar.date(byAdding: .day, value: -7, to: week.start),
               date >= last, date < week.start { return "Last Week" }
        }
        return monthFormat.string(from: date)
    }
}

struct MeetingRow: View {
    let meeting: MeetingItem
    /// Seconds, from the meetings index (nil until it's built).
    var duration: Double? = nil

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d · h:mm a"
        return f
    }()

    /// "42 min", "1 h 05".
    static func length(_ seconds: Double?) -> String? {
        guard let seconds, seconds >= 60 else { return nil }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : String(format: "%d h %02d", minutes / 60, minutes % 60)
    }

    /// "Mon 19 · 2:05 PM · 42 min · 2 voices to name": the one thing that needs you, if any.
    static func subtitle(_ meeting: MeetingItem, duration: Double? = nil) -> String {
        var parts = [format.string(from: meeting.started)]
        if let length = length(duration) { parts.append(length) }
        if meeting.unnamed > 0 {
            parts.append(meeting.unnamed == 1 ? "1 voice to name" : "\(meeting.unnamed) voices to name")
        } else if meeting.openActions > 0 {
            parts.append(meeting.openActions == 1 ? "1 action item" : "\(meeting.openActions) action items")
        } else if !meeting.hasSummary {
            parts.append("no summary")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Label {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.title).lineLimit(1)
                    Text(subtitleLine)
                        .font(.ui(.caption))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                badge
            }
        } icon: {
            Image(systemName: meeting.kindSymbol).foregroundColor(.secondary).help(meeting.kindLabel)
        }
        .padding(.vertical, 2)
    }

    private var subtitleLine: String {
        var parts = [Self.format.string(from: meeting.started)]
        if let length = Self.length(duration) { parts.append(length) }
        if !meeting.hasSummary && meeting.unnamed == 0 && meeting.openActions == 0 { parts.append("no summary") }
        return parts.joined(separator: " · ")
    }

    /// What needs you: voices to name (orange), else open action items (a count).
    @ViewBuilder private var badge: some View {
        if meeting.unnamed > 0 {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .foregroundColor(.orange)
                .help(meeting.unnamed == 1 ? "1 voice to name" : "\(meeting.unnamed) voices to name")
        } else if meeting.openActions > 0 {
            Text("\(meeting.openActions)")
                .font(.ui(.caption2).weight(.semibold))
                .monospacedDigit()
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.orange.opacity(0.85)))
                .help(meeting.openActions == 1 ? "1 open action item" : "\(meeting.openActions) open action items")
        }
    }
}

/// A page or panel with nothing to show yet: a symbol, what's missing, and how to get it.
struct EmptyState: View {
    let symbol: String
    let title: String
    let detail: String
    var action: (String, () -> Void)? = nil
    var secondary: (String, () -> Void)? = nil
    var disabled = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundColor(.secondary.opacity(0.8))
                .padding(.bottom, 2)
            Text(title).font(.ui(.title3).weight(.semibold))
            Text(detail)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            if let action {
                HStack(spacing: 10) {
                    Button(action.0, action: action.1)
                        .buttonStyle(.borderedProminent)
                    if let secondary {
                        Button(secondary.0, action: secondary.1)
                    }
                }
                .disabled(disabled)
                .padding(.top, 6)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Right-click on a meeting in the sidebar.
struct MeetingContextMenu: View {
    @ObservedObject var model: LibraryModel
    let meeting: MeetingItem

    var body: some View {
        Button("Open Notes") { model.openNotes?(meeting.id) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([meeting.folder]) }
        Divider()
        Button("Rename…") { model.rename(meeting) }
            .disabled(model.busyMessage != nil)
        if meeting.hasSpeakers {
            Button("Name Speakers…") { model.nameSpeakers(meetingID: meeting.id) }
        }
        if let transcript = MeetingFiles.transcript(meeting.folder) {
            Button(meeting.hasSummary ? "Rewrite Summary" : "Create Summary") {
                var args = ["summarize", transcript.path]
                if meeting.hasSummary { args.append("--keep-title") }
                model.run(args, message: "Summarizing \(meeting.title)…", follow: meeting)
            }
            .disabled(model.busyMessage != nil)
        }
        Menu("Project") {
            let current = model.insights.entries.first { $0.folder == meeting.id }?.project ?? ""
            ForEach(model.knownProjects, id: \.self) { name in
                Button {
                    model.setProject(meeting, name)
                } label: {
                    if name == current { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            if !model.knownProjects.isEmpty { Divider() }
            Button("No Project") { model.setProject(meeting, "") }
            Button("Automatic (from the name)") { model.setProject(meeting, nil) }
        }
        .disabled(model.busyMessage != nil)
        Button("Copy Title") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(meeting.title, forType: .string)
        }
        if let previous = model.meetings.filter({ $0.started < meeting.started }).max(by: { $0.started < $1.started }) {
            Button("Join with Previous Meeting (\(previous.title))…") { model.merge(previous, meeting) }
                .disabled(model.busyMessage != nil)
        }
        Button("Correct Spelling…") {
            model.selection = meeting.id
            model.correction = (meeting.id, "")
        }
        Divider()
        Button("Move to Trash…", role: .destructive) { model.moveToTrash(meeting) }
    }
}

struct MeetingDetailView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject var audio: AudioPlayback
    let meeting: MeetingItem
    @State private var turns: [TranscriptTurn] = []
    @State private var duration: String?
    @State private var languages: String?
    @State private var summary: String?
    @State private var template: String?
    @State private var chapters: [ChapterItem] = []
    /// The model has listed this meeting's action items (maybe none).
    @State private var hasActionsFile = false
    /// No action items were found in the transcript: the list holds nothing, or only what you added.
    @State private var noneFound = false
    /// "Add one it missed": the item being typed, and who it's for.
    @State private var missed = ""
    @State private var missedOwner = ""
    /// Show the summary as cards (two columns on a wide window) or as one document.
    @AppStorage("summaryCards") private var summaryCards = true
    /// After part of the transcript was removed: offer to rewrite the summary.
    @State private var justCut = false
    @State private var notice: String?

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(meeting.title).font(.ui(.title2).bold()).textSelection(.enabled)
                        chips
                    }
                    Spacer()
                    headerButtons
                }
                if meeting.unnamed > 0 {
                    HStack(spacing: 12) {
                        if suggested.isEmpty {
                            Text(meeting.unnamed == 1 ? "1 voice in this call doesn't have a name yet."
                                                      : "\(meeting.unnamed) voices in this call don't have names yet.")
                        } else {
                            Text(suggestedSentence)
                                .help(suggested.compactMap { $0.clue.map { "“\($0)”" } }.joined(separator: "\n"))
                        }
                        Spacer()
                        if !suggested.isEmpty {
                            Button(suggested.count == 1 ? "Accept" : "Accept All") {
                                model.run(["speakers", "name", meeting.folder.path]
                                          + suggested.map { "\($0.label)=\($0.name)" },
                                          message: "Naming the speakers…")
                            }
                            .disabled(model.busyMessage != nil)
                        }
                        ignoreControl
                        Button("Name Speakers…") { model.speakersSheet = meeting.id }
                    }
                    .font(.ui(.callout))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
                }
                if !autoNamed.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.checkmark").foregroundColor(Theme.accentText)
                        Text(ListFormatter.localizedString(byJoining: autoNamed)
                             + (autoNamed.count == 1 ? " was" : " were")
                             + " named from the conversation.")
                        Spacer()
                        Button("Show Why") { model.speakersSheet = meeting.id }
                        Button {
                            UserDefaults.standard.set(true, forKey: "autoSeen|" + meeting.id)
                            autoNamed = []
                        } label: { Image(systemName: "xmark").accessibilityLabel("Dismiss") }
                            .buttonStyle(.borderless)
                            .help("Dismiss")
                    }
                    .font(.ui(.callout))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.08)))
                }
                HStack {
                    Picker("", selection: $model.tab) {
                        ForEach(LibraryModel.Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("⌘1 Summary · ⌘2 Transcript · ⌘3 Follow-up Email · ⌘4 Ask · ⌘F find in the transcript · "
                          + "⌘[ and ⌘] previous and next meeting")
                    Spacer()
                    if let message = model.busyMessage {
                        ProgressView().controlSize(.small)
                        Text(message).font(.ui(.caption)).foregroundColor(.secondary)
                    } else if let error = model.lastError {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                        Text(error).font(.ui(.caption)).foregroundColor(.secondary).lineLimit(2).textSelection(.enabled)
                        Button { model.lastError = nil } label: { Image(systemName: "xmark").accessibilityLabel("Dismiss") }
                            .buttonStyle(.borderless)
                            .help("Dismiss")
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            Divider()
            // The header is kept from one meeting to the next; what's under it starts afresh.
            Group {
                switch model.tab {
                case .summary: summaryView
                case .transcript: transcriptView
                case .followup: FollowUpView(model: model, meeting: meeting)
                case .ask: AskView(model: model.askModel(for: meeting))
                }
            }
            .id(meeting.id)
            if let audioURL = MeetingFiles.audio(meeting.folder) {
                Divider()
                PlaybackBar(audio: audio, clock: audio.clock, url: audioURL,
                            segments: speakerSegments, pins: timelinePins)
                    .id(meeting.id)
            }
        }
        .sheet(isPresented: Binding(get: { model.speakersSheet == meeting.id },
                                    set: { if !$0 { model.speakersSheet = nil } })) {
            SpeakersView(model: model.speakersModel(for: meeting),
                         openNotes: { model.openNotes?(meeting.id) },
                         chooseRecording: {},
                         close: { model.speakersSheet = nil })
                .frame(width: 600, height: 620)
        }
        .sheet(isPresented: Binding(get: { model.correction?.meetingID == meeting.id },
                                    set: { if !$0 { model.correction = nil } })) {
            CorrectSpellingSheet(model: model, meeting: meeting, wrong: model.correction?.wrong ?? "")
        }
        .onAppear(perform: load)
        .onChange(of: meeting.hasSummary) { _, _ in load() }
        .onChange(of: model.revision) { _, _ in load() }
        .onChange(of: meeting.id) { _, _ in
            justCut = false
            notice = nil
            missed = ""
            missedOwner = ""
            turns = []
            duration = nil
            languages = nil
            load()
        }
    }

    // MARK: Speakers from the conversation

    /// Unnamed voices with a suggested name from speakers.json: (label, name, the telling line).
    @State private var suggested: [(label: String, name: String, clue: String?)] = []
    /// Voices named automatically from the conversation (shown once, until reviewed).
    @State private var autoNamed: [String] = []

    /// Unnamed voices still to name ("Speaker 7"), for Ignore.
    @State private var unnamedLabels: [String] = []

    /// Stops asking about a voice: one you won't name, such as several people mixed into one.
    @ViewBuilder private var ignoreControl: some View {
        if unnamedLabels.count == 1, let label = unnamedLabels.first {
            Button("Ignore") { ignore([label]) }
                .help("Stop asking about \(label), for a voice you won't name (several people mixed into one, say). "
                      + "Name Speakers can ask about it again.")
                .disabled(model.busyMessage != nil)
        } else if unnamedLabels.count > 1 {
            Menu("Ignore") {
                ForEach(unnamedLabels, id: \.self) { label in
                    Button(label) { ignore([label]) }
                }
                Divider()
                Button("All \(unnamedLabels.count) Voices") { ignore(unnamedLabels) }
            }
            .fixedSize()
            .help("Stop asking about a voice you won't name (several people mixed into one, say). "
                  + "Name Speakers can ask about it again.")
            .disabled(model.busyMessage != nil)
        }
    }

    private func ignore(_ labels: [String]) {
        model.run(["speakers", "ignore", meeting.folder.path] + labels,
                  message: labels.count == 1 ? "Ignoring \(labels[0])…" : "Ignoring the voices…")
    }

    private var suggestedSentence: String {
        let names = suggested.map { "\($0.label) is probably \($0.name)" }
        return ListFormatter.localizedString(byJoining: names) + "."
    }

    private func loadSpeakerNotes() {
        let url = meeting.folder.appendingPathComponent("speakers.json")
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = record["speakers"] as? [[String: Any]] else {
            suggested = []
            unnamedLabels = []
            autoNamed = []
            return
        }
        unnamedLabels = list.compactMap { s in
            guard !(s["named"] as? Bool ?? false), !(s["ignored"] as? Bool ?? false),
                  let label = s["label"] as? String, label.hasPrefix("Speaker ") else { return nil }
            return label
        }
        suggested = list.compactMap { s in
            guard !(s["named"] as? Bool ?? false), !(s["ignored"] as? Bool ?? false), let label = s["label"] as? String,
                  let name = s["suggestion"] as? String else { return nil }
            let clue = (s["clues"] as? [[String: Any]])?.first?["text"] as? String
            return (label, name, clue)
        }
        autoNamed = UserDefaults.standard.bool(forKey: "autoSeen|" + meeting.id) ? []
            : list.compactMap { s in (s["auto_named"] as? Bool ?? false) ? s["label"] as? String : nil }
        // Older recordings: look for names in the conversation once (no model, a second or two).
        if meeting.unnamed > 0, !list.contains(where: { $0["clues"] != nil }),
           !UserDefaults.standard.bool(forKey: "clues|" + meeting.id) {
            UserDefaults.standard.set(true, forKey: "clues|" + meeting.id)
            OwnscribeJSON.run(model.ownscribePath, ["speakers", "clues", meeting.folder.path, "--json"]) { data in
                // The page may show another meeting by now.
                if data != nil, model.selection == meeting.id { loadSpeakerNotes() }
            }
        }
    }

    // MARK: Header chips

    private var entry: IndexEntry? { model.entry(meeting.id) }

    /// Date, length, kind, project, people and languages, as small chips under the title.
    private var chips: some View {
        FlowLayout(spacing: 6) {
            chip("calendar", Self.format.string(from: meeting.started))
            if let length = MeetingRow.length(entry?.duration ?? parseClock(duration)) {
                chip("clock", length)
            }
            chip(meeting.kindSymbol, meeting.kindLabel)
            if let project = entry?.project, !project.isEmpty {
                chip("folder", project, tint: Theme.accent)
            }
            let people = entry?.people.isEmpty == false ? entry!.people : (entry?.attendees ?? [])
            if !people.isEmpty {
                let shown = people.prefix(3).joined(separator: ", ")
                chip("person.2", people.count > 3 ? "\(shown) +\(people.count - 3)" : shown)
                    .help(people.joined(separator: ", "))
            }
            if let languageNames { chip("globe", languageNames) }
            if meeting.openActions > 0 {
                chip("checklist", meeting.openActions == 1 ? "1 open item" : "\(meeting.openActions) open items",
                     tint: .orange)
            }
        }
    }

    private func chip(_ symbol: String, _ text: String, tint: Color = .secondary) -> some View {
        Label(text, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.ui(.caption))
            .lineLimit(1)
            .foregroundColor(tint == .secondary ? .secondary : tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill((tint == .secondary ? Color.primary : tint).opacity(0.08)))
    }

    @ViewBuilder private var headerButtons: some View {
        HStack(spacing: 6) {
            if meeting.hasSpeakers {
                Button { model.speakersSheet = meeting.id } label: { Image(systemName: "person.2").accessibilityLabel("Name speakers") }
                    .help("Name the speakers in this call")
            }
            ProjectPicker(model: model, insights: model.insights, meeting: meeting)
            ShareMenu(model: model, meeting: meeting, summary: summary, chapters: chapters)
            Button { model.openNotes?(meeting.id) } label: { Image(systemName: "doc.text").accessibilityLabel("Open notes") }
                .help("Open the notes file")
            Button { NSWorkspace.shared.activateFileViewerSelecting([meeting.folder]) } label: {
                Image(systemName: "folder")
            }
            .help("Show in Finder")
        }
    }

    /// This meeting's action items, shown beside the summary.
    private var meetingActions: [ActionEntry] { model.actions(of: meeting.id) }

    /// The summary is written separately and can name tasks the list doesn't have. When the list came
    /// out empty they're offered here, to add or leave: they're often not real commitments.
    private var onlyInSummary: [String] {
        guard noneFound, let summary, !model.isChecked(meeting.id) else { return [] }
        let have = Set(meetingActions.map { $0.text.lowercased() })
        return SummarySection.tasks(summary).filter { !have.contains($0.lowercased()) }
    }

    @ViewBuilder private var actionsColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Action items").font(.ui(.headline)).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if meetingActions.isEmpty {
                        Text(onlyInSummary.isEmpty ? "None found in this meeting." : "No clear commitments in this meeting.")
                            .font(.ui(.callout)).foregroundColor(.secondary)
                    }
                    ForEach(meetingActions) { entry in
                        Divider()
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            CompactActionRow(model: model, entry: entry)
                            Spacer(minLength: 0)
                            Menu {
                                ActionMenu(model: model, entry: entry)
                            } label: {
                                Image(systemName: "ellipsis").accessibilityLabel("More actions")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Owner, date, project, not a commitment")
                        }
                        .padding(.vertical, 9)
                    }
                    if !onlyInSummary.isEmpty {
                        Text("Mentioned in the summary").font(.ui(.caption)).foregroundColor(.secondary)
                            .padding(.top, 14).padding(.bottom, 4)
                        ForEach(onlyInSummary, id: \.self) { task in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(task).font(.ui(.callout)).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button("Add") { model.addMissed(meeting, text: task, owner: nil) }
                                    .controlSize(.small)
                                    .help("Add this to the action items")
                            }
                            .padding(.vertical, 5)
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "plus").foregroundColor(.secondary)
                TextField("Add one it missed", text: $missed)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        model.addMissed(meeting, text: missed, owner: missedOwner.isEmpty ? nil : missedOwner)
                        missed = ""
                    }
                if !missed.isEmpty {
                    Picker("", selection: $missedOwner) {
                        Text("No owner").tag("")
                        Text("Me").tag(model.myName)
                        ForEach(speakerNames.filter { $0 != model.myName }, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .padding(.vertical, 8)
            Toggle("Checked: this list is right", isOn: Binding(
                get: { model.isChecked(meeting.id) }, set: { model.setChecked(meeting.id, $0) }))
                .font(.ui(.caption))
                .help("Fix the list first: add what's missing, remove what isn't a commitment, set the owners. "
                      + "Checked meetings are what Settings › Notes › Quality scores the local model against.")
                .padding(.bottom, 12)
        }
        .padding(.top, 16)
        .padding(.trailing, 20)
        .frame(width: 320)
    }

    /// The named people in this meeting, for giving an added item an owner.
    private var speakerNames: [String] {
        (model.entry(meeting.id)?.people ?? []).filter { !$0.hasPrefix("Speaker ") }
    }

    private var languageNames: String? {
        guard let languages, languages.contains(",") else { return nil }
        let names = languages.split(separator: ",").map { code -> String in
            let c = code.trimmingCharacters(in: .whitespaces)
            return Locale.current.localizedString(forLanguageCode: c) ?? c
        }
        return names.joined(separator: ", ")
    }

    private func load() {
        if let url = MeetingFiles.transcript(meeting.folder), let text = try? String(contentsOf: url, encoding: .utf8) {
            let parsed = TranscriptParser.parse(text)
            turns = parsed.turns
            duration = parsed.duration
            languages = parsed.languages
        }
        summary = MeetingFiles.summary(meeting.folder).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        loadSpeakerNotes()
        let actionsFile = ActionsFile.url(meeting.folder)
        hasActionsFile = FileManager.default.fileExists(atPath: actionsFile.path)
        let stored = (try? Data(contentsOf: actionsFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        noneFound = (stored?["items"] as? [[String: Any]])?.allSatisfy { $0["added"] as? Bool == true } ?? false
        template = MeetingFiles.template(meeting.folder)
        chapters = MeetingFiles.chapters(meeting.folder)
    }

    @ViewBuilder private var summaryView: some View {
        if let summary {
            let query = model.searchText.trimmingCharacters(in: .whitespaces).lowercased()
            let text = NSMutableAttributedString(attributedString:
                DocumentBuilder.summary(summary.replacingOccurrences(of: "# Meeting Summary", with: "")))
            let _ = text.append(DocumentBuilder.chapters(chapters))
            let _ = DocumentBuilder.highlight(text, query)
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $summaryCards) {
                        Image(systemName: "square.grid.2x2").help("Cards").tag(true)
                        Image(systemName: "doc.plaintext").help("One page").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help("Show the summary as cards or as one page")
                    Spacer()
                    Menu {
                        ForEach(summaryTemplates, id: \.name) { template in
                            Button(template.label) { rewriteSummary(template.name) }
                                .disabled(template.name == (self.template ?? "meeting"))
                        }
                    } label: {
                        Text("Template: \(summaryTemplateLabel(self.template))").font(.ui(.caption))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(model.busyMessage != nil || MeetingFiles.transcript(meeting.folder) == nil)
                    .help("Rewrite the summary for this kind of meeting. The folder keeps its name.")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                BriefCard(ownscribePath: model.ownscribePath, title: meeting.title, before: meeting.started,
                          startExpanded: false) { folder, at in
                    if let at { model.show(meetingID: folder, at: at) } else { model.selection = folder }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                HStack(alignment: .top, spacing: 16) {
                    if summaryCards {
                        SummaryCards(markdown: summary, chapters: chapters, query: query,
                                     hideActionItems: !meetingActions.isEmpty || !onlyInSummary.isEmpty) { seconds in
                            model.show(meetingID: meeting.id, at: seconds)
                        }
                    } else {
                        DocumentText(text: text, contentKey: "summary|\(meeting.id)|\(summary.count)|\(chapters.count)|\(query)",
                                     onLink: { url in
                                         guard url.scheme == "tw-chapter",
                                               let seconds = Double(url.absoluteString.dropFirst("tw-chapter:".count))
                                         else { return }
                                         model.show(meetingID: meeting.id, at: seconds)
                                     })
                    }
                    if !meetingActions.isEmpty || hasActionsFile { actionsColumn }
                }
            }
        } else if let transcript = MeetingFiles.transcript(meeting.folder) {
            EmptyState(symbol: "text.badge.star", title: "No summary yet",
                       detail: "Write one with the local model: a summary, key points, decisions, action items "
                           + "and chapters. It takes about a minute per hour of meeting.",
                       action: ("Create Summary", {
                           model.run(["summarize", transcript.path], message: "Summarizing…", follow: meeting)
                       }),
                       disabled: model.busyMessage != nil)
        } else {
            EmptyState(symbol: "text.badge.xmark", title: "Nothing to summarize",
                       detail: "This recording has no transcript, so there's nothing to write a summary from.")
        }
    }

    @ViewBuilder private var transcriptView: some View {
        if turns.isEmpty {
            EmptyState(symbol: "text.quote", title: "No transcript",
                       detail: "This recording hasn't been transcribed, or its transcript was removed. "
                           + "Audio still being transcribed shows up here when it's done.")
        } else {
            let audioURL = MeetingFiles.audio(meeting.folder)
            let query = model.searchText.trimmingCharacters(in: .whitespaces).lowercased()
            let (text, anchors) = DocumentBuilder.transcript(turns, query: query, hasAudio: audioURL != nil,
                                                             chapters: chapters)
            VStack(spacing: 0) {
                timelineBar
                speakerBar
                if justCut {
                    banner("Removed. The summary, action items and follow-up email may still mention it.",
                           action: rewriteAction)
                } else if let notice {
                    banner(notice, action: nil)
                }
                PlayingTranscript(clock: audio.clock,
                             loaded: audio.folder?.path == meeting.folder.path,
                             playing: audio.playing && audio.folder?.path == meeting.folder.path,
                             text: text,
                             contentKey: "transcript|\(meeting.id)|\(turns.count)|\(chapters.count)|\(model.revision)|\(query)",
                             scrollRequest: scrollRequest(anchors),
                             onLink: { url in
                                 guard url.scheme == "tw-play", let audioURL,
                                       let seconds = Double(url.absoluteString.dropFirst("tw-play:".count))
                                 else { return }
                                 audio.play(audioURL, at: seconds)
                             },
                             selectionMenu: { selectionItems($0, audioURL: audioURL) })
            }
        }
    }

    /// The meeting end to end: one block per chapter, a tick per bookmark. Click to jump.
    @ViewBuilder private var timelineBar: some View {
        let marks = turns.filter(\.isBookmark).map(\.start)
        if !chapters.isEmpty {
            ChapterTimeline(chapters: chapters, bookmarks: marks, total: totalSeconds) { seconds in
                model.scrollTarget = seconds
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
        } else if MeetingFiles.transcript(meeting.folder) != nil {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.indent").foregroundColor(.secondary)
                Text("No chapters yet.").font(.ui(.caption)).foregroundColor(.secondary)
                Button("Find Chapters") {
                    model.run(["chapters", meeting.folder.path], message: "Finding the chapters…")
                }
                .controlSize(.small)
                .disabled(model.busyMessage != nil)
                Spacer()
                Text("Select lines and right-click to quote, clip or remove them.")
                    .font(.ui(.caption)).foregroundColor(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            Divider()
        }
    }

    // MARK: Speakers

    /// Each stretch of talk: who and from when to when (bookmarks left out).
    private var speakerSegments: [SpeakerSegment] {
        let talk = turns.filter { !$0.isBookmark }
        let colors = DocumentBuilder.speakerColors(turns)
        let total = totalSeconds
        return talk.enumerated().map { i, turn in
            let end = i + 1 < talk.count ? talk[i + 1].start : total
            let name = turn.speaker ?? "Unknown"
            return SpeakerSegment(start: turn.start, end: max(turn.start, end), speaker: name,
                                  color: Color(nsColor: colors[name] ?? .secondaryLabelColor))
        }
    }

    /// Who spoke and for how long: "Ana 42% · Them 31%", then a menu to jump to a chapter.
    @ViewBuilder private var speakerBar: some View {
        let segments = speakerSegments
        let speakers = Dictionary(grouping: segments, by: \.speaker)
            .map { (name: $0.key, seconds: $0.value.reduce(0) { $0 + $1.end - $1.start }, color: $0.value[0].color) }
            .sorted { $0.seconds > $1.seconds }
        let total = max(1, speakers.reduce(0) { $0 + $1.seconds })
        if !speakers.isEmpty {
            HStack(spacing: 14) {
                ForEach(speakers.prefix(6), id: \.name) { speaker in
                    HStack(spacing: 5) {
                        Circle().fill(speaker.color).frame(width: 8, height: 8)
                        Text(speaker.name).lineLimit(1)
                        Text("\(Int((speaker.seconds / total * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                    .help("\(speaker.name) spoke for about \(MeetingRow.length(speaker.seconds) ?? "under a minute")")
                }
                if speakers.count > 6 {
                    Text("+\(speakers.count - 6) more").foregroundColor(.secondary)
                }
                Spacer()
                if !chapters.isEmpty {
                    Menu {
                        ForEach(chapters) { chapter in
                            Button("\(clockString(chapter.start))  \(chapter.title)") { model.scrollTarget = chapter.start }
                        }
                    } label: {
                        Label("Jump to", systemImage: "list.bullet.indent")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Go to a chapter of the meeting")
                }
            }
            .font(.ui(.caption))
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            Divider()
        }
    }

    /// Bookmarks and action items, as pins on the playback timeline.
    private var timelinePins: [TimelinePin] {
        let marks = turns.filter(\.isBookmark).map {
            TimelinePin(time: $0.start, symbol: "star.fill", color: .orange,
                        label: $0.note.map { "Bookmark: \($0)" } ?? "Bookmark")
        }
        let actions = meetingActions.compactMap { a in
            a.at.map { TimelinePin(time: $0, symbol: "checkmark.circle.fill", color: .green, label: a.text) }
        }
        return marks + actions
    }

    private var rewriteAction: (String, () -> Void)? {
        guard summary != nil else { return nil }
        return ("Rewrite Summary", { rewriteSummary(template ?? "meeting") })
    }

    private func banner(_ message: String, action: (String, () -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle").foregroundColor(.secondary)
            Text(message).font(.ui(.caption))
            Spacer()
            if let action { Button(action.0, action: action.1).controlSize(.small) }
            Button { justCut = false; notice = nil } label: { Image(systemName: "xmark").accessibilityLabel("Dismiss") }
                .buttonStyle(.borderless)
                .help("Dismiss")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Theme.accent.opacity(0.08))
    }

    /// How long the meeting is: the Duration line, else a little past the last line.
    private var totalSeconds: Double {
        let last = turns.flatMap { $0.lines.map(\.start) }.max() ?? turns.last?.start ?? 0
        return max(parseClock(duration) ?? 0, last + 15, chapters.last.map { $0.start + 15 } ?? 0)
    }

    /// When each transcript line starts, in order.
    private var lineStarts: [Double] {
        Array(Set(turns.filter { !$0.isBookmark }.flatMap { $0.lines.map(\.start) })).sorted()
    }

    /// The lines in the selection: (start, end, who said what). The end is where the next
    /// line starts, or the end of the meeting.
    private func selectedLines(_ selection: NSAttributedString)
        -> (start: Double, end: Double, lines: [(speaker: String, text: String)])? {
        var lines: [(speaker: String, text: String)] = []
        var first = Double.infinity, last = -Double.infinity
        selection.enumerateAttributes(in: NSRange(location: 0, length: selection.length)) { attrs, range, _ in
            guard let start = attrs[.twStart] as? Double else { return }
            first = min(first, start)
            last = max(last, start)
            let text = (selection.string as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let speaker = (attrs[.twSpeaker] as? String) ?? ""
            if let previous = lines.last, previous.speaker == speaker {
                lines[lines.count - 1].text += " " + text
            } else {
                lines.append((speaker, text))
            }
        }
        guard first.isFinite, !lines.isEmpty else { return nil }
        let end = lineStarts.first { $0 > last } ?? totalSeconds
        return (first, end, lines)
    }

    private func selectionItems(_ selection: NSAttributedString, audioURL: URL?) -> [NSMenuItem] {
        guard let picked = selectedLines(selection) else { return [] }
        let span = "\(clockString(picked.start))–\(clockString(picked.end))"
        var items: [NSMenuItem] = [
            ClosureMenuItem("Copy as Quote", symbol: "quote.opening") { copyQuote(picked.lines, at: picked.start) },
        ]
        if let audioURL {
            items.append(ClosureMenuItem("Save Audio Clip (\(span))", symbol: "waveform") {
                saveClip(audioURL, from: picked.start, to: picked.end)
            })
        }
        let words = selection.string.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if !words.isEmpty, words.count <= 40, words.split(separator: " ").count <= 4, !words.contains("\n") {
            items.append(ClosureMenuItem("Correct “\(words)”…", symbol: "character.cursor.ibeam") {
                model.correction = (meeting.id, words)
            })
        }
        items.append(ClosureMenuItem("Remove from Transcript (\(span))…", symbol: "scissors") {
            confirmRemove(from: picked.start, to: picked.end)
        })
        return items
    }

    private func copyQuote(_ lines: [(speaker: String, text: String)], at start: Double) {
        let date = DateFormatter.localizedString(from: meeting.started, dateStyle: .medium, timeStyle: .none)
        let source = "\(meeting.title), \(date) at \(clockString(start))"
        let text: String
        if lines.count == 1 {
            let who = lines[0].speaker.isEmpty ? "" : "\(lines[0].speaker), "
            text = "“\(lines[0].text)”\n— \(who)\(source)"
        } else {
            let body = lines.map { $0.speaker.isEmpty ? $0.text : "\($0.speaker): \($0.text)" }
            text = body.joined(separator: "\n") + "\n— \(source)"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notice = "Quote copied."
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if notice == "Quote copied." { notice = nil }
        }
    }

    /// Saves that stretch of the audio as an .m4a in the meeting's Clips folder.
    private func saveClip(_ audioURL: URL, from start: Double, to end: Double) {
        let folder = meeting.folder.appendingPathComponent("Clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = { (s: Double) in clockString(s).replacingOccurrences(of: ":", with: ".") }
        var name = "\(meeting.title) \(stamp(start))–\(stamp(end))"
        name = name.replacingOccurrences(of: "/", with: "-")
        var target = folder.appendingPathComponent(name + ".m4a")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(name) (\(n)).m4a")
            n += 1
        }
        let asset = AVURLAsset(url: audioURL)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            notice = "Couldn't save the clip."
            return
        }
        let from = max(0, start - 0.5)
        export.outputURL = target
        export.outputFileType = .m4a
        export.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600),
                                       end: CMTime(seconds: end + 0.5, preferredTimescale: 600))
        notice = "Saving the clip…"
        export.exportAsynchronously {
            let ok = export.status == .completed
            DispatchQueue.main.async {
                if model.selection == meeting.id {
                    notice = ok ? "Clip saved in the meeting's Clips folder." : "Couldn't save the clip."
                }
                if ok { NSWorkspace.shared.activateFileViewerSelecting([target]) }
            }
        }
    }

    private func confirmRemove(from start: Double, to end: Double) {
        let alert = NSAlert()
        alert.messageText = "Remove \(clockString(start))–\(clockString(end)) from this meeting?"
        alert.informativeText = "What was said goes from the transcript and the notes file, and the recording is "
            + "silenced there. This can't be undone. The summary isn't changed, but you can rewrite it afterwards."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        audio.release()
        notice = nil
        model.run(["cut", meeting.folder.path, String(start), String(end)], message: "Removing…") {
            guard model.selection == meeting.id else { return }
            justCut = true
        }
    }

    private func rewriteSummary(_ name: String) {
        guard let transcript = MeetingFiles.transcript(meeting.folder) else { return }
        model.run(["summarize", transcript.path, "--template", name, "--keep-title"],
                  message: "Rewriting the summary as \(summaryTemplateLabel(name).lowercased())…", follow: meeting)
    }

    /// Where to scroll for an action item's "at" time: the turn it falls in.
    private func scrollRequest(_ anchors: [(Double, Int)]) -> (location: Int, id: UUID)? {
        guard let target = model.scrollTarget else { return nil }
        let location = anchors.last { $0.0 <= target + 1 }?.1 ?? 0
        DispatchQueue.main.async { model.scrollTarget = nil }
        return (location, UUID())
    }
}

/// The meeting as a bar: one block per chapter, sized by how long it ran, with a tick per
/// bookmark. Hover for the chapter's gist; click to jump there in the transcript.
struct ChapterTimeline: View {
    let chapters: [ChapterItem]
    let bookmarks: [Double]
    let total: Double
    let onPick: (Double) -> Void
    @State private var hovered: Double?

    private static let colors: [Color] = [.blue, .orange, .purple, .green, .pink, .teal, .indigo, .brown]

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let scale = total > 0 ? width / total : 0
            ZStack(alignment: .topLeading) {
                ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                    let end = index + 1 < chapters.count ? chapters[index + 1].start : total
                    let x = chapter.start * scale
                    let w = max(3, (end - chapter.start) * scale - 2)
                    let color = Self.colors[index % Self.colors.count]
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color.opacity(hovered == chapter.start ? 0.38 : 0.2))
                        .overlay(alignment: .leading) {
                            Text(chapter.title)
                                .font(.ui(.caption))
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .opacity(w > 40 ? 1 : 0)
                        }
                        .frame(width: w, height: 24)
                        .offset(x: x)
                        .onHover { hovered = $0 ? chapter.start : (hovered == chapter.start ? nil : hovered) }
                        .onTapGesture { onPick(chapter.start) }
                        .help("\(clockString(chapter.start))  \(chapter.title)" + (chapter.gist.isEmpty ? "" : "\n\(chapter.gist)"))
                        .accessibilityElement()
                        .accessibilityLabel("\(chapter.title), at \(clockString(chapter.start))")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { onPick(chapter.start) }
                }
                ForEach(bookmarks, id: \.self) { mark in
                    Image(systemName: "star.fill")
                        .font(.system(size: 7))
                        .foregroundColor(.orange)
                        .offset(x: min(max(0, mark * scale - 3.5), width - 7), y: 26)
                        .help("Bookmark at \(clockString(mark))")
                        .onTapGesture { onPick(mark) }
                }
            }
            .animation(.easeOut(duration: 0.15), value: hovered)
        }
        .frame(height: bookmarks.isEmpty ? 24 : 36)
    }
}

/// The meeting's follow-up email draft: edit it, redraft it shorter or more formal, copy it,
/// or open it as a new email. Nothing is sent by TeamsWatcher.
struct FollowUpView: View {
    @ObservedObject var model: LibraryModel
    let meeting: MeetingItem
    @State private var subject = ""
    @State private var emailBody = ""
    @State private var loaded = false
    @State private var copied = false

    private var hasDraft: Bool { loaded && !emailBody.isEmpty }
    private var canDraft: Bool {
        MeetingFiles.summary(meeting.folder) != nil || MeetingFiles.transcript(meeting.folder) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hasDraft {
                HStack(spacing: 8) {
                    Text("Subject").foregroundColor(.secondary)
                    TextField("Subject", text: $subject)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(save)
                }
                TextEditor(text: $emailBody)
                    .font(.ui(.body))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
                    .onChange(of: emailBody) { _, _ in copied = false }
                HStack(spacing: 8) {
                    Button("More Detailed") { redraft("detailed") }
                        .help("Every topic, decision, owner and open question, with the specifics from the "
                              + "transcript. Takes a little longer.")
                    Button("Shorter") { redraft("shorter") }
                    Button("More Formal") { redraft("formal") }
                    Button("Friendlier") { redraft("friendly") }
                    Button("Again") { redraft("default") }
                        .help("Write a new draft")
                    Spacer()
                    if copied { Text("Copied").font(.ui(.caption)).foregroundColor(.secondary) }
                    Button("Copy") { copy() }
                    Button("Open as Email") { openEmail() }
                        .keyboardShortcut(.defaultAction)
                        .help("Opens a new message in your email app. Add the recipients there.")
                }
                .disabled(model.busyMessage != nil)
                Text("A draft from the local model. Check names, dates and promises before sending.")
                    .font(.ui(.caption))
                    .foregroundColor(.secondary)
            } else {
                EmptyState(symbol: "envelope", title: "No follow-up email yet",
                           detail: canDraft
                               ? "Draft one from this meeting's summary and action items with the local model. "
                                   + "You can edit it before it opens in your email app."
                               : "This meeting has no summary or transcript to write from.",
                           action: canDraft ? ("Draft Follow-up Email", { redraft("default") }) : nil,
                           secondary: canDraft ? ("Draft Detailed Email", { redraft("detailed") }) : nil,
                           disabled: model.busyMessage != nil)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: load)
        .onChange(of: model.revision) { _, _ in load() }
        .onDisappear(perform: save)
    }

    private var draft: FollowUpDraft { FollowUpDraft(subject: subject, body: emailBody) }

    private func load() {
        let text = MeetingFiles.followup(meeting.folder).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let parsed = text.flatMap(FollowUpDraft.init(text:))
        subject = parsed?.subject ?? ""
        emailBody = parsed?.body ?? ""
        loaded = true
    }

    /// Keeps hand edits in Follow-up.md.
    private func save() {
        guard hasDraft else { return }
        let url = meeting.folder.appendingPathComponent("Follow-up.md")
        let current = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if current != draft.text { try? draft.text.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func redraft(_ style: String) {
        save()
        model.run(["followup", meeting.folder.path, "--style", style],
                  message: style == "detailed" ? "Writing a detailed follow-up email (up to a minute or two)…"
                                               : "Drafting the follow-up email…")
    }

    private func copy() {
        save()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("Subject: \(subject)\n\n\(draft.plainBody)", forType: .string)
        copied = true
    }

    private func openEmail() {
        save()
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.queryItems = [URLQueryItem(name: "subject", value: subject),
                            URLQueryItem(name: "body", value: draft.plainBody)]
        if let url = parts.url { NSWorkspace.shared.open(url) }
    }
}

/// I Owe and Waiting On: commitments from calls and typed in, across projects.
struct ActionItemsView: View {
    enum Mode { case mine, theirs }

    @ObservedObject var model: LibraryModel
    let mode: Mode
    @AppStorage("oweGrouping") private var oweGrouping = "project"
    @AppStorage("waitingGrouping") private var waitingGrouping = "person"
    /// "*" = every project, "" = no project.
    @AppStorage("commitmentProject") private var projectChoice = "*"
    @State private var adding = false
    /// "open", "snoozed", "stale", "older" or "done".
    @State private var shelfView = "open"

    private var grouping: Binding<String> { mode == .mine ? $oweGrouping : $waitingGrouping }

    private var inProject: [ActionEntry] {
        let all = mode == .mine ? model.iOwe : model.waitingOn
        guard projectChoice != "*" else { return all }
        return all.filter { model.projectOf($0) == projectChoice }
    }

    private func count(_ shelf: LibraryModel.Shelf) -> Int {
        inProject.filter { !$0.done && model.shelf($0) == shelf }.count
    }

    private var entries: [ActionEntry] {
        switch shelfView {
        case "done":
            return inProject.filter(\.done).sorted { ($0.doneAt ?? "") > ($1.doneAt ?? "") }
        case "open":
            return inProject.filter(model.isActive)
        default:
            let shelf = LibraryModel.Shelf(rawValue: shelfView) ?? .current
            return inProject.filter { !$0.done && model.shelf($0) == shelf }
        }
    }

    private var shelfNote: String? {
        switch shelfView {
        case "snoozed": return "Snoozed items come back on their own on the day you chose."
        case "stale": return "Open, with no date and no change in \(LibraryModel.staleDays) days. Nothing is closed: "
            + "tick one off, or right-click › Bring Back to the List."
        case "older": return "Open items from meetings and emails before your fresh-start date (Settings › Recording). "
            + "They stay out of Home and the counts. Right-click › Bring Back to the List for any you still owe."
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode == .mine ? "I Owe" : "Waiting On").font(.ui(.title2).bold())
                    Text(mode == .mine ? "What you owe, from calls and typed in" : "What other people owe you")
                        .font(.ui(.callout)).foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Picker("Project", selection: $projectChoice) {
                    Text("All Projects").tag("*")
                    Divider()
                    ForEach(model.knownProjects, id: \.self) { Text($0).tag($0) }
                    Text("No Project").tag("")
                }
                .labelsHidden()
                .help("Show one project's items")
                .fixedSize()
                Picker("Group by", selection: grouping) {
                    Text("Project").tag("project")
                    Text("Person").tag("person")
                    Text("Due date").tag("due")
                    Text("Source").tag("meeting")
                }
                .fixedSize()
                Picker("Show", selection: $shelfView) {
                    Text("Open").tag("open")
                    if count(.snoozed) > 0 { Text("Snoozed (\(count(.snoozed)))").tag("snoozed") }
                    if count(.stale) > 0 { Text("Stale (\(count(.stale)))").tag("stale") }
                    if count(.older) > 0 { Text("Before Fresh Start (\(count(.older)))").tag("older") }
                    Divider()
                    Text("Done").tag("done")
                }
                .labelsHidden()
                .help("Show open items, or the ones set aside or done")
                .fixedSize()
                Button {
                    adding = true
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .buttonStyle(.pillPrimary)
                .help("Add a commitment by hand (⌃⌥T from any app)")
            }
            .padding(16)
            if let note = shelfNote {
                Text(note).font(.ui(.callout)).foregroundColor(Theme.muted)
                    .padding(.horizontal, 16).padding(.bottom, 10)
                    .fixedSize(horizontal: false, vertical: true)
            } else if shelfView == "open", count(.older) + count(.stale) + count(.snoozed) > 0 {
                HStack(spacing: 8) {
                    Text("Set aside:").foregroundColor(Theme.dim)
                    if count(.snoozed) > 0 { Button("\(count(.snoozed)) snoozed") { shelfView = "snoozed" } }
                    if count(.stale) > 0 { Button("\(count(.stale)) stale") { shelfView = "stale" } }
                    if count(.older) > 0 { Button("\(count(.older)) before fresh start") { shelfView = "older" } }
                }
                .buttonStyle(.link)
                .font(.ui(.caption))
                .padding(.horizontal, 16).padding(.bottom, 10)
            }
            Divider()
            ActionList(model: model, entries: entries, showMeeting: true, grouping: grouping.wrappedValue,
                       emptyTitle: mode == .mine ? "Nothing you owe yet" : "Nobody owes you anything yet",
                       emptyDetail: mode == .mine
                           ? "Action items from your calls show up here once the local model lists them. "
                               + "Press ⌃⌥T in any app to add one by hand."
                           : "When someone on a call says they'll do something for you, it shows up here, "
                               + "grouped by person.")
        }
        .onAppear { model.showDoneActions = shelfView == "done" }
        .onChange(of: shelfView) { _, value in model.showDoneActions = value == "done" }
        .sheet(isPresented: $adding) {
            QuickAddForm(projects: model.knownProjects, myName: model.myName,
                         initialProject: projectChoice == "*" ? "" : projectChoice,
                         waiting: mode == .theirs,
                         save: { text, owner, project, due in
                             model.addTyped(text: text, owner: owner, project: project, dueDate: due)
                             adding = false
                         },
                         cancel: { adding = false })
        }
    }
}

/// The quick add form, in the window (Add) and in the ⌃⌥T panel.
struct QuickAddForm: View {
    let projects: [String]
    let myName: String
    var initialProject = ""
    var waiting = false
    /// text, owner, project ("" = none), due date (YYYY-MM-DD or nil)
    let save: (String, String?, String, String?) -> Void
    let cancel: () -> Void

    @State private var text = ""
    @State private var owner = ""
    @State private var project = ""
    @State private var due = "none"
    @State private var pickedDate = Date()
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(waiting ? "Someone owes you" : "Add a commitment").font(.ui(.headline))
            TextField(waiting ? "What they'll do for you" : "What you owe", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.ui(.title3))
                .focused($focused)
                .onSubmit(commit)
            HStack(spacing: 12) {
                Text("Who").foregroundColor(.secondary).frame(width: 52, alignment: .leading)
                TextField("Who owes it", text: $owner, prompt: Text(waiting ? "Their name" : "\(myName) (you)"))
                    .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 12) {
                Text("Project").foregroundColor(.secondary).frame(width: 52, alignment: .leading)
                Picker("Project", selection: $project) {
                    Text("No Project").tag("")
                    ForEach(projects, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
                Text("Due").foregroundColor(.secondary)
                Picker("Due", selection: $due) {
                    Text("No date").tag("none")
                    Text("Today").tag("today")
                    Text("Tomorrow").tag("tomorrow")
                    Text("Next Monday").tag("monday")
                    Text("In a week").tag("week")
                    Text("Choose…").tag("pick")
                }
                .labelsHidden()
                .fixedSize()
                if due == "pick" {
                    DatePicker("", selection: $pickedDate, displayedComponents: .date).labelsHidden().fixedSize()
                }
                Spacer(minLength: 0)
            }
            HStack {
                Text("Dated items can go to Reminders from their right-click menu.")
                    .font(.ui(.caption)).foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Add", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty
                              || (waiting && owner.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(18)
        .frame(width: 520, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            project = projects.contains(initialProject) ? initialProject : ""
            focused = true
        }
    }

    private var dueDate: String? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let date: Date?
        switch due {
        case "today": date = today
        case "tomorrow": date = calendar.date(byAdding: .day, value: 1, to: today)
        case "monday": date = calendar.nextDate(after: today, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime)
        case "week": date = calendar.date(byAdding: .day, value: 7, to: today)
        case "pick": date = pickedDate
        default: date = nil
        }
        return date.map { DigestModel.dayString($0) }
    }

    private func commit() {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let who = owner.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !(waiting && who.isEmpty) else { NSSound.beep(); return }
        save(line, who.isEmpty ? myName : who, project, dueDate)
        text = ""
        owner = ""
        due = "none"
    }
}

/// ⌃⌥T: a small floating panel to add a commitment from any app, then back to that app.
final class QuickAddController: NSObject, NSWindowDelegate {
    var rootPath = ""
    var projects: () -> [String] = { [] }
    var myName: () -> String = { "Me" }
    /// Called after an item is saved (the window's lists reload).
    var added: (() -> Void)?
    private var panel: NSPanel?
    private var previousApp: NSRunningApplication?

    func toggle() {
        if let panel, panel.isVisible { close(); return }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : front
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 170),
                            styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Add a Commitment"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = Privacy.sharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        let root = URL(fileURLWithPath: rootPath)
        panel.contentView = NSHostingView(rootView: QuickAddForm(
            projects: projects(), myName: myName(),
            save: { [weak self] text, owner, project, due in
                if TypedCommitments.add(root: root, text: text, owner: owner, project: project, dueDate: due) == nil {
                    tellFailed("Couldn't save that", "“\(text)” wasn't added. Check that your meetings folder is there and that the disk isn't full.")
                    return
                }
                NSSound(named: "Tink")?.play()
                self?.added?()
                self?.close()
            },
            cancel: { [weak self] in self?.close() }))
        panel.setContentSize(panel.contentView?.fittingSize ?? NSSize(width: 560, height: 170))
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - frame.height * 0.2))
        }
        self.panel = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        if let app = previousApp {
            previousApp = nil
            app.activate()
        }
    }
}

/// "File 3 emails under: Northwind ▾", shown when emails are dropped on the window.
struct EmailFilingSheet: View {
    @ObservedObject var model: LibraryModel
    @State private var project = ""
    @State private var extract = true

    var body: some View {
        let count = model.pendingEmails.count
        VStack(alignment: .leading, spacing: 14) {
            Text("File \(count) email\(count == 1 ? "" : "s")").font(.ui(.headline))
            Picker("Project", selection: $project) {
                Text("No Project").tag("")
                ForEach(model.knownProjects, id: \.self) { Text($0).tag($0) }
            }
            .fixedSize()
            Toggle("Find commitments in them with the local model", isOn: $extract)
            Text("A copy is kept; the originals aren't moved. The same email twice is skipped, and one that "
                 + "looks like a copy of an email already in is reported, not added again.")
                .font(.ui(.caption))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { model.pendingEmails = [] }.keyboardShortcut(.cancelAction)
                Button("File") { model.importEmails(model.pendingEmails, project: project, extract: extract) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear {
            project = model.knownProjects.contains(model.pendingEmailProject) ? model.pendingEmailProject : ""
        }
    }
}

/// "Looks done? “I've attached the invoice template” · email, Mar 3   [Mark done] [No]"
struct LooksDoneRow: View {
    @ObservedObject var model: LibraryModel
    let entry: ActionEntry
    let suggestion: Suggestion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "questionmark.circle.fill").foregroundColor(.teal)
            VStack(alignment: .leading, spacing: 1) {
                Text("Looks done? “\(suggestion.evidence)”").lineLimit(2)
                Button("\(suggestion.sourceKind == "email" ? "Email" : "Meeting"): \(suggestion.sourceTitle), "
                       + String(suggestion.sourceDate.prefix(10))) {
                    model.openSuggestionSource(suggestion)
                }
                .buttonStyle(.link)
                .font(.ui(.caption2))
            }
            Spacer(minLength: 8)
            Button("Mark done") { model.complete(entry, true) }
                .controlSize(.small)
            Button("No") { model.rejectSuggestion(entry) }
                .controlSize(.small)
                .help("Not done yet. This won't be suggested again for that meeting or email.")
        }
        .font(.ui(.caption))
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.teal.opacity(0.10)))
    }
}

struct ActionList: View {
    @ObservedObject var model: LibraryModel
    let entries: [ActionEntry]
    let showMeeting: Bool
    /// "project", "meeting" (source), "person" or "due".
    var grouping = "meeting"
    var emptyTitle = "No action items yet"
    var emptyDetail = "They're listed after each call by the local model. For older meetings, use "
        + "Settings › Notes › Review Older Meetings."
    @State private var picking: ActionEntry?
    @State private var pickedDate = Date()

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d"
        return f
    }()

    var visible: [ActionEntry] {
        (model.showDoneActions || !showMeeting) ? entries : entries.filter { !$0.done }
    }

    var body: some View {
        if visible.isEmpty {
            if entries.isEmpty {
                EmptyState(symbol: "checklist", title: emptyTitle, detail: emptyDetail)
            } else {
                EmptyState(symbol: "checkmark.circle", title: "Nothing open",
                           detail: "Everything here is done. Choose All to see it again.")
            }
        } else {
            Group {
                if grouping == "meeting" { movable } else { panels }
            }
            .popover(item: $picking) { entry in
                VStack(alignment: .leading, spacing: 10) {
                    Text("Due date").font(.ui(.headline))
                    DatePicker("", selection: $pickedDate, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                    HStack {
                        Button("Clear") { model.setDue(entry, nil); picking = nil }
                        Spacer()
                        Button("Set") { model.setDue(entry, pickedDate); picking = nil }
                            .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(14)
                .frame(width: 260)
            }
        }
    }

    /// Grouped by meeting, items can be dragged into another order.
    private var movable: some View {
        List {
            ForEach(groups, id: \.key) { group in
                Section {
                    ForEach(group.items) { entry in row(entry) }
                        .onMove { from, to in
                            var items = group.items
                            items.move(fromOffsets: from, toOffset: to)
                            model.reorderActions(meetingID: group.key, items)
                        }
                } header: {
                    header(group)
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    /// Otherwise a panel per group. Only the rows on screen are made (a List measures each one twice).
    private var panels: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.key) { group in
                    header(group)
                        .font(.ui(.headline))
                        .padding(.horizontal, 4)
                        .padding(.top, 18)
                        .padding(.bottom, 8)
                    // Item IDs are only unique within a meeting.
                    ForEach(group.items, id: \.key) { entry in
                        let first = entry.key == group.items.first?.key, last = entry.key == group.items.last?.key
                        VStack(alignment: .leading, spacing: 0) {
                            row(entry)
                                .padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            if !last { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 26) }
                        }
                        .padding(.horizontal, 14)
                        .background(Theme.panel)
                        .clipShape(UnevenRoundedRectangle(
                            topLeadingRadius: first ? Theme.radius : 0, bottomLeadingRadius: last ? Theme.radius : 0,
                            bottomTrailingRadius: last ? Theme.radius : 0, topTrailingRadius: first ? Theme.radius : 0,
                            style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
    }

    @ViewBuilder private func header(_ group: (key: String, title: String, items: [ActionEntry])) -> some View {
        if grouping == "meeting", showMeeting, let first = group.items.first, first.isTyped {
            Text("Added by you")
        } else if grouping == "meeting", showMeeting, let first = group.items.first, first.isEmail {
            Button("Email · \(first.meetingTitle) · from \(first.sender ?? "someone"), \(Self.format.string(from: first.started))") {
                model.openSource(first)
            }
            .buttonStyle(.link)
        } else if grouping == "meeting", showMeeting, let first = group.items.first {
            Button("\(Self.format.string(from: first.started)) · \(first.meetingTitle)") {
                model.selection = group.key
                model.tab = .summary
            }
            .buttonStyle(.link)
        } else if grouping != "meeting" {
            HStack {
                Text(group.title)
                Spacer()
                Text("\(group.items.count)").monospacedDigit()
            }
            .foregroundColor(group.key == "overdue" ? .red : .secondary)
        }
    }

    private var groups: [(key: String, title: String, items: [ActionEntry])] {
        switch grouping {
        case "project":
            let byProject = Dictionary(grouping: visible) { model.projectOf($0) }
            return byProject.sorted { a, b in
                if a.key.isEmpty != b.key.isEmpty { return !a.key.isEmpty }
                return a.key.localizedCaseInsensitiveCompare(b.key) == .orderedAscending
            }
            .map { pair in
                (pair.key.isEmpty ? "~none" : pair.key, pair.key.isEmpty ? "No project" : pair.key,
                 pair.value.sorted { a, b in (a.dueDate ?? "9999") < (b.dueDate ?? "9999") })
            }
        case "person":
            let byOwner = Dictionary(grouping: visible) { ($0.owner ?? "").trimmingCharacters(in: .whitespaces) }
            return byOwner.sorted { a, b in
                if a.key.isEmpty != b.key.isEmpty { return !a.key.isEmpty }
                return a.value.count != b.value.count ? a.value.count > b.value.count : a.key < b.key
            }
            .map { ($0.key.isEmpty ? "~nobody" : $0.key, $0.key.isEmpty ? "No one yet" : $0.key, $0.value) }
        case "due":
            let today = DigestModel.dayString(Date())
            let week = DigestModel.dayString(Date().addingTimeInterval(7 * 86400))
            func bucket(_ e: ActionEntry) -> Int {
                guard let d = e.dueDate else { return 4 }
                return d < today ? 0 : d == today ? 1 : d <= week ? 2 : 3
            }
            let titles = ["Overdue", "Today", "This week", "Later", "No date"]
            let keys = ["overdue", "today", "week", "later", "none"]
            let byBucket = Dictionary(grouping: visible, by: bucket)
            return (0..<5).compactMap { i in
                guard let items = byBucket[i] else { return nil }
                return (keys[i], titles[i], items.sorted { ($0.dueDate ?? "") < ($1.dueDate ?? "") })
            }
        default:
            var order: [String] = []
            var map: [String: [ActionEntry]] = [:]
            for entry in visible {
                if map[entry.meetingID] == nil { order.append(entry.meetingID) }
                map[entry.meetingID, default: []].append(entry)
            }
            return order.map { ($0, $0, map[$0] ?? []) }
        }
    }

    private func row(_ entry: ActionEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("", isOn: Binding(get: { entry.done }, set: { model.complete(entry, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .strikethrough(entry.done)
                    .foregroundColor(entry.done ? .secondary : .primary)
                DoneNoteView(model: model, entry: entry)
                if let suggestion = model.suggestion(for: entry) {
                    LooksDoneRow(model: model, entry: entry, suggestion: suggestion)
                }
                if !entry.done, let blocker = model.blocker(of: entry) {
                    Label(blocker.done ? "Unblocked: “\(blocker.text)” is done"
                                       : "Waiting for: \(blocker.text)" + (blocker.owner.map { " (\($0))" } ?? ""),
                          systemImage: blocker.done ? "lock.open" : "lock")
                        .font(.ui(.caption))
                        .foregroundColor(blocker.done ? .green : .orange)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    if let owner = entry.owner, !owner.isEmpty {
                        // In I Owe they're all yours: your name on every row says nothing.
                        if !showMeeting || !MyName.owns(owner) { Label(owner, systemImage: "person") }
                    } else if showMeeting {
                        Button("No owner yet · Mine") { model.setOwner(entry, model.myName) }
                            .buttonStyle(.link)
                            .help("Put your name on it. Right-click › Owner for someone else.")
                    }
                    if grouping != "project", showMeeting, !model.projectOf(entry).isEmpty {
                        Label(model.projectOf(entry), systemImage: "folder")
                    }
                    if let due = entry.dueDate ?? entry.due {
                        Label(DueText.label(due), systemImage: "calendar")
                            .foregroundColor(isOverdue(entry) ? .red : .secondary)
                    }
                    if let at = entry.at {
                        Button("at \(clockString(at))") { model.show(meetingID: entry.meetingID, at: at) }
                            .buttonStyle(.link)
                            .help("Show this moment in the transcript")
                    }
                    if showMeeting && grouping != "meeting" && entry.isTyped {
                        Label(model.sourceLabel(entry, format: Self.format), systemImage: "keyboard")
                    } else if showMeeting && grouping != "meeting" {
                        Button {
                            model.openSource(entry)
                        } label: {
                            Label(model.sourceLabel(entry, format: Self.format),
                                  systemImage: entry.isEmail ? "envelope" : "waveform")
                        }
                        .buttonStyle(.link)
                    }
                }
                .font(.ui(.caption))
                .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .contextMenu {
            ActionMenu(model: model, entry: entry) {
                pickedDate = entry.dueDate.flatMap { DigestModel.parseDay($0) } ?? Date()
                picking = entry
            }
        }
    }

    private func isOverdue(_ entry: ActionEntry) -> Bool {
        guard !entry.done, let d = entry.dueDate else { return false }
        return d < DigestModel.dayString(Date())
    }

}

/// What can be done with an item: its right-click menu, and the ⋯ beside a meeting's items. A view of
/// its own, so it's only worked out when it opens.
struct ActionMenu: View {
    @ObservedObject var model: LibraryModel
    let entry: ActionEntry
    var chooseDate: (() -> Void)?

    var body: some View {
        Button(entry.done ? "Mark as Not Done" : "Mark as Done") { model.complete(entry, !entry.done) }
        if entry.done {
            Button(entry.doneNote == nil ? "Add What You Did…" : "Edit What You Did…") { model.notingKey = entry.key }
        }
        Divider()
        Menu("Due") {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            Button("Today") { model.setDue(entry, today) }
            Button("Tomorrow") { model.setDue(entry, calendar.date(byAdding: .day, value: 1, to: today)) }
            Button("Next Monday") {
                model.setDue(entry, calendar.nextDate(after: today, matching: DateComponents(weekday: 2),
                                                      matchingPolicy: .nextTime))
            }
            Button("In a Week") { model.setDue(entry, calendar.date(byAdding: .day, value: 7, to: today)) }
            if let chooseDate { Button("Choose a Date…", action: chooseDate) }
            if entry.dueDate != nil {
                Divider()
                Button("No Due Date") { model.setDue(entry, nil) }
            }
        }
        Menu("Owner") {
            Button("Me (\(model.myName))") { model.setOwner(entry, model.myName) }
            Divider()
            ForEach(model.actionOwners.prefix(12), id: \.self) { name in
                Button {
                    model.setOwner(entry, name)
                } label: {
                    if name == entry.owner { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            if entry.owner != nil {
                Divider()
                Button("No One") { model.setOwner(entry, nil) }
            }
        }
        Menu("Project") {
            let current = model.projectOf(entry)
            ForEach(model.knownProjects, id: \.self) { name in
                Button {
                    model.setItemProject(entry, name)
                } label: {
                    if name == current { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            Divider()
            Button("No Project") { model.setItemProject(entry, "") }
        }
        Menu("Blocked By") {
            let project = model.projectOf(entry)
            let others = model.actions.filter { other in
                !other.done && other.key != entry.key && (project.isEmpty || model.projectOf(other) == project)
            }
            ForEach(others.prefix(20), id: \.key) { other in
                Button {
                    model.setBlockedBy(entry, other)
                } label: {
                    if other.key == entry.blockedBy { Label(other.text, systemImage: "checkmark") } else { Text(other.text) }
                }
            }
            if others.isEmpty { Text("No other open items" + (project.isEmpty ? "" : " in \(project)")) }
            if entry.blockedBy != nil {
                Divider()
                Button("Not Blocked") { model.setBlockedBy(entry, nil) }
            }
        }
        if entry.dueDate != nil, !entry.done, !RemindersAdded.contains(entry) {
            Button("Add to Reminders") { model.addToReminders([entry]) }
        }
        if !entry.done {
            if model.shelf(entry) == .current {
                Menu("Snooze") {
                    ForEach(Array(LibraryModel.snoozeChoices.enumerated()), id: \.offset) { _, choice in
                        Button(choice.0) { model.snooze(entry, until: choice.1) }
                    }
                }
            } else {
                Button("Bring Back to the List") { model.bringBack(entry) }
            }
        }
        Divider()
        if let at = entry.at {
            Button("Show in Transcript") { model.show(meetingID: entry.meetingID, at: at) }
        }
        if entry.isMeeting {
            Button("Open Meeting") { model.selection = entry.meetingID; model.tab = .summary }
        } else if entry.isEmail {
            Button("Open Email") { model.openSource(entry) }
        }
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(entry.text, forType: .string)
        }
        if model.owed(entry) == .theirs, !entry.done {
            Button("Draft a Nudge…") { model.draftNudge(entry) }
        }
        Divider()
        Button(entry.isTyped ? "Delete" : "Not a Commitment") { model.dismissItem(entry) }
    }
}

/// An action item in the column beside a meeting's summary: checkbox, text, then
/// "owner · due · at 12:40".
struct CompactActionRow: View {
    @ObservedObject var model: LibraryModel
    let entry: ActionEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Toggle("", isOn: Binding(get: { entry.done }, set: { model.complete(entry, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.text)
                    .strikethrough(entry.done)
                    .foregroundColor(entry.done ? .secondary : .primary)
                    .textSelection(.enabled)
                DoneNoteView(model: model, entry: entry)
                HStack(spacing: 0) {
                    let details = [entry.owner, (entry.dueDate ?? entry.due).map { DueText.short($0) }].compactMap { $0 }
                    Text(details.joined(separator: " · "))
                    if let at = entry.at {
                        if !details.isEmpty { Text(" · ") }
                        Button("at \(clockString(at))") { model.show(meetingID: entry.meetingID, at: at) }
                            .buttonStyle(.link)
                            .help("Show this moment in the transcript")
                    }
                }
                .font(.ui(.caption))
                .foregroundColor(.secondary)
            }
        }
        .font(.ui(.callout))
        .contextMenu { ActionMenu(model: model, entry: entry) }
    }
}

// MARK: - Selectable documents
//
// SwiftUI Text only selects within one view at a time, so the summary and transcript
// are rendered into one NSTextView: drag-select across everything, ⌘A, ⌘C, ⌘F.

extension Notification.Name {
    /// ⌘F in the meetings window: show the find bar in the transcript.
    static let twShowFind = Notification.Name("TeamsWatcherShowFind")
}

extension NSAttributedString.Key {
    /// On each transcript line: when it was said (seconds) and who said it.
    static let twStart = NSAttributedString.Key("TWStart")
    static let twSpeaker = NSAttributedString.Key("TWSpeaker")
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { handler() }
}

struct DocumentText: NSViewRepresentable {
    let text: NSAttributedString
    /// Changes when the content should be replaced (so typing elsewhere doesn't reset selection).
    let contentKey: String
    /// Character location to scroll to; a new id asks again.
    var scrollRequest: (location: Int, id: UUID)?
    /// Our own links (tw-play:, tw-chapter:); web links open in the browser.
    var onLink: ((URL) -> Void)?
    /// Items put at the top of the right-click menu for the selected text.
    var selectionMenu: ((NSAttributedString) -> [NSMenuItem])?
    /// Seconds into the recording: the transcript line said then is highlighted.
    var playhead: Double? = nil
    /// Scroll to keep the highlighted line on screen.
    var followPlayhead = false

    final class Coordinator: NSObject, NSTextViewDelegate {
        weak var textView: NSTextView?
        private var findObserver: NSObjectProtocol?

        override init() {
            super.init()
            // ⌘F: the find bar of the document on screen in the front window.
            findObserver = NotificationCenter.default.addObserver(forName: .twShowFind, object: nil, queue: .main) {
                [weak self] _ in
                guard let view = self?.textView, let window = view.window, window.isKeyWindow,
                      view.visibleRect.height > 0 else { return }
                window.makeFirstResponder(view)
                let item = NSMenuItem()
                item.tag = NSTextFinder.Action.showFindInterface.rawValue
                view.performTextFinderAction(item)
            }
        }

        deinit {
            if let findObserver { NotificationCenter.default.removeObserver(findObserver) }
        }

        var contentKey = ""
        var scrollID: UUID?
        /// Each transcript line's start and its characters, in order.
        var lines: [(start: Double, range: NSRange)] = []
        var highlighted: NSRange?

        func indexLines(_ storage: NSTextStorage) {
            lines = []
            highlighted = nil
            storage.enumerateAttribute(.twStart, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                guard let start = value as? Double else { return }
                if let last = lines.last, last.start == start, NSMaxRange(last.range) >= range.location - 2 {
                    lines[lines.count - 1].range = NSUnionRange(last.range, range)
                } else {
                    lines.append((start, range))
                }
            }
        }

        /// The line playing at *time*: the last one that started by then.
        func line(at time: Double) -> NSRange? {
            var low = 0, high = lines.count - 1, found: Int?
            while low <= high {
                let mid = (low + high) / 2
                if lines[mid].start <= time + 0.3 { found = mid; low = mid + 1 } else { high = mid - 1 }
            }
            return found.map { lines[$0].range }
        }
        var onLink: ((URL) -> Void)?
        var selectionMenu: ((NSAttributedString) -> [NSMenuItem])?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url else { return false }
            if url.scheme?.hasPrefix("tw-") == true {
                onLink?(url)
                return true
            }
            NSWorkspace.shared.open(url)
            return true
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            let range = view.selectedRange()
            guard range.length > 0, let storage = view.textStorage, let selectionMenu else { return menu }
            let items = selectionMenu(storage.attributedSubstring(from: range))
            guard !items.isEmpty else { return menu }
            for (i, item) in items.enumerated() { menu.insertItem(item, at: i) }
            menu.insertItem(.separator(), at: items.count)
            return menu
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
            textView.textContainerInset = NSSize(width: 14, height: 14)
            textView.delegate = context.coordinator
            context.coordinator.textView = textView
            textView.linkTextAttributes = [
                .foregroundColor: NSColor.linkColor,
                .cursor: NSCursor.pointingHand,
            ]
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        context.coordinator.onLink = onLink
        context.coordinator.selectionMenu = selectionMenu
        let coordinator = context.coordinator
        if coordinator.contentKey != contentKey {
            coordinator.contentKey = contentKey
            textView.textStorage?.setAttributedString(text)
            textView.scrollToBeginningOfDocument(nil)
            if let storage = textView.textStorage { coordinator.indexLines(storage) }
        }
        let current = playhead.flatMap { coordinator.line(at: $0) }
        if current != coordinator.highlighted, let layout = textView.layoutManager {
            if let old = coordinator.highlighted, NSMaxRange(old) <= textView.string.utf16.count {
                layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
            }
            coordinator.highlighted = current
            if let range = current {
                layout.addTemporaryAttribute(.backgroundColor,
                                             value: NSColor.controlAccentColor.withAlphaComponent(0.22),
                                             forCharacterRange: range)
                if followPlayhead {
                    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                    let rect = layout.boundingRect(forGlyphRange: glyphs, in: textView.textContainer!)
                        .offsetBy(dx: 0, dy: textView.textContainerInset.height)
                    let visible = textView.visibleRect
                    if !visible.insetBy(dx: 0, dy: 30).contains(rect) {
                        textView.scroll(NSPoint(x: 0, y: max(0, rect.midY - visible.height / 3)))
                    }
                }
            }
        }
        if let request = scrollRequest, request.id != context.coordinator.scrollID {
            context.coordinator.scrollID = request.id
            let location = min(request.location, textView.string.utf16.count)
            DispatchQueue.main.async {
                textView.layoutManager?.ensureLayout(for: textView.textContainer!)
                let range = NSRange(location: location, length: 0)
                if let rect = textView.layoutManager.map({ lm -> NSRect in
                    let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: location, length: 1),
                                               actualCharacterRange: nil)
                    return lm.boundingRect(forGlyphRange: glyphs, in: textView.textContainer!)
                }) {
                    textView.scroll(NSPoint(x: 0, y: max(0, rect.minY - 8)))
                } else {
                    textView.scrollRangeToVisible(range)
                }
                textView.setSelectedRange(range)
            }
        }
    }
}

enum DocumentBuilder {
    static let bodySize: CGFloat = 14

    private static func paragraph(indent: CGFloat = 0, hanging: CGFloat = 0, before: CGFloat = 0,
                                  after: CGFloat = 4) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = indent
        p.headIndent = indent + hanging
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after
        p.lineSpacing = 2
        if hanging > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: indent + hanging)] }
        return p
    }

    /// Bold, italics, code and links from one line of Markdown.
    static func inline(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor) -> NSMutableAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: s, options: options)) ?? AttributedString(s)
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            var font = NSFont.systemFont(ofSize: size, weight: intent.contains(.stronglyEmphasized) ? .semibold : weight)
            if intent.contains(.code) { font = .monospacedSystemFont(ofSize: size * 0.92, weight: .regular) }
            if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            if let link = run.link { attrs[.link] = link }
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }

    static func summary(_ markdown: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var first = true
        for raw in markdown.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let level = CGFloat(raw.prefix { $0 == " " }.count / 2)
            var line: NSMutableAttributedString
            var style: NSParagraphStyle
            if trimmed.hasPrefix("### ") {
                line = inline(String(trimmed.dropFirst(4)), size: bodySize + 0.5, weight: .semibold)
                style = paragraph(before: first ? 0 : 8)
            } else if trimmed.hasPrefix("## ") {
                line = inline(String(trimmed.dropFirst(3)), size: bodySize + 3, weight: .semibold)
                style = paragraph(before: first ? 0 : 14, after: 6)
            } else if trimmed.hasPrefix("# ") {
                line = inline(String(trimmed.dropFirst(2)), size: bodySize + 6, weight: .bold)
                style = paragraph(before: first ? 0 : 16, after: 8)
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                line = NSMutableAttributedString(string: "•\t", attributes: [
                    .font: NSFont.systemFont(ofSize: bodySize), .foregroundColor: NSColor.secondaryLabelColor])
                line.append(inline(trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces), size: bodySize))
                style = paragraph(indent: 4 + level * 18, hanging: 14)
            } else if let m = trimmed.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                line = NSMutableAttributedString(string: trimmed[m].trimmingCharacters(in: .whitespaces) + "\t",
                                                 attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .regular),
                                                              .foregroundColor: NSColor.secondaryLabelColor])
                line.append(inline(String(trimmed[m.upperBound...]), size: bodySize))
                style = paragraph(indent: 4 + level * 18, hanging: 22)
            } else {
                line = inline(trimmed, size: bodySize)
                style = paragraph(indent: level * 18, after: 8)
            }
            line.append(NSAttributedString(string: "\n"))
            line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
            out.append(line)
            first = false
        }
        return out
    }

    private static let palette: [NSColor] = [.systemBlue, .systemOrange, .systemPurple, .systemGreen,
                                             .systemPink, .systemTeal, .systemBrown, .systemIndigo]

    /// A colour for each speaker in the order they first speak, so the first eight all differ.
    static func speakerColors(_ turns: [TranscriptTurn]) -> [String: NSColor] {
        var colors: [String: NSColor] = [:]
        for turn in turns where !turn.isBookmark {
            let name = turn.speaker ?? "Unknown"
            if colors[name] == nil { colors[name] = palette[colors.count % palette.count] }
        }
        return colors
    }

    static func speakerColor(_ speaker: String?) -> NSColor {
        guard let speaker else { return .secondaryLabelColor }
        let hash = speaker.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[hash % palette.count]
    }

    /// "Chapters" under the summary: each topic's time links to it in the transcript.
    static func chapters(_ chapters: [ChapterItem]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        guard !chapters.isEmpty else { return out }
        let heading = inline("Chapters", size: bodySize + 3, weight: .semibold)
        heading.append(NSAttributedString(string: "\n"))
        heading.addAttribute(.paragraphStyle, value: paragraph(before: 14, after: 6),
                             range: NSRange(location: 0, length: heading.length))
        out.append(heading)
        for chapter in chapters {
            let line = NSMutableAttributedString(string: clockString(chapter.start), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: bodySize - 1, weight: .regular),
                .link: URL(string: "tw-chapter:\(chapter.start)")!,
                .toolTip: "Show in the transcript"])
            line.append(NSAttributedString(string: "\t"))
            line.append(inline(chapter.title, size: bodySize, weight: .semibold))
            if !chapter.gist.isEmpty {
                line.append(inline(" — " + chapter.gist, size: bodySize, color: .secondaryLabelColor))
            }
            line.append(NSAttributedString(string: "\n"))
            line.addAttribute(.paragraphStyle, value: paragraph(indent: 4, hanging: 56, after: 4),
                              range: NSRange(location: 0, length: line.length))
            out.append(line)
        }
        return out
    }

    /// The transcript, plus where each turn starts (seconds → character location). Each
    /// chapter gets a heading before the turn it starts in.
    static func transcript(_ turns: [TranscriptTurn], query: String, hasAudio: Bool,
                           chapters: [ChapterItem] = []) -> (NSAttributedString, [(Double, Int)]) {
        var nextChapter = 0
        let out = NSMutableAttributedString()
        var anchors: [(Double, Int)] = []
        let colors = speakerColors(turns)
        let body = NSFont.systemFont(ofSize: bodySize)
        let small = NSFont.monospacedDigitSystemFont(ofSize: bodySize - 2, weight: .regular)
        func time(_ seconds: Double) -> NSAttributedString {
            var attrs: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: NSColor.secondaryLabelColor]
            if hasAudio {
                attrs[.link] = URL(string: "tw-play:\(seconds)")!
                attrs[.toolTip] = "Play from here"
            }
            return NSAttributedString(string: clockString(seconds), attributes: attrs)
        }
        for turn in turns {
            let start = out.length
            if turn.isBookmark {
                let line = NSMutableAttributedString(string: "★ Bookmark at \(clockString(turn.start))", attributes: [
                    .font: NSFont.systemFont(ofSize: bodySize - 1, weight: .semibold), .foregroundColor: NSColor.systemOrange])
                if let note = turn.note {
                    line.append(NSAttributedString(string: " — \(note)", attributes: [
                        .font: NSFont.systemFont(ofSize: bodySize - 1), .foregroundColor: NSColor.systemOrange]))
                }
                line.append(NSAttributedString(string: "\n"))
                line.addAttribute(.paragraphStyle, value: paragraph(before: 4, after: 10),
                                  range: NSRange(location: 0, length: line.length))
                out.append(line)
                continue
            }
            var due: ChapterItem?
            while nextChapter < chapters.count, chapters[nextChapter].start <= turn.start + 0.5 {
                due = chapters[nextChapter]
                nextChapter += 1
            }
            if let chapter = due {
                let heading = NSMutableAttributedString(string: chapter.title, attributes: [
                    .font: NSFont.systemFont(ofSize: bodySize + 3, weight: .semibold), .foregroundColor: NSColor.labelColor])
                if !chapter.gist.isEmpty {
                    heading.append(NSAttributedString(string: "\n" + chapter.gist, attributes: [
                        .font: NSFont.systemFont(ofSize: bodySize - 1), .foregroundColor: NSColor.secondaryLabelColor]))
                }
                heading.append(NSAttributedString(string: "\n"))
                heading.addAttribute(.paragraphStyle, value: paragraph(before: out.length == 0 ? 0 : 22, after: 4),
                                     range: NSRange(location: 0, length: heading.length))
                out.append(heading)
            }
            anchors.append((turn.start, start))
            let header = NSMutableAttributedString(string: turn.speaker ?? "Unknown", attributes: [
                .font: NSFont.systemFont(ofSize: bodySize, weight: .semibold), .foregroundColor: colors[turn.speaker ?? "Unknown"] ?? speakerColor(turn.speaker)])
            header.append(NSAttributedString(string: "   ", attributes: [.font: body]))
            header.append(time(turn.start))
            header.append(NSAttributedString(string: "\n"))
            header.addAttribute(.paragraphStyle, value: paragraph(before: out.length == 0 ? 0 : 10, after: 2),
                                range: NSRange(location: 0, length: header.length))
            out.append(header)
            for line in turn.lines {
                let text = NSMutableAttributedString(string: line.text + "\n", attributes: [
                    .font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph(after: 3),
                    .toolTip: clockString(line.start), .twStart: line.start, .twSpeaker: turn.speaker ?? ""])
                if let translation = line.translation {
                    let italic = NSFontManager.shared.convert(NSFont.systemFont(ofSize: bodySize - 0.5),
                                                              toHaveTrait: .italicFontMask)
                    text.append(NSAttributedString(string: "↳ " + translation + "\n", attributes: [
                        .font: italic, .foregroundColor: NSColor.secondaryLabelColor,
                        .paragraphStyle: paragraph(indent: 0, after: 5)]))
                }
                out.append(text)
            }
        }
        highlight(out, query)
        return (out, anchors)
    }

    static func highlight(_ text: NSMutableAttributedString, _ query: String) {
        let haystack = text.string as NSString
        for word in query.split(separator: " ") where word.count > 1 {
            var range = NSRange(location: 0, length: haystack.length)
            while true {
                let found = haystack.range(of: String(word), options: .caseInsensitive, range: range)
                if found.location == NSNotFound { break }
                text.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.45), range: found)
                let next = found.location + found.length
                range = NSRange(location: next, length: haystack.length - next)
            }
        }
    }
}

/// Fix a misheard name or term in this meeting or every meeting, and spell it right from now on.
struct CorrectSpellingSheet: View {
    @ObservedObject var model: LibraryModel
    let meeting: MeetingItem
    @State var wrong: String
    @State private var right = ""
    @State private var everywhere = true
    @State private var remember = true
    @State private var count: (replacements: Int, meetings: Int)?
    @State private var counting = false
    @State private var error: String?

    init(model: LibraryModel, meeting: MeetingItem, wrong: String) {
        self.model = model
        self.meeting = meeting
        _wrong = State(initialValue: wrong)
        _right = State(initialValue: wrong)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Correct Spelling").font(.ui(.title3).bold())
            Text("Replaces whole words, any capitalisation, in the transcript, notes, summary, action items, "
                 + "chapters and follow-up email.")
                .font(.ui(.callout)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Replace").foregroundColor(.secondary)
                    TextField("Will Rocks", text: $wrong).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("With").foregroundColor(.secondary)
                    TextField("Will Rox", text: $right).textFieldStyle(.roundedBorder)
                }
            }
            Picker("", selection: $everywhere) {
                Text("In every meeting").tag(true)
                Text("Only in this meeting").tag(false)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Toggle("Add “\(right.isEmpty ? "it" : right)” to Spell These Correctly, so later calls get it right",
                   isOn: $remember)
            HStack(spacing: 6) {
                if counting { ProgressView().controlSize(.small) }
                if let error {
                    Text(error).foregroundColor(.red)
                } else if let count {
                    Text(count.replacements == 0 ? "Not found."
                         : "\(count.replacements) to replace in \(count.meetings) meeting\(count.meetings == 1 ? "" : "s").")
                        .foregroundColor(.secondary)
                }
            }
            .font(.ui(.callout))
            HStack {
                Spacer()
                Button("Cancel") { model.correction = nil }.keyboardShortcut(.cancelAction)
                Button("Replace") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready || (count?.replacements ?? 1) == 0 || counting)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear(perform: recount)
        .onChange(of: wrong) { recount() }
        .onChange(of: everywhere) { recount() }
    }

    private var ready: Bool {
        let w = wrong.trimmingCharacters(in: .whitespaces), r = right.trimmingCharacters(in: .whitespaces)
        return !w.isEmpty && !r.isEmpty && w != r
    }

    private var args: [String] {
        var a = ["correct", wrong.trimmingCharacters(in: .whitespaces), right.trimmingCharacters(in: .whitespaces)]
        if !everywhere { a += ["--folder", model.folder(meeting.id).path] }
        return a
    }

    private func recount() {
        guard !wrong.trimmingCharacters(in: .whitespaces).isEmpty else { count = nil; return }
        counting = true
        error = nil
        let query = wrong
        var a = args
        if a[2].isEmpty { a[2] = "x" }  // only counting
        OwnscribeJSON.run(model.ownscribePath, a + ["--dry-run", "--json"]) { data in
            guard query == wrong else { return }
            counting = false
            if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                count = (object["replacements"] as? Int ?? 0, object["meetings"] as? Int ?? 0)
            } else {
                error = "Couldn't count the matches."
            }
        }
    }

    private func apply() {
        let a = args + (remember ? ["--remember"] : [])
        model.correction = nil
        model.run(a, message: "Correcting the spelling…") {
            if remember { NotificationCenter.default.post(name: .twVocabularyChanged, object: nil) }
        }
    }
}

extension Notification.Name {
    static let twVocabularyChanged = Notification.Name("twVocabularyChanged")
}



// MARK: - Dropping emails and recordings on the window

/// The meetings window's content. It takes drops itself (rather than through SwiftUI), because
/// Outlook and Mail hand over a dragged email as a promised file, which SwiftUI's drop doesn't
/// receive. Takes .eml files, emails dragged from Outlook or Mail, and audio or video to import.
final class DropHostingView<Content: View>: NSHostingView<Content> {
    var onEmails: ([URL]) -> Void = { _ in }
    var onMedia: ([URL]) -> Void = { _ in }
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.qualityOfService = .userInitiated
        return q
    }()

    private static var emailType: NSPasteboard.PasteboardType { .init(UTType.emailMessage.identifier) }
    private static var ours: [NSPasteboard.PasteboardType] {
        NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) } + [.fileURL, emailType]
    }

    required init(rootView: Content) {
        super.init(rootView: rootView)
        super.registerForDraggedTypes(Self.ours)
    }

    required init?(coder: NSCoder) { nil }

    // SwiftUI sets its own drag types on updates; keep ours alongside.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {
        super.registerForDraggedTypes(Array(Set(newTypes + Self.ours)))
    }

    override func unregisterDraggedTypes() {
        super.unregisterDraggedTypes()
        super.registerForDraggedTypes(Self.ours)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { accepts(sender) ? .copy : [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { accepts(sender) ? .copy : [] }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { accepts(sender) }

    private func fileURLs(_ pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func accepts(_ info: NSDraggingInfo) -> Bool {
        let pasteboard = info.draggingPasteboard
        let files = fileURLs(pasteboard)
        if !files.isEmpty { return files.contains { Self.isEmail($0) || Self.isMedia($0) } }
        return pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
            || pasteboard.availableType(from: [Self.emailType]) != nil
    }

    static func isEmail(_ url: URL) -> Bool { ["eml", "emlx"].contains(url.pathExtension.lowercased()) }

    static func isMedia(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .audiovisualContent) ?? false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        let files = fileURLs(pasteboard)
        if !files.isEmpty {
            deliver(files)
            return true
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TeamsWatcherDrops/\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
        if receivers.isEmpty {
            // The email's text itself on the pasteboard.
            guard let data = pasteboard.data(forType: Self.emailType) else { return false }
            let url = dir.appendingPathComponent("Email.eml")
            guard (try? data.write(to: url)) != nil else { return false }
            deliver([url])
            return true
        }
        let group = DispatchGroup()
        let lock = NSLock()
        var received: [URL] = []
        for receiver in receivers {
            let expected = max(1, receiver.fileNames.count)
            var left = expected
            for _ in 0..<expected { group.enter() }
            receiver.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: queue) { url, error in
                lock.lock()
                if error == nil { received.append(url) }
                let done = left > 0
                left -= 1
                lock.unlock()
                if done { group.leave() }
            }
        }
        group.notify(queue: .main) { [weak self] in self?.deliver(received) }
        return true
    }

    /// Sorts what was dropped into emails and recordings, and hands them on (on the main queue).
    private func deliver(_ urls: [URL]) {
        var emails: [URL] = []
        var media: [URL] = []
        for url in urls {
            if Self.isMedia(url) {
                media.append(url)
            } else if url.pathExtension.lowercased() == "emlx", let eml = Self.emlFromEmlx(url) {
                emails.append(eml)
            } else if url.pathExtension.isEmpty {
                // A promised email saved without an extension.
                let renamed = url.appendingPathExtension("eml")
                emails.append((try? FileManager.default.moveItem(at: url, to: renamed)) != nil ? renamed : url)
            } else {
                emails.append(url)  // .eml, or something ownscribe will say it can't read
            }
        }
        DispatchQueue.main.async { [weak self] in
            if !emails.isEmpty { self?.onEmails(emails) }
            if !media.isEmpty { self?.onMedia(media) }
        }
    }

    /// Mail's own .emlx: a line with the message's length, the message, then Mail's notes.
    static func emlFromEmlx(_ url: URL) -> URL? {
        guard let data = try? Data(contentsOf: url), let newline = data.firstIndex(of: 0x0A),
              let length = Int(String(decoding: data[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespaces))
        else { return nil }
        let start = data.index(after: newline)
        let message = data[start..<min(data.endIndex, start + length)]
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("TeamsWatcherDrops/\(UUID().uuidString).eml")
        try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? Data(message).write(to: out)) != nil ? out : nil
    }
}


/// Under a closed item: what you did, or (right after ticking it) a field to say so.
/// Return saves, Esc or Skip leaves it blank. Right-click › Edit What You Did… opens it again.
struct DoneNoteView: View {
    @ObservedObject var model: LibraryModel
    let entry: ActionEntry
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        if entry.done && model.notingKey == entry.key {
            HStack(spacing: 6) {
                TextField("What did you do? (optional, e.g. “Sent the runbook to Dev”)", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(save)
                    .onExitCommand { model.notingKey = nil }
                Button("Save", action: save)
                    .controlSize(.small)
                Button("Skip") { model.notingKey = nil }
                    .controlSize(.small)
            }
            .font(.ui(.caption))
            .onAppear {
                text = entry.doneNote ?? ""
                DispatchQueue.main.async { focused = true }
            }
        } else if entry.done, entry.doneNote != nil || entry.doneAt != nil {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "checkmark.bubble")
                Text(Self.line(entry))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .font(.ui(.caption))
            .foregroundColor(.secondary)
            .help(entry.doneNote == nil ? "Right-click › Add What You Did… to note it" : "What you did to close it")
        }
    }

    private func save() {
        model.setDoneNote(entry, text)
        model.notingKey = nil
    }

    /// "Done Dec 21: Sent the runbook to Dev".
    static func line(_ entry: ActionEntry) -> String {
        var when = "Done"
        if let day = entry.doneAt.flatMap({ DigestModel.parseDay($0) }) {
            let f = DateFormatter()
            f.setLocalizedDateFormatFromTemplate("MMM d")
            when += " " + f.string(from: day)
        }
        return entry.doneNote.map { "\(when): \($0)" } ?? when
    }
}
