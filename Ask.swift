// Ask: questions across your calls, emails and commitments, in the window and in a small panel.
//
// Each question runs `ownscribe ask --json "<question>"`, which finds the relevant
// passages and has the local model (llama.cpp) answer with numbered sources. Its output
// is one JSON object per line: status, question (a follow-up written out), token (streamed answer
// text), answer, sources, error. The questions before it go along, so one can follow up on another.
// Nothing leaves the Mac.

import AppKit
import SwiftUI

struct AskSource: Identifiable {
    let id = UUID()
    let ref: Int
    let title: String
    let date: String
    let time: String
    let at: String
    let notes: String
    /// "transcript", "summary", …, "email" or "commitment".
    let kind: String
    let folder: String
    /// Seconds into the call, when it's from the transcript.
    let start: Double?
    /// For a commitment: its ID, and where it came from ("meeting", "email" or "typed").
    let item: String
    let origin: String

    var symbol: String {
        kind == "commitment" ? "checklist" : kind == "email" ? "envelope" : "waveform"
    }

    var label: String {
        if kind == "commitment" { return "[\(ref)] Commitment · \(date) · \(title)" }
        if kind == "email" { return "[\(ref)] Email · \(date) · \(title)" }
        let place = at.isEmpty ? "summary" : "at \(at)"
        return "[\(ref)] \(date) \(time) · \(title) (\(place))"
    }
}

extension AskSource {
    /// One entry of ownscribe's "sources" event (Ask and Draft a Reply).
    init(json s: [String: Any]) {
        self.init(ref: s["ref"] as? Int ?? 0,
                  title: s["title"] as? String ?? "",
                  date: s["date"] as? String ?? "",
                  time: s["time"] as? String ?? "",
                  at: s["at"] as? String ?? "",
                  notes: s["notes"] as? String ?? "",
                  kind: s["kind"] as? String ?? "",
                  folder: s["folder"] as? String ?? "",
                  start: (s["start"] as? NSNumber)?.doubleValue,
                  item: s["item"] as? String ?? "",
                  origin: s["origin"] as? String ?? "")
    }
}

final class AskExchange: ObservableObject, Identifiable {
    let id = UUID()
    let question: String
    /// A follow-up as it was searched for ("Who owns the pricing change?"), when that's not what was typed.
    @Published var lookedFor: String?
    @Published var answer = ""
    @Published var status: String? = "Searching…"
    @Published var sources: [AskSource] = []
    @Published var error: String?
    @Published var done = false

    init(question: String) { self.question = question }
}

final class AskModel: ObservableObject {
    @Published var exchanges: [AskExchange] = []
    @Published var input = ""
    @Published var busy = false
    var ownscribePath = ""
    /// When set, questions are about this one meeting's folder.
    var folder: String?
    /// Opens what a source points at: the moment in the call, the email or the commitment.
    var openSource: ((AskSource) -> Void)?
    /// When set (and there's no folder), only this project's meetings are searched.
    @Published var project = ""
    private var process: Process?

    static let examples = [
        "What did we decide in yesterday's meetings?",
        "What was I asked to do last week?",
        "What do I owe the client this week?",
    ]

    static let meetingExamples = [
        "What was decided?",
        "What was I asked to do?",
        "What questions were left open?",
    ]

    func ask(_ text: String? = nil) {
        let question = (text ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !busy else { return }
        input = ""
        // Answered ones only, each as it was searched for. ownscribe takes the last few.
        let earlier = exchanges.suffix(6).filter { $0.done && $0.error == nil && !$0.answer.isEmpty }
            .map { ["question": $0.lookedFor ?? $0.question, "answer": $0.answer] }
        let exchange = AskExchange(question: question)
        exchanges.append(exchange)
        busy = true
        run(question, exchange, earlier: earlier)
    }

    func stop() {
        process?.terminate()
    }

    func clear() {
        guard !busy else { return }
        exchanges.removeAll()
    }

    private func run(_ question: String, _ exchange: AskExchange, earlier: [[String: String]]) {
        guard FileManager.default.isExecutableFile(atPath: ownscribePath) else {
            finish(exchange, status: -1, errorText: "ownscribe wasn't found at \(ownscribePath).")
            return
        }
        let errorURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("teamswatcher-ask-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ownscribePath)
        let scope = folder.map { ["--folder", $0] } ?? (project.isEmpty ? [] : ["--project", project])
        let history = earlier.isEmpty ? nil : try? JSONSerialization.data(withJSONObject: earlier)
        process.arguments = ["ask", "--json"] + scope + (history == nil ? [] : ["--history", "-"]) + ["--", question]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = shellPath
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = (try? FileHandle(forWritingTo: errorURL)) ?? FileHandle.nullDevice
        let input = Pipe()  // not an argument: those can be seen by other programs
        if history == nil { process.standardInput = FileHandle.nullDevice } else { process.standardInput = input }

        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: errorURL)
            finish(exchange, status: -1, errorText: "Couldn't start ownscribe: \(error.localizedDescription)")
            return
        }
        self.process = process
        if let history {
            DispatchQueue.global(qos: .userInitiated).async {
                try? input.fileHandleForWriting.write(contentsOf: history)
                try? input.fileHandleForWriting.close()
            }
        }

        // Read the JSON lines as they arrive, so the answer appears while it is written.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let handle = output.fileHandleForReading
            var pending = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break } // end of output
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 0x0A) {
                    let line = Data(pending[pending.startIndex..<newline])
                    pending = Data(pending[pending.index(after: newline)...])
                    DispatchQueue.main.async { self?.handle(line, exchange) }
                }
            }
            if !pending.isEmpty {
                let line = pending
                DispatchQueue.main.async { self?.handle(line, exchange) }
            }
            process.waitUntilExit()
            let errorText = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: errorURL)
            let status = process.terminationStatus
            DispatchQueue.main.async { self?.finish(exchange, status: status, errorText: errorText) }
        }
    }

    private func handle(_ line: Data, _ exchange: AskExchange) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let event = object["event"] as? String else { return }
        switch event {
        case "status":
            exchange.status = object["message"] as? String
        case "question":
            exchange.lookedFor = object["text"] as? String
        case "token":
            exchange.answer += object["text"] as? String ?? ""
        case "answer":
            exchange.answer = object["text"] as? String ?? exchange.answer
        case "sources":
            let list = object["sources"] as? [[String: Any]] ?? []
            exchange.sources = list.map(AskSource.init(json:))
        case "error":
            exchange.error = object["message"] as? String
        default:
            break
        }
    }

    private func finish(_ exchange: AskExchange, status: Int32, errorText: String) {
        process = nil
        busy = false
        exchange.done = true
        exchange.status = nil
        if status == 15 || status == 143 {
            if exchange.answer.isEmpty { exchange.error = "Stopped." }
        } else if status != 0, exchange.error == nil {
            let detail = errorText.trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = detail.split(separator: "\n").suffix(6).joined(separator: "\n")
            exchange.error = tail.isEmpty ? "ownscribe exited with status \(status)." : tail
            log("Ask My Meetings failed (status \(status)): \(tail)")
        }
    }
}

