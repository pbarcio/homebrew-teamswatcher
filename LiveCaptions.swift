// Live Captions: what's being said on the call, as it's said, optionally translated.
//
// While recording, ownscribe's audio helper streams your mic and the call audio (16 kHz mono)
// to a Unix socket that LiveAudioServer listens on. When the Live Captions window is open,
// each side goes to its own on-device SpeechTranscriber (macOS 26), and finished lines can be
// translated on-device with the Translation framework. Nothing leaves the Mac, and none of
// this changes the saved transcript, which Whisper still makes after the call.

import AppKit
import AVFAudio
import Speech
import SwiftUI
import Translation

/// Languages offered for live captions (spoken) and translation (target).
let liveLanguages: [(id: String, name: String)] = [
    ("en-US", "English"), ("es-US", "Spanish"), ("pt-BR", "Portuguese"),
    ("fr-FR", "French"), ("de-DE", "German"), ("it-IT", "Italian"),
]

func liveLanguageName(_ id: String) -> String {
    liveLanguages.first { $0.id == id || $0.id.hasPrefix(id + "-") }?.name ?? id
}

/// The base language code ("es" for "es-US").
func liveLanguageCode(_ id: String) -> String {
    String(id.split(separator: "-").first ?? Substring(id))
}

// MARK: - Audio from the helper

/// Listens on a Unix socket for the audio helper's frames:
/// [source: UInt8 (0 mic, 1 system)][count: UInt32 little-endian][count × Float32 at 16 kHz].
final class LiveAudioServer {
    let path: String
    /// Called on the server's own thread.
    var onAudio: ((UInt8, [Float]) -> Void)?

    private let listenFD: Int32
    private let lock = NSLock()
    private var stopped = false

    init?() {
        path = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("tw-live-\(UUID().uuidString.prefix(8)).sock")
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 2) == 0 else {
            close(fd)
            unlink(path)
            return nil
        }
        listenFD = fd
        let thread = Thread { [self] in acceptLoop() }
        thread.name = "TeamsWatcher live audio"
        thread.start()
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    /// Waits until *fd* has data, checking twice a second whether we've been stopped.
    private func waitReadable(_ fd: Int32) -> Bool {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while !isStopped {
            let r = poll(&pfd, 1, 500)
            if r > 0 { return true }
            if r < 0 && errno != EINTR { return false }
        }
        return false
    }

    private func readFully(_ fd: Int32, _ pointer: UnsafeMutableRawPointer, _ count: Int) -> Bool {
        var offset = 0
        while offset < count {
            guard waitReadable(fd) else { return false }
            let n = read(fd, pointer + offset, count - offset)
            if n <= 0 { return false }
            offset += n
        }
        return true
    }

    private func acceptLoop() {
        defer {
            close(listenFD)
            unlink(path)
        }
        while waitReadable(listenFD) {
            let client = accept(listenFD, nil, nil)
            if client < 0 { continue }
            readLoop(client)
            close(client)
        }
    }

    private func readLoop(_ fd: Int32) {
        var header = [UInt8](repeating: 0, count: 5)
        while header.withUnsafeMutableBytes({ readFully(fd, $0.baseAddress!, 5) }) {
            let count = Int(UInt32(header[1]) | UInt32(header[2]) << 8 | UInt32(header[3]) << 16
                            | UInt32(header[4]) << 24)
            guard count > 0, count < 1_000_000 else { return }
            var samples = [Float](repeating: 0, count: count)
            guard samples.withUnsafeMutableBytes({ readFully(fd, $0.baseAddress!, count * 4) }) else { return }
            onAudio?(header[0], samples)
        }
    }
}

// MARK: - Speech

/// One side of the call (your mic, or everyone else) going through an on-device transcriber.
@available(macOS 26.0, *)
final class LiveTranscriber: @unchecked Sendable {
    private let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                            channels: 1, interleaved: false)!
    private let lock = NSLock()
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var analyzerFormat: AVAudioFormat?
    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?

    /// Prepares the model (downloading it the first time) and starts listening.
    func start(locale: Locale,
               onDownload: @escaping @Sendable () -> Void,
               onResult: @escaping @Sendable (String, Bool) -> Void,
               onFailure: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onDownload()
            try await request.downloadAndInstall()
        }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber],
                                                                   considering: inputFormat) ?? inputFormat
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(200))
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        // Names and terms from "Spell these correctly", so they're heard right.
        let me = NSFullUserName().split(separator: " ").first.map(String.init)  // for "For you"
        let terms = [me].compactMap { $0 } + Vocabulary.terms
        if !terms.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = Array(terms.prefix(100))
            try? await analyzer.setContext(context)
        }
        resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    onResult(String(result.text.characters), result.isFinal)
                }
            } catch {
                if !Task.isCancelled { onFailure(error.localizedDescription) }
            }
        }
        try await analyzer.start(inputSequence: stream)
        let converter = format == inputFormat ? nil : AVAudioConverter(from: inputFormat, to: format)
        lock.withLock {
            self.analyzerFormat = format
            self.converter = converter
            self.continuation = continuation
            self.analyzer = analyzer
        }
    }

    /// Called from the audio server's thread; dropped until the transcriber is ready.
    func feed(_ samples: [Float]) {
        lock.lock()
        let continuation = self.continuation
        let converter = self.converter
        let format = self.analyzerFormat
        lock.unlock()
        guard let continuation, let format,
              let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }

        guard let converter else {
            continuation.yield(AnalyzerInput(buffer: buffer))
            return
        }
        let capacity = AVAudioFrameCount(Double(samples.count) * format.sampleRate / inputFormat.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        if error == nil, out.frameLength > 0 {
            continuation.yield(AnalyzerInput(buffer: out))
        }
    }

    /// Stops listening and waits (up to *timeout*) for the last words to come back as results.
    func finish(timeout: Double = 2.5) async {
        let (continuation, analyzer) = lock.withLock {
            defer {
                self.continuation = nil
                self.analyzer = nil
            }
            return (self.continuation, self.analyzer)
        }
        continuation?.finish()
        let resultsTask = self.resultsTask
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                try? await analyzer?.finalizeAndFinishThroughEndOfInput()
                await resultsTask?.value
            }
            group.addTask { try? await Task.sleep(for: .seconds(timeout)) }
            await group.next()
            group.cancelAll()
        }
        resultsTask?.cancel()
    }

    func stop() {
        lock.lock()
        let continuation = self.continuation
        let analyzer = self.analyzer
        self.continuation = nil
        self.analyzer = nil
        lock.unlock()
        continuation?.finish()
        let resultsTask = self.resultsTask
        Task {
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
            // Results end once the analyzer finishes; don't wait forever if it doesn't.
            try? await Task.sleep(for: .seconds(5))
            resultsTask?.cancel()
        }
    }
}

// MARK: - Voices

/// Names their lines by voice while the call goes on, with `ownscribe voices live` (speakers/live.py):
/// from remembered voices, and from lines you named. Only a help during the call; it can fail quietly.
final class LiveVoices {
    /// A line's id and who's talking, on the main thread.
    var onName: ((UUID, String) -> Void)?

    private let queue = DispatchQueue(label: "TeamsWatcher live voices", qos: .utility)
    private let lock = NSLock()
    private var chunks: [(end: Date, samples: [Float])] = []
    private var process: Process?
    private var input: FileHandle?

