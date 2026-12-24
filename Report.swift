// Report a Problem: one text file with what's needed to find out what went wrong, to send to whoever
// helps you with TeamsWatcher. You see all of it first, and nothing is sent by itself.
//
// The logs have meeting names, people and even summaries in them. So only lines known to be about the
// app itself are taken (ReportText.safe, .cut and .problem), not everything minus what looks private.

import AppKit
import SwiftUI

enum ReportText {
    /// Lines of the app's log that are only about the app, by how they start.
    static let safe = [
        "TeamsWatcher started", "Notification", "Auto-start", "ownscribe exited", "ownscribe stopped", "ownscribe not found",
        "Started ownscribe", "Stop requested", "Failed to launch ownscribe", "Short call", "Looking for calls",
        "Skipping current call", "Save Recording", "Couldn't register", "Couldn't write the", "Live captions stopped",
        "Live voices stopped", "Setup:", "Open at login", "Update", "Updating", "Transcription settings saved",
        "Mail check", "Mail sync", "Forgot all voices", "Tidy finished", "Catching up older", "Catching up paused",
        "Stopped ownscribe", "Backup:", "Restore:", "Search by meaning:", "Calendar: no meeting", "Call ended",
        "Waiting for the AI models",
    ]
    /// Lines whose start is about the app and whose rest may not be: kept up to the text given.
    static let cut = [
        ("ownscribe finished with status", ";"), ("Settings saved", "."), ("Config reloaded", "."),
        ("Cut-off call", ":"), ("Command failed", ":"), ("Ask My Meetings failed", ":"), ("Draft failed", ":"),
        ("Naming speakers failed", ":"), ("Catching up stopped", ":"), ("Couldn't read transcription settings", ":"),
        ("Couldn't save transcription settings", ":"), ("Config parse error", ":"), ("Can't open", "/"),
        ("Couldn't add to Reminders", ":"), ("Polish failed", ","),
    ]
    /// Lines of a call's own log that say what went wrong. The rest of it is the call.
    private static let problem = try! NSRegularExpression(
        pattern: #"^(Error|Warning|Usage)\b|^Traceback |^\s+File "|^[A-Za-z_.]*(Error|Exception|Interrupt)(:|$)"#)

    static func appLine(_ line: String) -> String? {
        guard let range = line.range(of: #"^\S+ \S+ "#, options: .regularExpression) else { return nil }
        let when = line[range], message = String(line[range.upperBound...])
        if message.hasSuffix("the microphone") || safe.contains(where: message.hasPrefix) { return line }
        guard let (start, end) = cut.first(where: { message.hasPrefix($0.0) }) else { return nil }
        let after = message.index(message.startIndex, offsetBy: start.count)
        let stop = message.range(of: end, range: after..<message.endIndex)?.lowerBound ?? after
        return "\(when)\(message[..<stop])"
    }

    static func problemLines(_ text: String) -> [String] {
        let plain = text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        return plain.components(separatedBy: CharacterSet(charactersIn: "\r\n")).filter {
            problem.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil
        }.map { String($0.prefix(300)) }
    }

    /// *text* without names of meetings, email addresses, or who's logged in.
    static func scrub(_ text: String, home: String = NSHomeDirectory(), names: [String] = [NSUserName(), NSFullUserName()]) -> String {
        var out = text.replacingOccurrences(of: home, with: "~")
        for (pattern, with) in [
            // "2026-12-24 Thu 14.05 – Title" and the older "2026-12-24 1405 - Title".
            (#"(\d{4}-\d{2}-\d{2}[ _](?:\w{3} )?\d{2}[.:]?\d{2}(?: \(\d+\))?) ?[–-] ?[^/\n"'\]]+"#, "$1 – (title)"),
            (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "(email)"),
            (#"/Users/[^/\s"']+"#, "/Users/user"),
        ] { out = out.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        for name in names where name.count > 2 {
            out = out.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b", with: "user",
                                           options: [.regularExpression, .caseInsensitive])
        }
        return out
    }

    /// What a crash report says happened, and where in the app.
    static func crash(_ text: String) -> String? {
        guard let newline = text.firstIndex(of: "\n"),
              let body = try? JSONSerialization.jsonObject(with: Data(text[newline...].utf8)) as? [String: Any] else { return nil }
        let exception = body["exception"] as? [String: Any] ?? [:], end = body["termination"] as? [String: Any] ?? [:]
        var lines = ["\(body["captureTime"] as? String ?? "?"): \(exception["type"] as? String ?? "?") "
            + "\(exception["signal"] as? String ?? "") \(end["indicator"] as? String ?? "")"]
        let threads = body["threads"] as? [[String: Any]] ?? [], images = body["usedImages"] as? [[String: Any]] ?? []
        let faulting = body["faultingThread"] as? Int ?? 0
        if threads.indices.contains(faulting) {
            for frame in (threads[faulting]["frames"] as? [[String: Any]] ?? []).prefix(20) {
                let index = frame["imageIndex"] as? Int ?? -1
                let image = images.indices.contains(index) ? images[index]["name"] as? String ?? "?" : "?"
                lines.append("  \(image)  \(frame["symbol"] as? String ?? "+\(frame["imageOffset"] as? Int ?? 0)")")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func recent(_ folder: URL, days: Double, _ wanted: (String) -> Bool) -> [URL] {
        let key = URLResourceKey.contentModificationDateKey
        func changed(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [key]))?.contentModificationDate ?? .distantPast }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [key])) ?? []
        return files.filter { wanted($0.lastPathComponent) && changed($0) > Date().addingTimeInterval(-days * 86400) }
            .sorted { changed($0) > changed($1) }
    }

    /// Everything but your own words about it. Reads files: not for the main thread.
    static func collect(details: [String]) -> String {
        var parts = [details.joined(separator: "\n")]
        let folder = URL(fileURLWithPath: logDirectory)
        let read = { (url: URL) in (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

        let app = read(folder.appendingPathComponent("teamswatcher.log")).components(separatedBy: "\n").compactMap(appLine)
        parts.append("What the app did lately\n" + (app.isEmpty ? "(nothing)" : app.suffix(150).joined(separator: "\n")))

        let calls = recent(folder, days: 14) { $0.hasPrefix("ownscribe-") && $0.hasSuffix(".log") }.compactMap { url -> String? in
            let lines = problemLines(read(url))
            return lines.isEmpty ? nil : url.lastPathComponent + "\n" + lines.suffix(40).joined(separator: "\n")
        }
        if !calls.isEmpty { parts.append("Problems while recording or writing up\n" + calls.prefix(5).joined(separator: "\n\n")) }

        let reports = URL(fileURLWithPath: expand("~/Library/Logs/DiagnosticReports"))
        let crashes = recent(reports, days: 30) { $0.hasPrefix("TeamsWatcher") && $0.hasSuffix(".ips") }.prefix(3)
            .compactMap { crash(read($0)) }
        if !crashes.isEmpty { parts.append("Crashes\n" + crashes.joined(separator: "\n\n")) }
        return scrub(parts.joined(separator: "\n\n"))
    }
}

final class ReportModel: ObservableObject {
    @Published var words = ""
    @Published var details: String?

    var text: String {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return "TeamsWatcher problem report\n\nWhat happened\n\(words.isEmpty ? "(not described)" : words)\n\n\(details ?? "")\n"
    }

    func collect(_ lines: [String]) {
        details = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let text = ReportText.collect(details: lines)
            DispatchQueue.main.async { self?.details = text }
        }
    }

    static var fileName: String { "TeamsWatcher Report \(DigestModel.dayString(Date())).txt" }

    func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.fileName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            tellFailed("Couldn't save the report", error.localizedDescription)
        }
    }

    /// Mail, Messages, AirDrop, …: macOS's own menu, and you still press Send there.
    func share(from view: NSView) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("report-\(UUID().uuidString)")
        let url = folder.appendingPathComponent(Self.fileName)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return tellFailed("Couldn't prepare the report", error.localizedDescription)
        }
        NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Where the Share menu opens from.
private struct Anchor: NSViewRepresentable {
    let found: (NSView) -> Void
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { found(view) }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct ReportView: View {
    @ObservedObject var model: ReportModel
    @State private var copied = false
    @State private var anchor: NSView?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Report a Problem").font(.ui(.title2).bold())
                Text("Say what happened, then send the report to whoever helps you with TeamsWatcher.")
                    .foregroundColor(.secondary)
            }
            TextEditor(text: $model.words)
                .font(.body)
                .frame(height: 90)
                .padding(6)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.15)))
                .overlay(alignment: .topLeading) {
                    if model.words.isEmpty {
                        Text("What were you doing, and what went wrong?")
                            .foregroundColor(.secondary).padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("What happened")
            Text("Also in the report").font(.ui(.headline))
            ScrollView {
                Text(model.details ?? "Collecting…")
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            Text("This is everything in it: versions, permissions, what the app did and errors. Transcripts, summaries, "
                 + "meeting names and who was there are left out. Nothing is sent until you send it.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(copied ? "Copied" : "Copy") {
                    model.copy()
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                Spacer()
                Button("Save…") { model.save() }
                Button("Share…") { if let anchor { model.share(from: anchor) } }
                    .background(Anchor { anchor = $0 })
                    .buttonStyle(.borderedProminent)
            }
            .disabled(model.details == nil)
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 520)
    }
}