// MARK: - Views

struct AskView: View {
    @ObservedObject var model: AskModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if model.exchanges.isEmpty {
                            AskIntro(model: model)
                        }
                        ForEach(model.exchanges) { exchange in
                            ExchangeView(exchange: exchange, openSource: model.openSource).id(exchange.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.exchanges.count) {
                    withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                if !model.exchanges.isEmpty {
                    Button {
                        model.clear()
                    } label: {
                        Image(systemName: "square.and.pencil").accessibilityLabel("New Conversation")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.busy)
                    .help("Clear these questions and start a new conversation")
                }
                if model.folder == nil {
                    let projects = ProjectsFile.names
                    if !projects.isEmpty {
                        Picker("", selection: $model.project) {
                            Text("Everything").tag("")
                            ForEach(projects, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .help("Search everything, or just one project's calls and emails")
                    }
                }
                TextField(!model.exchanges.isEmpty ? "Ask a follow-up, or something new…"
                          : model.folder == nil ? "Ask about your calls, emails and to-dos…" : "Ask about this meeting…", text: $model.input, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .onSubmit { model.ask() }
                    .disabled(model.busy)
                if model.busy {
                    Button("Stop") { model.stop() }
                } else {
                    Button("Ask") { model.ask() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(12)
        }
        .frame(minWidth: 480, minHeight: 420)
    }
}

struct AskIntro: View {
    @ObservedObject var model: AskModel

    static let blurb = """
        Answers come from the local model on this Mac and link to the call, email or commitment they're based on. \
        Ask in your own words, and follow up with things like "who owns that?". You can name a time, \
        like "yesterday", "last week" or "on Monday". If setup couldn't download the model, \
        the first question does (about \(Int((Double(SummaryModelOption.recommended.bytes) / 1e9).rounded())) GB).
        """

    static let meetingBlurb = """
        Answers come from the local model on this Mac, using only this meeting's transcript and summary.
        """

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.folder == nil ? "Ask across your calls, emails and commitments."
                                     : "Ask about this meeting.")
                .font(.ui(.headline))
            Text(model.folder == nil ? Self.blurb : Self.meetingBlurb)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(model.folder == nil ? AskModel.examples : AskModel.meetingExamples, id: \.self) { example in
                Button(example) { model.ask(example) }
                    .buttonStyle(.link)
            }
        }
    }
}

struct ExchangeView: View {
    @ObservedObject var exchange: AskExchange
    var openSource: ((AskSource) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(exchange.question)
                .font(.ui(.headline))
                .textSelection(.enabled)
            if let lookedFor = exchange.lookedFor {
                Text("Looked for: \(lookedFor)")
                    .font(.ui(.caption)).foregroundColor(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !exchange.answer.isEmpty {
                Text(markdown(exchange.answer))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let status = exchange.status, !exchange.done {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundColor(.secondary)
                }
            }
            if let error = exchange.error {
                Text(error)
                    .foregroundColor(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !exchange.sources.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sources").font(.ui(.caption)).foregroundColor(.secondary)
                    ForEach(exchange.sources) { source in
                        Button {
                            if let openSource { openSource(source) } else { openInTextEditor(source.notes) }
                        } label: {
                            Label(source.label, systemImage: source.symbol)
                        }
                            .buttonStyle(.link)
                            .help("Open where this came from")
                            .contextMenu {
                                Button("Show in Finder") { openOrReveal(source.notes, reveal: true) }
                            }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