    func start(_ path: String, invited: [String]) {
        queue.async { [self] in
            guard process == nil, FileManager.default.isExecutableFile(atPath: path) else { return }
            let process = Process(), into = Pipe(), out = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["voices", "live"]
            process.standardInput = into
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            _ = fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            var pending = Data()
            out.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else { handle.readabilityHandler = nil; return }
                pending.append(data)
                while let end = pending.firstIndex(of: 10) {
                    let row = pending[pending.startIndex..<end]
                    pending = Data(pending[(end + 1)...])
                    guard let answer = try? JSONSerialization.jsonObject(with: row) as? [String: String],
                          let id = answer["id"].flatMap(UUID.init(uuidString:)), let name = answer["name"] else { continue }
                    DispatchQueue.main.async { self?.onName?(id, name) }
                }
            }
            do { try process.run() } catch { return }
            self.process = process
            input = into.fileHandleForWriting
            send(["invited": invited])
        }
    }

    func stop() {
        lock.withLock { chunks = [] }
        queue.async { [self] in
            try? input?.close()  // it ends when there's nothing more to read
            input = nil
            process = nil
        }
    }

    /// Called from the audio server's thread. Keeps the last minute.
    func feed(_ samples: [Float]) {
        let now = Date()
        lock.withLock {
            chunks.append((now, samples))
            if let first = chunks.first, now.timeIntervalSince(first.end) > 75 {
                chunks.removeAll { now.timeIntervalSince($0.end) > 60 }
            }
        }
    }

    /// Asks whose voice a finished line is. Words show up a little after they're spoken.
    func ask(_ id: UUID, from: Date, to: Date) {
        let heard = lock.withLock {
            chunks.filter { $0.end >= from.addingTimeInterval(-1) && $0.end <= to }.flatMap(\.samples)
        }
        guard heard.count > 32000 else { return }
        let last = Array(heard.suffix(16000 * 20))
        queue.async { [self] in
            send(["id": id.uuidString, "samples": last.count], last.withUnsafeBytes { Data($0) })
        }
    }

    func named(_ id: UUID, _ name: String) {
        queue.async { [self] in send(["id": id.uuidString, "is": name]) }
    }

    private func send(_ request: [String: Any], _ audio: Data = Data()) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: request) else { return }
        data.append(10)
        data.append(audio)
        do { try input.write(contentsOf: data) } catch {
            log("Live voices stopped: \(error.localizedDescription)")
            self.input = nil
        }
    }
}

// MARK: - Questions for you

/// Whether a line someone else said asks something of you. In a group, "you" could be anyone: it takes
/// your name, in the line or just before it (*justNamed*). With one other person (*alone*), a question or
/// request is yours. Runs on every finished line, so it's plain text matching, no model.
func isAskedOfMe(_ text: String, names: [String], alone: Bool = true, justNamed: Bool = false) -> Bool {
    let lower = text.lowercased()
    let t = " " + lower.replacingOccurrences(of: #"[.,!;:¿?¡]"#, with: " $0 ", options: .regularExpression) + " "
    let words = lower.split { !$0.isLetter && $0 != "'" }.count
    func has(_ phrase: String) -> Bool { t.contains(" " + phrase + " ") || t.contains(" " + phrase + "'") }
    // Call housekeeping, not something to answer.
    let chatter = ["how are you", "can you hear me", "can you hear us", "can you see my screen", "can you see it",
                   "are you there", "you're on mute", "you are on mute", "you're muted", "can everyone hear"]
    if chatter.contains(where: { lower.contains($0) }) { return false }
    let named = names.contains { !$0.isEmpty && has($0.lowercased()) }
    let question = text.contains("?") || text.contains("¿")
    let mentionsYou = ["you", "your", "yourself", "you've", "you'll", "tú", "usted", "te"].contains { has($0) }
    let requests = ["can you", "could you", "would you", "will you", "are you able", "do you", "did you",
                    "have you", "when can you", "what do you think", "your thoughts", "please send", "send me",
                    "send us", "let me know", "let us know", "any update", "can we get", "puedes", "podrías",
                    "me mandas", "nos mandas"]
    let request = requests.contains { has($0) }
    if named && (question || request || mentionsYou) { return true }
    guard alone || justNamed else { return false }
    if request && (question || has("please") || has("send") || has("by")) { return words >= 4 }
    return question && mentionsYou && words >= 5
}

// MARK: - Model

@available(macOS 26.0, *)
final class LiveCaptionsModel: ObservableObject {
    /// Something you were asked during the call, pinned until you dismiss it.
    struct PinnedAsk: Identifiable, Equatable {
        let id: UUID  // the caption line's id
        let at: Date
        let text: String
    }

    struct Line: Identifiable {
        var id = UUID()
        var at = Date()
        let isMe: Bool
        let text: String
        var translation: String?
        /// When its first words were heard (`at` is when it was finished).
        var began = Date()
        /// Who it is, by their voice or because you said so.
        var name: String?
        var namedByYou = false
    }

    /// A line as shown: finished, or still being heard (live).
    struct Row: Identifiable, Equatable {
        let id: UUID
        let isMe: Bool
        let text: String
        let translation: String?
        let live: Bool
        var asked = false
        var name: String?
    }

    /// People to offer when naming who said a line: those invited, then names used in this call.
    var invited: () -> [String] = { [] }
    /// You said who was talking between two moments. Returns false when nothing is recording.
    var onName: ((Date, Date, String) -> Bool)?
    private var began: [UInt8: Date] = [:]

    var nameChoices: [String] {
        (invited() + lines.compactMap(\.name)).reduce(into: [String]()) { list, name in
            if !list.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { list.append(name) }
        }
    }

    /// Says who's talking in a line. The rest of what they said gets the name after the call, when
    /// voices are told apart.
    func name(_ id: UUID, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = lines.firstIndex(where: { $0.id == id }), !lines[index].isMe else { return }
        guard onName?(lines[index].began, lines[index].at, name) == true else { return NSSound.beep() }
        lines[index].name = name
        lines[index].namedByYou = true
        voices.named(id, name)
    }

    /// Recognizes their voices as they talk.
    let voices = LiveVoices()

    private func recognized(_ id: UUID, _ name: String) {
        guard let index = lines.firstIndex(where: { $0.id == id }), !lines[index].namedByYou else { return }
        lines[index].name = name
    }

    /// Asks for a name that isn't in the list.
    func askName(_ id: UUID) {
        let alert = NSAlert()
        alert.messageText = "Who's talking?"
        alert.informativeText = "After the call, everything this person said gets their name."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.window.sharingType = .none  // you may be sharing your screen
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { name(id, field.stringValue) }
    }

    @Published var lines: [Line] = []
    /// Questions and requests for you, newest last; dismissed ones are removed.
    @Published var asks: [PinnedAsk] = []
    private var askedIDs: Set<UUID> = []
    /// When someone last said your name, until you talk.
    private var lastNamedMe: Date?
    private func saysMyName(_ text: String) -> Bool {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        return MyName.spoken.contains { words.contains($0.lowercased()) }
    }
    /// A question for you was just heard.
    var onAsk: ((PinnedAsk) -> Void)?
    /// Words still being recognized, per side (0 you, 1 them).
    @Published var partial: [UInt8: String] = [:]
    /// Translations of the words still being recognized, refreshed a few times a second.
    @Published var partialTranslation: [UInt8: String] = [:]
    @Published var status = ""
    @Published var recording = false
    @Published var language: String {
        didSet { if language != oldValue { onLanguageChange?() } }
    }
    @Published var translateTo: String {
        didSet {
            if translateTo != oldValue {
                session = nil
                partialSession = nil
                partialTranslation = [:]
                needsDownload = false
                onTranslateChange?()
            }
        }
    }
    @Published var needsDownload = false
    @Published var downloadConfig: TranslationSession.Configuration?
    /// Bumped on every change, so the view can scroll to the newest line.
    @Published var revision = 0
    /// The meeting's name, when the app knows it.
    @Published var meetingTitle: String?

    var onLanguageChange: (() -> Void)?
    var onTranslateChange: (() -> Void)?
    var meLabel = "You"
    var themLabel = "Them"
    /// When the recording started, for the times in the live transcript.
    var recordingStart = Date()

    /// "[m:ss] Name: words (→ translation)" lines, oldest first, for asking about the call.
    func transcriptText() -> String {
        var out = lines.map { line -> String in
            let t = Int(max(0, line.at.timeIntervalSince(recordingStart)))
            var row = String(format: "[%d:%02d] ", t / 60, t % 60) + (line.isMe ? meLabel : line.name ?? themLabel) + ": " + line.text
            if let translation = line.translation, !translation.isEmpty { row += " (→ \(translation))" }
            return row
        }
        for source in partial.keys.sorted() {
            if let text = partial[source], !text.isEmpty {
                let t = Int(max(0, Date().timeIntervalSince(recordingStart)))
                out.append(String(format: "[%d:%02d] ", t / 60, t % 60) + (source == 0 ? meLabel : themLabel) + ": " + text)
            }
        }
        return out.joined(separator: "\n")
    }

    private var session: TranslationSession?
    private var sessionKey = ""
    /// A separate session for the in-progress words, so they never queue behind finished lines.
    private var partialSession: TranslationSession?
    /// The id the in-progress line of each side will keep when it's finished.
    private var partialIDs: [UInt8: UUID] = [:]
    private var partialKey = ""
    private var partialInFlight: Set<UInt8> = []
    private var partialDirty: Set<UInt8> = []
    private var lastPartialRequest: [UInt8: Date] = [:]
    /// How often the in-progress words are translated, per side.
    private let partialInterval: TimeInterval = 0.4

    init(language: String, translateTo: String) {
        self.language = language
        self.translateTo = translateTo
        voices.onName = { [weak self] id, name in self?.recognized(id, name) }
    }

    var sourceCode: String { liveLanguageCode(language) }
    var translating: Bool { !translateTo.isEmpty && translateTo != sourceCode }

    /// Finished lines, then what's being heard now, with ids that don't change when a line
    /// is finished (so it settles in place instead of being replaced).
    var rows: [Row] {
        var out = lines.map { Row(id: $0.id, isMe: $0.isMe, text: $0.text, translation: $0.translation, live: false,
                                  asked: askedIDs.contains($0.id), name: $0.name) }
        for source in partial.keys.sorted() {
            guard let text = partial[source], !text.isEmpty else { continue }
            out.append(Row(id: partialIDs[source] ?? UUID(), isMe: source == 0, text: text,
                           translation: partialTranslation[source], live: true))
        }
        return out
    }

    func update(source: UInt8, text: String, final: Bool) {
        // A cough or a click can come through as a lone "." or "-".
        let clean = text.contains { $0.isLetter || $0.isNumber } ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if final {
            partial[source] = nil
            let id = partialIDs.removeValue(forKey: source) ?? UUID()
            // Show the last in-progress translation until the finished one replaces it.
            let interim = partialTranslation.removeValue(forKey: source)
            defer { began[source] = nil }
            partialDirty.remove(source)
            if !clean.isEmpty {
                lines.append(Line(id: id, isMe: source == 0, text: clean, translation: interim,
                                  began: began[source] ?? Date()))
                if lines.count > 1000 { lines.removeFirst(lines.count - 1000) }
                translate(lines[lines.count - 1].id)
                if source != 0 { voices.ask(id, from: began[source] ?? Date(), to: Date()) }
                let justNamed = lastNamedMe.map { Date().timeIntervalSince($0) < 12 } ?? false
                if source == 0 {
                    lastNamedMe = nil  // you've answered
                } else if saysMyName(clean) {
                    lastNamedMe = Date()
                }
                if source != 0, isAskedOfMe(clean, names: MyName.spoken, alone: invited().count == 1, justNamed: justNamed) {
                    let ask = PinnedAsk(id: id, at: Date(), text: clean)
                    askedIDs.insert(id)
                    asks.append(ask)
                    if asks.count > 20 { asks.removeFirst(asks.count - 20) }
                    onAsk?(ask)
                }
            }
        } else {
            partial[source] = clean.isEmpty ? nil : clean
            began[source] = clean.isEmpty ? nil : began[source] ?? Date()
            if clean.isEmpty {
                partialIDs[source] = nil
            } else if partialIDs[source] == nil {
                partialIDs[source] = UUID()
            }
            if clean.isEmpty {
                partialTranslation[source] = nil
            } else {
                translatePartial(source)
            }
        }
        revision += 1
    }

    func dismissAsk(_ ask: PinnedAsk) {
        asks.removeAll { $0.id == ask.id }
    }

    /// "12:40" into the call.
    func clock(_ date: Date) -> String {
        let t = Int(max(0, date.timeIntervalSince(recordingStart)))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
            : String(format: "%d:%02d", t / 60, t % 60)
    }

    func clear() {
        asks = []
        askedIDs = []
        lines = []
        partial = [:]
        partialIDs = [:]
        partialTranslation = [:]
        revision += 1
    }

    private func makeSession() -> TranslationSession {
        TranslationSession(installedSource: Locale.Language(identifier: sourceCode),
                           target: Locale.Language(identifier: translateTo))
    }

    /// Translates the words still being recognized: at most one request per side at a
    /// time, at most every `partialInterval`, always for the newest words.
    private func translatePartial(_ source: UInt8) {
        guard translating, !needsDownload else { return }
        if partialInFlight.contains(source) {
            partialDirty.insert(source)
            return
        }
        let wait = partialInterval - Date().timeIntervalSince(lastPartialRequest[source] ?? .distantPast)
        if wait > 0 {
            partialInFlight.insert(source)  // reserve the slot while waiting
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                self?.partialInFlight.remove(source)
                self?.translatePartial(source)
            }
            return
        }
        guard let text = partial[source], !text.isEmpty else { return }
        let key = "\(sourceCode)>\(translateTo)"
        if partialSession == nil || partialKey != key {
            partialSession = makeSession()
            partialKey = key
        }
        guard let session = partialSession else { return }
        partialInFlight.insert(source)
        partialDirty.remove(source)
        lastPartialRequest[source] = Date()
        Task { @MainActor in
            let response = try? await session.translate(text)
            partialInFlight.remove(source)
            // Only while that side is still mid-sentence; a finished line has its own.
            if let response, partial[source] != nil {
                partialTranslation[source] = response.targetText
                revision += 1
            }
            if partialDirty.contains(source) { translatePartial(source) }
        }
    }

    private func translate(_ id: UUID) {
        guard translating, !needsDownload, let line = lines.first(where: { $0.id == id }) else { return }
        let source = Locale.Language(identifier: sourceCode)
        let target = Locale.Language(identifier: translateTo)
        let key = "\(sourceCode)>\(translateTo)"
        if session == nil || sessionKey != key {
            session = makeSession()
            partialSession = nil
            sessionKey = key
        }
        guard let session else { return }
        Task { @MainActor in
            do {
                let response = try await session.translate(line.text)
                if let index = lines.firstIndex(where: { $0.id == id }) {
                    lines[index].translation = response.targetText
                    revision += 1
                }
            } catch {
                let availability = await LanguageAvailability().status(from: source, to: target)
                switch availability {
                case .supported:
                    needsDownload = true
                case .unsupported:
                    status = "Translating \(liveLanguageName(sourceCode)) to \(liveLanguageName(translateTo)) isn't available."
                default:
                    status = "Couldn't translate: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Shows macOS's download prompt for the language pair.
    func downloadLanguages() {
        downloadConfig = TranslationSession.Configuration(source: Locale.Language(identifier: sourceCode),
                                                          target: Locale.Language(identifier: translateTo))
    }

    func downloadFinished() {
        downloadConfig = nil
        needsDownload = false
        session = nil
        partialSession = nil
        status = ""
        // Translate what's already on screen.
        for line in lines.suffix(30) where line.translation == nil { translate(line.id) }
    }
}

// MARK: - Window

@available(macOS 26.0, *)
final class LiveCaptionsController: NSObject, NSWindowDelegate {
    let model: LiveCaptionsModel
    let companion = CallCompanion()
    /// Saves the language choices to TeamsWatcher's config.
    var onSettingsChanged: ((_ language: String, _ translateTo: String) -> Void)?
    /// Opens the full live page in the TeamsWatcher window.
    var onOpenFull: (() -> Void)?
    /// Bookmarks this moment of the call.
    var onBookmark: (() -> Void)?
    /// Whether the live page in the TeamsWatcher window is on screen.
    private(set) var pageVisible = false

    private var panel: NSPanel?
    private let lock = NSLock()
    /// Keep the panel dark whatever the app's appearance (Settings › About).
    var keepDark = true { didSet { applyPanelAppearance() } }

    private func applyPanelAppearance() {
        guard let panel else { return }
        panel.appearance = keepDark ? NSAppearance(named: .darkAqua) : nil
        panel.backgroundColor = keepDark
            ? NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 0.96)
            : NSColor.windowBackgroundColor.withAlphaComponent(0.97)
    }
    private var transcribers: [UInt8: LiveTranscriber] = [:]

    init(language: String, translateTo: String) {
        model = LiveCaptionsModel(language: language, translateTo: translateTo)
        super.init()
        companion.transcript = { [weak self] in self?.model.transcriptText() ?? "" }
        model.onLanguageChange = { [weak self] in
            guard let self else { return }
            self.onSettingsChanged?(self.model.language, self.model.translateTo)
            self.stopTranscribers()
            self.startIfNeeded()
        }
        model.onTranslateChange = { [weak self] in
            guard let self else { return }
            self.onSettingsChanged?(self.model.language, self.model.translateTo)
        }
    }

    /// Whether the pop-out caption strip is on screen.
    var isOpen: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isOpen { panel?.close() } else { show() }
    }

    /// Shows the Live Captions panel: captions, notes and questions for the whole call,
    /// floating over the meeting app.
    func show() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 600),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView,
                                            .utilityWindow, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "Live Captions"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.minSize = NSSize(width: 360, height: 360)
            // Captions and notes are private: keep them out of screen sharing and recordings.
            panel.sharingType = Privacy.sharing
            panel.contentView = NSHostingView(rootView: LivePanelView(
                model: model,
                companion: companion,
                bookmark: { [weak self] in self?.onBookmark?() },
                openFull: { [weak self] in self?.onOpenFull?() }))
            panel.delegate = self
            panel.setFrameAutosaveName("LiveCaptionsPanel")
            if !panel.setFrameUsingName("LiveCaptionsPanel"), let screen = NSScreen.main {
                let area = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: area.maxX - 440 - 40, y: area.maxY - 600 - 40))
            }
            self.panel = panel
            applyPanelAppearance()
        }
        panel?.orderFrontRegardless()
        startIfNeeded()
    }

    /// Closes the pop-out strip (the live page keeps the captions going if it's open).
    func closeStrip() {
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if !pageVisible && !listeningAllCall { stopTranscribers() }
    }

    /// Keep captioning the whole call even when nothing shows it, so questions for you are
    /// caught, a catch-up covers the time you were away, and earlier meetings are recalled.
    var listenAllCall = true
    private var listeningAllCall: Bool { listenAllCall && model.recording }
    /// Look up earlier meetings about what's being discussed.
    var recallEnabled = true
    private var hiddenSince: Date?
    private var pageShownThisCall = false
    private var recallTimer: Timer?

    /// The live page in the TeamsWatcher window appeared or went away.
    func setPageVisible(_ visible: Bool) {
        pageVisible = visible
        if visible {
            startIfNeeded()
            offerCatchUp()
            pageShownThisCall = true
            hiddenSince = nil
        } else {
            if model.recording { hiddenSince = Date() }
            if !isOpen && !listeningAllCall { stopTranscribers() }
        }
    }

    /// Coming back to the page after a while (or opening it well into the call): offer to catch up.
    private func offerCatchUp() {
        guard model.recording, listenAllCall, companion.catchUp == nil else { return }
        let now = Date()
        if let since = hiddenSince, now.timeIntervalSince(since) >= 120 {
            companion.catchUp = CallCompanion.CatchUp(since: since, clock: model.clock(since),
                                                      minutes: Int(now.timeIntervalSince(since) / 60))
        } else if !pageShownThisCall, now.timeIntervalSince(model.recordingStart) >= 180 {
            companion.catchUp = CallCompanion.CatchUp(since: nil, clock: "0:00",
                                                      minutes: Int(now.timeIntervalSince(model.recordingStart) / 60))
        }
    }

    func recordingStarted(at start: Date = Date()) {
        model.recording = true
        model.recordingStart = start
        model.meetingTitle = nil
        model.clear()
        companion.notesSaved = []
        companion.newCall()
        hiddenSince = nil
        pageShownThisCall = pageVisible
        model.status = ""
        if isOpen || pageVisible || listenAllCall { startIfNeeded() }
        recallTimer?.invalidate()
        recallTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            guard let self, self.recallEnabled, self.model.recording else { return }
            self.companion.recallIfNeeded()
        }
    }

    func recordingEnded() {
        model.recording = false
        recallTimer?.invalidate()
        recallTimer = nil
        companion.catchUp = nil
        stopTranscribers()
        model.voices.stop()
    }

    /// Called from the audio server's thread.
    func feed(source: UInt8, samples: [Float]) {
        lock.lock()
        let transcriber = transcribers[source]
        lock.unlock()
        transcriber?.feed(samples)
        if source == 1, transcriber != nil { model.voices.feed(samples) }
    }

    private func startIfNeeded() {
        lock.lock()
        let alreadyRunning = !transcribers.isEmpty
        lock.unlock()
        guard model.recording, !alreadyRunning else { return }

        let me = LiveTranscriber()
        let them = LiveTranscriber()
        lock.lock()
        transcribers = [0: me, 1: them]
        lock.unlock()
        model.voices.start(companion.ownscribePath, invited: model.invited())

        let requested = Locale(identifier: model.language)
        let name = liveLanguageName(model.language)
        model.status = "Starting live captions…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
                self.model.status = "Live captions aren't available in \(name) on this Mac."
                self.stopTranscribers()
                return
            }
            do {
                for (source, transcriber) in [(UInt8(0), me), (UInt8(1), them)] {
                    try await transcriber.start(
                        locale: locale,
                        onDownload: { Task { @MainActor in self.model.status = "Downloading the \(name) speech model (once)…" } },
                        onResult: { text, final in
                            Task { @MainActor in self.model.update(source: source, text: text, final: final) }
                        },
                        onFailure: { problem in
                            Task { @MainActor in self.captionsFailed(transcriber, problem) }
                        })
                }
                self.model.status = ""
            } catch {
                self.model.status = "Live captions couldn't start: \(error.localizedDescription)"
                self.stopTranscribers()
            }
        }
    }

    /// The speech recognizer gave up during a call: start it again, instead of captions stopping without
    /// a word. The recording isn't affected.
    private func captionsFailed(_ transcriber: LiveTranscriber, _ problem: String) {
        lock.lock()
        let inUse = transcribers.values.contains { $0 === transcriber }
        lock.unlock()
        guard inUse else { return }  // already stopped, or replaced
        log("Live captions stopped: \(problem)")
        stopTranscribers()
        model.status = "Live captions stopped. Starting again…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.isOpen || self.pageVisible || self.listenAllCall else { return }
            self.startIfNeeded()
        }
    }

    private func stopTranscribers() {
        lock.lock()
        let running = transcribers.values
        transcribers = [:]
        lock.unlock()
        running.forEach { $0.stop() }
        model.partial = [:]
    }
}

/// The call companion under the captions: notes typed during the call (saved into the
/// transcript as bookmarks with text) and questions about the call so far, answered by
/// the local model from the live captions.
@available(macOS 26.0, *)
final class CallCompanion: ObservableObject {
    @Published var noteText = "" {
        didSet {
            if noteText.isEmpty { noteStarted = nil } else if noteStarted == nil { noteStarted = Date() }
        }
    }
    @Published var notesSaved: [String] = []
    @Published var askText = ""
    @Published var question = ""
    @Published var answer = ""
    @Published var askStatus = ""
    @Published var busy = false
    /// Offered when you come back to the page after a while, or open it well into the call.
    @Published var catchUp: CatchUp?
    /// Bits of earlier meetings about what's being discussed now.
    @Published var recalled: [Recalled] = []

    struct CatchUp: Equatable {
        /// nil: from the start of the call.
        let since: Date?
        let clock: String
        let minutes: Int
    }

    struct Recalled: Identifiable, Equatable {
        var id: String { folder + "|" + String(start ?? -1) }
        let folder: String
        let title: String
        let started: Date?
        let start: Double?
        let text: String
    }

    /// Opens an earlier meeting in the TeamsWatcher window, at a time (seconds) if given.
    var onOpenMeeting: ((String, Double?) -> Void)?
    private var recallRunning = false
    private var recalledAtLength = 0

    /// Saves a note at the moment typing started. Returns false when nothing is recording.
    var onNote: ((Date, String) -> Bool)?
    var ownscribePath = ""
    var transcript: (() -> String)?
    private var noteStarted: Date?
    private var process: Process?

    func saveNote() {
        let text = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let at = noteStarted ?? Date()
        if onNote?(at, text) == true {
            notesSaved.append(text)
            noteText = ""
        } else {
            NSSound.beep()
        }
    }

    /// A fresh call: forget the last call's answer, catch-up and recalled meetings.
    func newCall() {
        stop()
        question = ""
        answer = ""
        catchUp = nil
        recalled = []
        recalledAtLength = 0
    }

    /// Catch up on the last few minutes, the whole call, or since a time ("12:30").
    func catchMeUp(_ kind: String, since clock: String = "") {
        catchUp = nil
        switch kind {
        case "whole": ask(nil, task: "whole", title: "The call so far")
        case "since": ask(clock, task: "since", title: "Since \(clock)")
        default: ask(nil, task: "catchup", title: "What did I miss?")
        }
    }

    func suggestQuestions() {
        ask(nil, task: "suggest", title: "Questions you could ask")
    }

    func helpAnswer(_ asked: String) {
        ask(asked, task: "reply", title: "Help me answer: “\(asked)”")
    }

    /// Asks the local model about the call so far. With a *task* (see `ownscribe ask --task`),
    /// *text* is the task's value and *title* heads the answer.
    func ask(_ text: String?, task: String = "", title: String? = nil) {
        guard !busy else { return }
        let q = task.isEmpty ? (text ?? askText).trimmingCharacters(in: .whitespacesAndNewlines) : (text ?? "")
        let heading = title ?? (q.isEmpty ? "What did I miss?" : q)
        let live = transcript?() ?? ""
        guard !live.isEmpty else {
            question = heading
            answer = "Nothing has been captioned yet."
            return
        }
        guard FileManager.default.isExecutableFile(atPath: ownscribePath) else {
            answer = "ownscribe wasn't found at \(ownscribePath)."
            return
        }
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tw-live-\(UUID().uuidString).txt")
        guard (try? live.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
        question = heading
        if task.isEmpty { askText = "" }
        answer = ""
        askStatus = "Starting the local model…"
        busy = true

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ownscribePath)
        process.arguments = ["ask", "--json", "--transcript-file", file.path] + (task.isEmpty ? [] : ["--task", task]) + [q]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = shellPath
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: file)
            busy = false
            askStatus = ""
            answer = "Couldn't start ownscribe: \(error.localizedDescription)"
            return
        }
        self.process = process
        // Read to the end before finishing, so the last lines (the whole answer) are never missed.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let handle = out.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }  // end of output
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer.subdata(in: buffer.startIndex..<newline)
                    buffer.removeSubrange(buffer.startIndex...newline)
                    guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                    DispatchQueue.main.async { self?.handle(event) }
                }
            }
            process.waitUntilExit()
            try? FileManager.default.removeItem(at: file)
            let status = process.terminationStatus
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.askStatus = ""
                self.process = nil
                if self.answer.isEmpty && status != 0 {
                    self.answer = "The local model couldn't answer (status \(status))."
                }
            }
        }
    }

    private func handle(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "status": askStatus = event["message"] as? String ?? ""
        case "token": answer += event["text"] as? String ?? ""
        case "answer": answer = event["text"] as? String ?? answer
        case "error": answer = event["message"] as? String ?? "Something went wrong."
        default: break
        }
    }

    func stop() {
        process?.terminate()
    }

    /// Looks up earlier meetings about the last few minutes, when enough new has been said
    /// since last time. No model: `ownscribe recall` is a quick keyword search.
    func recallIfNeeded() {
        let live = transcript?() ?? ""
        guard !recallRunning, live.count - recalledAtLength >= 250,
              FileManager.default.isExecutableFile(atPath: ownscribePath) else { return }
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tw-recall-\(UUID().uuidString).txt")
        guard (try? String(live.suffix(4000)).write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
        recallRunning = true
        recalledAtLength = live.count
        let path = ownscribePath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["recall", "--json", "--limit", "3", "--text-file", file.path]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = shellPath
            process.environment = env
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            var found: [Recalled] = []
            if (try? process.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let rows = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
                let iso = DateFormatter()
                iso.locale = Locale(identifier: "en_US_POSIX")
                iso.dateFormat = "yyyy-MM-dd'T'HH:mm"
                found = rows.compactMap { row in
                    guard let folder = row["folder"] as? String, let title = row["title"] as? String else { return nil }
                    let started = (row["started"] as? String).flatMap { iso.date(from: String($0.prefix(16))) }
                    return Recalled(folder: folder, title: title, started: started,
                                    start: (row["start"] as? NSNumber)?.doubleValue, text: row["text"] as? String ?? "")
                }
            }
            try? FileManager.default.removeItem(at: file)
            DispatchQueue.main.async {
                guard let self else { return }
                self.recallRunning = false
                // Keep showing the last matches until something new matches.
                if !found.isEmpty { self.recalled = found }
            }
        }
    }

    func dismissAnswer() {
        stop()
        question = ""
        answer = ""
    }
}

@available(macOS 26.0, *)
struct CompanionBar: View {
    @ObservedObject var companion: CallCompanion
    let recording: Bool
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !companion.question.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(companion.question).font(.ui(.callout).bold())
                        Spacer()
                        if companion.busy {
                            ProgressView().controlSize(.small)
                        }
                        Button { companion.dismissAnswer() } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Dismiss") }
                            .buttonStyle(.borderless)
                            .foregroundColor(.secondary)
                            .help(companion.busy ? "Stop" : "Close")
                    }
                    if companion.answer.isEmpty {
                        Text(companion.askStatus).font(.ui(.callout)).foregroundColor(.secondary)
                    } else {
                        ScrollView {
                            Text(markdown(companion.answer))
                                .font(.ui(.callout))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 160)
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))
            }
            HStack(spacing: 8) {
                Image(systemName: "square.and.pencil").foregroundColor(.secondary)
                TextField(recording ? "Note for this moment (Return saves it to the transcript)"
                                    : "Notes can be taken while a call is recorded",
                          text: $companion.noteText)
                    .textFieldStyle(.roundedBorder)
                    .focused($noteFocused)
                    .onSubmit { companion.saveNote() }
                    .disabled(!recording)
                if !companion.notesSaved.isEmpty {
                    Text("\(companion.notesSaved.count) saved")
                        .font(.ui(.caption))
                        .foregroundColor(.secondary)
                        .help(companion.notesSaved.joined(separator: "\n"))
                }
            }
            if !companion.recalled.isEmpty {
                RecallList(companion: companion)
            }
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble").foregroundColor(.secondary)
                TextField("Ask about this call, e.g. \"what did they just ask me?\"", text: $companion.askText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { companion.ask(nil) }
                    .disabled(companion.busy)
                Menu {
                    Button("The Last Few Minutes") { companion.catchMeUp("catchup") }
                    Button("The Whole Call So Far") { companion.catchMeUp("whole") }
                } label: {
                    Text("What did I miss?")
                } primaryAction: {
                    companion.catchMeUp("catchup")
                }
                .fixedSize()
                .disabled(companion.busy)
                .help("A catch-up from the local model: click for the last few minutes, or pick the whole call")
                Button { companion.suggestQuestions() } label: { Image(systemName: "lightbulb").accessibilityLabel("Suggest questions") }
                    .disabled(companion.busy || !recording)
                    .help("Suggest questions you could ask now")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// Under the call's header: what you were asked (pinned until dismissed) and, after time
/// away from the page, an offer to catch up.
@available(macOS 26.0, *)
struct CallHelpBar: View {
    @ObservedObject var model: LiveCaptionsModel
    @ObservedObject var companion: CallCompanion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let asks = Array(model.asks.suffix(3))
        VStack(spacing: 0) {
            if let offer = companion.catchUp {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").foregroundColor(Theme.accentText)
                    Text(offer.since == nil ? "This call started \(offer.minutes) minutes ago."
                                            : "You were away for \(offer.minutes) minutes.")
                        .font(.ui(.callout))
                    Spacer()
                    Button("Catch Me Up") {
                        if offer.since == nil { companion.catchMeUp("whole") } else { companion.catchMeUp("since", since: offer.clock) }
                    }
                    .controlSize(.small)
                    .disabled(companion.busy)
                    Button { companion.catchUp = nil } label: { Image(systemName: "xmark").accessibilityLabel("Dismiss") }
                        .buttonStyle(.borderless)
                        .help("Dismiss")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(Theme.accent.opacity(0.08))
                .transition(.opacity.combined(with: .move(edge: .top)))
                Divider()
            }
            if !asks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("For you", systemImage: "person.wave.2").font(.ui(.caption).bold()).foregroundColor(.orange)
                        Spacer()
                        if model.asks.count > asks.count {
                            Text("\(model.asks.count - asks.count) earlier").font(.ui(.caption)).foregroundColor(.secondary)
                        }
                    }
                    ForEach(asks) { ask in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(model.clock(ask.at)).font(.ui(.caption).monospacedDigit()).foregroundColor(.secondary)
                            Text("“\(ask.text)”").font(.ui(.callout)).lineLimit(2).textSelection(.enabled)
                            Spacer(minLength: 8)
                            Button("Help Me Answer") { companion.helpAnswer(ask.text) }
                                .controlSize(.small)
                                .disabled(companion.busy)
                            Button { withAnimation { model.dismissAsk(ask) } } label: { Image(systemName: "checkmark").accessibilityLabel("Mark as handled") }
                                .buttonStyle(.borderless)
                                .help("Done: unpin it")
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.07))
                Divider()
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: model.asks)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: companion.catchUp)
    }
}

/// Earlier meetings about what's being discussed now. Click one to open it at that point.
@available(macOS 26.0, *)
struct RecallList: View {
    @ObservedObject var companion: CallCompanion
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(companion.recalled) { item in
                    Button { companion.onOpenMeeting?(item.folder, item.start) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(item.title).font(.ui(.callout).bold()).lineLimit(1)
                                if let started = item.started {
                                    Text("· " + started.formatted(date: .abbreviated, time: .omitted))
                                        .font(.ui(.caption)).foregroundColor(.secondary)
                                }
                                if let start = item.start {
                                    Text("· " + clockString(start)).font(.ui(.caption).monospacedDigit()).foregroundColor(.secondary)
                                }
                            }
                            Text(item.text).font(.ui(.caption)).foregroundColor(.secondary).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open this meeting in TeamsWatcher")
                    .transition(.opacity)
                }
            }
            .padding(.top, 4)
            .animation(.easeOut(duration: 0.25), value: companion.recalled)
        } label: {
            Label("From earlier meetings", systemImage: "clock.arrow.2.circlepath")
                .font(.ui(.caption).bold())
                .foregroundColor(.secondary)
        }
    }
}

// MARK: - Live views

/// Lays words out left to right, wrapping like text, so each word can animate in on its own.
struct WordFlow: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// The captions: finished lines and what's being heard now. New words fade up as they're
/// heard and stay grey until they're final; a finished line settles in place; translations
/// fade in under the line. Scrolls smoothly with the call, and stops following while you
/// read back (Jump to Live returns).
@available(macOS 26.0, *)
struct CaptionStream: View {
    @ObservedObject var model: LiveCaptionsModel
    var compact = false
    @AppStorage("liveCaptionsTextSize") private var textSize = 15.0
    @AppStorage("liveCaptionsTranslationFirst") private var translationFirst = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var following = true
    @State private var userScrolling = false

    var body: some View {
        let rows = compact ? Array(model.rows.suffix(4)) : model.rows
        let size = compact ? min(textSize, 14) : textSize
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? 6 : 12) {
                    if rows.isEmpty {
                        Text(model.recording ? "Listening…" : "Live captions appear here while a call is being recorded.")
                            .foregroundColor(.secondary)
                            .font(.system(size: size))
                    }
                    ForEach(rows) { row in
                        CaptionRowView(model: model, row: row, meLabel: model.meLabel, themLabel: model.themLabel,
                                       textSize: size, translationFirst: translationFirst,
                                       reduceMotion: reduceMotion, compact: compact)
                            .transition(reduceMotion ? .opacity
                                        : .opacity.combined(with: .offset(y: 8)))
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(compact ? 10 : 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: rows.last?.id)
            }
            .onScrollPhaseChange { _, phase in
                userScrolling = phase == .interacting || phase == .tracking || phase == .decelerating
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 60
            } action: { _, atBottom in
                if atBottom { following = true } else if userScrolling { following = false }
            }
            .onChange(of: model.revision) { _, _ in
                guard following || compact else { return }
                if reduceMotion {
                    proxy.scrollTo("bottom", anchor: .bottom)
                } else {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .overlay(alignment: .bottom) {
                if !following && !compact {
                    Button {
                        following = true
                        withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    } label: {
                        Label("Jump to Live", systemImage: "arrow.down")
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderless)
                    .background(Capsule().fill(.regularMaterial))
                    .overlay(Capsule().stroke(Color.secondary.opacity(0.25)))
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: following)
        }
    }
}

/// Right-click a line to say who's talking.
@available(macOS 26.0, *)
struct NameLineMenu: View {
    let model: LiveCaptionsModel
    let row: LiveCaptionsModel.Row

    var body: some View {
        if !row.isMe, !row.live {
            Section("Who's Talking?") {
                ForEach(model.nameChoices.prefix(20), id: \.self) { name in
                    Button(name) { model.name(row.id, name) }
                }
                Button("Someone Else…") { model.askName(row.id) }
            }
        }
        Button("Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.text + (row.translation.map { "\n" + $0 } ?? ""), forType: .string)
        }
    }
}

@available(macOS 26.0, *)
struct CaptionRowView: View {
    let model: LiveCaptionsModel
    let row: LiveCaptionsModel.Row
    let meLabel: String
    let themLabel: String
    let textSize: Double
    let translationFirst: Bool
    let reduceMotion: Bool
    let compact: Bool

    /// Their first name: the whole one is in the tooltip.
    private var who: some View {
        Text(row.isMe ? meLabel : row.name?.split(separator: " ").first.map(String.init) ?? themLabel)
            .font(.system(size: textSize * 0.8, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.7)
            .foregroundColor(row.isMe ? Theme.accent : .orange)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            HStack(spacing: 4) {
                if row.live && !reduceMotion {
                    Image(systemName: "waveform")
                        .font(.system(size: textSize * 0.6))
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                }
                if row.isMe || row.live {
                    who
                } else {
                    Menu { NameLineMenu(model: model, row: row) } label: { who }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                        .help(row.name.map { "\($0). Click to change." } ?? "Say who's talking")
                }
            }
            .foregroundColor(row.isMe ? Theme.accent : .orange)
            .frame(width: textSize * (compact ? 4 : 4.6), alignment: .trailing)
            .overlay(alignment: .leading) {
                if row.asked {
                    Image(systemName: "person.wave.2.fill")
                        .font(.system(size: textSize * 0.6))
                        .foregroundColor(.orange)
                        .help("Asked of you")
                        .offset(x: -textSize * 0.4)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                if translationFirst, let translation = row.translation {
                    Text(translation)
                        .font(.system(size: textSize))
                        .foregroundColor(row.live ? .secondary : .primary)
                        .contentTransition(.opacity)
                    spoken(size: textSize * 0.8, color: .secondary)
                } else {
                    spoken(size: textSize, color: row.live ? .secondary : .primary)
                    if let translation = row.translation {
                        Text(translation)
                            .font(.system(size: textSize * 0.9))
                            .italic()
                            .foregroundColor(.secondary)
                            .contentTransition(.opacity)
                            .transition(.opacity)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeIn(duration: 0.35), value: row.translation)
            .animation(.easeOut(duration: 0.3), value: row.live)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .contextMenu { NameLineMenu(model: model, row: row) }
    }

    /// While a line is still being heard, its words appear one by one; once it's final it's
    /// ordinary text, copied from its menu.
    @ViewBuilder
    private func spoken(size: Double, color: Color) -> some View {
        if row.live {
            let words = row.text.split(separator: " ").map(String.init)
            WordFlow(spacing: size * 0.28) {
                ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                    Text(word)
                        .font(.system(size: size))
                        .foregroundColor(color)
                        .contentTransition(.opacity)
                        .transition(reduceMotion ? .opacity
                                    : .opacity.combined(with: .offset(y: 5)))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: words.count)
        } else {
            Text(row.text)
                .font(.system(size: size))
                .foregroundColor(color)
        }
    }
}

// MARK: - Language controls that stay open
//
// The caption views redraw several times a second as words arrive. A menu inside them is rebuilt
// each time, which closes it while you're choosing. These views only look at the model when
// they're made, so new captions don't touch them.

/// The ⚙︎ menu on the Live now page: languages, translation, text size, clear.
@available(macOS 26.0, *)
struct LiveOptionsMenu: View, Equatable {
    let model: LiveCaptionsModel
    @State private var language: String
    @State private var translateTo: String
    @AppStorage("liveCaptionsTextSize") private var textSize = 15.0
    @AppStorage("liveCaptionsTranslationFirst") private var translationFirst = false

    init(model: LiveCaptionsModel) {
        self.model = model
        _language = State(initialValue: model.language)
        _translateTo = State(initialValue: model.translateTo)
    }

    static func == (a: Self, b: Self) -> Bool { a.model === b.model }

    var body: some View {
        Menu {
            Picker("Spoken", selection: $language) {
                ForEach(liveLanguages, id: \.id) { Text($0.name).tag($0.id) }
            }
            Picker("Translate to", selection: $translateTo) {
                Text("Off").tag("")
                ForEach(liveLanguages, id: \.id) { Text($0.name).tag(liveLanguageCode($0.id)) }
            }
            if !translateTo.isEmpty && translateTo != liveLanguageCode(language) {
                Toggle("Show the Translation First", isOn: $translationFirst)
            }
            Divider()
            Button("Larger Text") { textSize = min(32, textSize + 2) }
            Button("Smaller Text") { textSize = max(11, textSize - 2) }
            Divider()
            Button("Clear Captions") { model.clear() }
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Language, translation and text size")
        .onChange(of: language) { _, value in if model.language != value { model.language = value } }
        .onChange(of: translateTo) { _, value in if model.translateTo != value { model.translateTo = value } }
        .onAppear {
            language = model.language
            translateTo = model.translateTo
        }
    }
}

/// "Spoken" and "Translate to" in the floating strip's options.
@available(macOS 26.0, *)
struct LiveLanguagePickers: View, Equatable {
    let model: LiveCaptionsModel
    let labelColor: Color
    @State private var language: String
    @State private var translateTo: String

    init(model: LiveCaptionsModel, labelColor: Color) {
        self.model = model
        self.labelColor = labelColor
        _language = State(initialValue: model.language)
        _translateTo = State(initialValue: model.translateTo)
    }

    static func == (a: Self, b: Self) -> Bool { a.model === b.model && a.labelColor == b.labelColor }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            labeled("Spoken") {
                Picker("Spoken", selection: $language) {
                    ForEach(liveLanguages, id: \.id) { Text($0.name).tag($0.id) }
                }
            }
            labeled("Translate to") {
                Picker("Translate to", selection: $translateTo) {
                    Text("Off").tag("")
                    ForEach(liveLanguages, id: \.id) { Text($0.name).tag(liveLanguageCode($0.id)) }
                }
            }
        }
        .gridCellColumns(2)
        .onChange(of: language) { _, value in if model.language != value { model.language = value } }
        .onChange(of: translateTo) { _, value in if model.translateTo != value { model.translateTo = value } }
        .onAppear {
            language = model.language
            translateTo = model.translateTo
        }
    }

    private func labeled(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.ui(.caption)).foregroundColor(labelColor)
            content().labelsHidden().pickerStyle(.menu).fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Language choices, download prompt and status under the captions.
@available(macOS 26.0, *)
struct LiveStatusBar: View {
    @ObservedObject var model: LiveCaptionsModel

    var body: some View {
        if !model.status.isEmpty || model.needsDownload {
            HStack {
                if model.needsDownload {
                    Text("Translating \(liveLanguageName(model.sourceCode)) to \(liveLanguageName(model.translateTo)) "
                         + "needs a one-time download.")
                    Spacer()
                    Button("Download") { model.downloadLanguages() }
                } else {
                    Text(model.status)
                    Spacer()
                }
            }
            .font(.ui(.callout))
            .foregroundColor(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}

/// The whole call on one page in the TeamsWatcher window: captions, notes and questions.
@available(macOS 26.0, *)
struct LiveCallPage: View {
    @ObservedObject var model: LiveCaptionsModel
    let companion: CallCompanion
    var popOut: () -> Void
    var bookmark: () -> Void
    var onVisible: (Bool) -> Void
    @AppStorage("liveCaptionsTextSize") private var textSize = 15.0
    @AppStorage("liveCaptionsTranslationFirst") private var translationFirst = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if model.recording {
                    Circle().fill(Color.red).frame(width: 9, height: 9)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(elapsed(at: context.date)).monospacedDigit().foregroundColor(.secondary)
                    }
                } else {
                    Circle().fill(Color.secondary).frame(width: 9, height: 9)
                    Text("Not recording").foregroundColor(.secondary)
                }
                Text(model.meetingTitle ?? "Live call").font(.ui(.title3).bold()).lineLimit(1)
                Spacer()
                Button(action: bookmark) { Image(systemName: "bookmark") }
                    .help("Bookmark this moment (\(bookmarkShortcutLabel))")
                    .disabled(!model.recording)
                LiveOptionsMenu(model: model).equatable()
                Button(action: popOut) { Image(systemName: "pip.exit") }
                    .help("Pop out a small caption strip that floats over the meeting")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            CallHelpBar(model: model, companion: companion)
            CaptionStream(model: model)
            Divider()
            CompanionBar(companion: companion, recording: model.recording)
            LiveStatusBar(model: model)
        }
        .onAppear { onVisible(true) }
        .onDisappear { onVisible(false) }
        .translationTask(model.downloadConfig) { session in
            do {
                try await session.prepareTranslation()
                await MainActor.run { model.downloadFinished() }
            } catch {
                await MainActor.run {
                    model.downloadConfig = nil
                    model.status = "The translation languages weren't downloaded."
                }
            }
        }
    }

    private func elapsed(at now: Date) -> String {
        let total = Int(max(0, now.timeIntervalSince(model.recordingStart)))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// The Live Captions panel, as in the redesign: a header with the timer, meeting name,
/// Bookmark and one options button; the captions; then one box for notes and questions.
@available(macOS 26.0, *)
struct LivePanelView: View {
    @ObservedObject var model: LiveCaptionsModel
    @ObservedObject var companion: CallCompanion
    var bookmark: () -> Void
    var openFull: () -> Void
    @AppStorage("liveCaptionsTextSize") private var textSize = 16.0
    @AppStorage("liveCaptionsTranslationFirst") private var translationFirst = false
    @State private var showOptions = false
    @State private var asking = false
    @FocusState private var boxFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var dark: Bool { scheme == .dark }
    private var meColor: Color { dark ? Color(red: 0.5, green: 0.7, blue: 1) : Color(red: 0.04, green: 0.39, blue: 0.84) }
    private var themColor: Color { dark ? Color(red: 1, green: 0.72, blue: 0.42) : Color(red: 0.71, green: 0.31, blue: 0.04) }
    /// The panel's text: final lines, lines still being heard, translations, small print.
    private var textColor: Color { dark ? Color(white: 0.96) : Color(white: 0.11) }
    private var liveColor: Color { dark ? Color(white: 0.78) : Color(white: 0.4) }
    private var subtleColor: Color { dark ? Color(white: 0.72) : Color(white: 0.36) }
    /// A light wash over the panel: white on dark, black on light.
    private func wash(_ amount: Double) -> Color { (dark ? Color.white : Color.black).opacity(amount * (dark ? 1 : 0.6)) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showOptions { options }
            CallHelpBar(model: model, companion: companion)
            captions
            if !companion.question.isEmpty { answerCard }
            Divider().opacity(0.5)
            box
            LiveStatusBar(model: model)
        }
        .foregroundColor(textColor)
        .frame(minWidth: 360, minHeight: 360)
        .translationTask(model.downloadConfig) { session in
            do {
                try await session.prepareTranslation()
                await MainActor.run { model.downloadFinished() }
            } catch {
                await MainActor.run {
                    model.downloadConfig = nil
                    model.status = "The translation languages weren't downloaded."
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(model.recording ? Color(red: 1, green: 0.35, blue: 0.31) : Color.secondary)
                .frame(width: 8, height: 8)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(headerTitle(at: context.date))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Button(action: bookmark) { Image(systemName: "bookmark") }
                .help("Bookmark this moment (\(bookmarkShortcutLabel))")
                .disabled(!model.recording)
                .accessibilityLabel("Bookmark this moment")
            Button { withAnimation(.easeOut(duration: 0.15)) { showOptions.toggle() } } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .help("Caption options: language, translation, text size")
            .accessibilityLabel("Caption options")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 15))
        .padding(.leading, 76)  // clear of the window buttons
        .padding(.trailing, 10)
        .frame(height: 40)
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }

    private func headerTitle(at now: Date) -> String {
        let name = model.meetingTitle ?? (model.recording ? "Live call" : "Not recording")
        guard model.recording else { return name }
        let total = Int(max(0, now.timeIntervalSince(model.recordingStart)))
        let (h, m, sec) = (total / 3600, (total % 3600) / 60, total % 60)
        let time = h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
        return "\(time) · \(name)"
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                LiveLanguagePickers(model: model, labelColor: subtleColor).equatable()
                GridRow {
                    option("Text size") {
                        HStack(spacing: 10) {
                            Button("A−") { textSize = max(11, textSize - 2) }.accessibilityLabel("Smaller text")
                            Text("·").foregroundColor(.secondary)
                            Button("A+") { textSize = min(32, textSize + 2) }.accessibilityLabel("Larger text")
                        }
                        .buttonStyle(.borderless)
                    }
                    option("Show first") {
                        Picker("Show first", selection: $translationFirst) {
                            Text("Original").tag(false)
                            Text("Translation").tag(true)
                        }
                        .pickerStyle(.segmented)  // not a pop-up menu, so new captions can't close it
                        .disabled(!model.translating)
                    }
                }
            }
            HStack {
                Button("Clear Captions", action: model.clear)
                Spacer()
                Button("Open in TeamsWatcher Window", action: openFull)
            }
            .buttonStyle(.link)
            .font(.ui(.caption))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(wash(0.05))
    }

    private func option(_ label: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.ui(.caption)).foregroundColor(subtleColor)
            content().labelsHidden().pickerStyle(.menu).fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var captions: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.rows.isEmpty {
                        Text(model.recording ? "Listening…" : "Captions appear here while a call is being recorded.")
                            .font(.system(size: textSize))
                            .foregroundColor(.secondary)
                    }
                    ForEach(model.rows) { row in
                        captionRow(row).id(row.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.revision) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    private func captionRow(_ row: LiveCaptionsModel.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if row.isMe || row.live {
                    Text(row.isMe ? model.meLabel : model.themLabel)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(row.isMe ? meColor : themColor)
                } else {
                    Menu {
                        NameLineMenu(model: model, row: row)
                    } label: {
                        Text(row.name ?? model.themLabel).font(.system(size: 12, weight: .bold)).foregroundColor(themColor)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help("Say who's talking")
                }
                if row.asked {
                    Image(systemName: "person.wave.2.fill").font(.system(size: 10)).foregroundColor(themColor)
                        .help("Asked of you")
                }
            }
            let first = translationFirst ? (row.translation ?? row.text) : row.text
            let second = translationFirst ? (row.translation == nil ? nil : row.text) : row.translation
            Text(first)
                .font(.system(size: textSize))
                .lineSpacing(2)
                .foregroundColor(row.live ? liveColor : textColor)
            if let second {
                Text(second)
                    .font(.system(size: textSize * 0.875))
                    .italic()
                    .foregroundColor(subtleColor)
                }
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .contextMenu { NameLineMenu(model: model, row: row) }
    }

    private var answerCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(companion.question).font(.system(size: 13, weight: .semibold))
                Spacer()
                if companion.busy { ProgressView().controlSize(.small) }
                Button { companion.dismissAnswer() } label: { Image(systemName: "xmark.circle.fill").accessibilityLabel("Dismiss") }
                    .buttonStyle(.borderless)
                    .foregroundColor(.secondary)
                    .help(companion.busy ? "Stop" : "Close")
            }
            if companion.answer.isEmpty {
                Text(companion.askStatus).font(.system(size: 13)).foregroundColor(.secondary)
            } else {
                ScrollView {
                    Text(answerText)
                        .font(.system(size: 13))
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(wash(0.07)))
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private var answerText: AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: companion.answer, options: options)) ?? AttributedString(companion.answer)
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("", selection: $asking) {
                    Text("Note").tag(false)
                    Text("Ask").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Menu {
                    Button("The Last Few Minutes") { companion.catchMeUp("catchup") }
                    Button("The Whole Call So Far") { companion.catchMeUp("whole") }
                    Divider()
                    Button("Suggest Questions I Could Ask") { companion.suggestQuestions() }
                } label: {
                    Text("What did I miss?")
                } primaryAction: {
                    companion.catchMeUp("catchup")
                }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .fixedSize()
                .disabled(companion.busy)
            }
            Group {
                if asking {
                    TextField("Ask about this call, e.g. what did they just ask me?", text: $companion.askText)
                        .onSubmit { companion.ask(nil) }
                        .disabled(companion.busy)
                } else {
                    TextField("A note for this moment", text: $companion.noteText)
                        .onSubmit { companion.saveNote() }
                        .disabled(!model.recording)
                }
            }
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(wash(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(wash(0.16)))
            .focused($boxFocused)
            Text(footnote).font(.system(size: 11)).foregroundColor(subtleColor)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private var footnote: String {
        if asking { return "Answered by the local model from the call so far." }
        let count = companion.notesSaved.count
        let sofar = count == 0 ? "" : count == 1 ? " 1 note so far." : " \(count) notes so far."
        return "Return saves it to the transcript at this time.\(sofar)"
    }
}
