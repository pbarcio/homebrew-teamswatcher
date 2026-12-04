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
               onResult: @escaping @Sendable (String, Bool) -> Void) async throws {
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
        resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    onResult(String(result.text.characters), result.isFinal)
                }
            } catch {}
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

// MARK: - Model

@available(macOS 26.0, *)
final class LiveCaptionsModel: ObservableObject {
    struct Line: Identifiable {
        let id = UUID()
        let at = Date()
        let isMe: Bool
        let text: String
        var translation: String?
    }

    @Published var lines: [Line] = []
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
            var row = String(format: "[%d:%02d] ", t / 60, t % 60) + (line.isMe ? meLabel : themLabel) + ": " + line.text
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
    private var partialKey = ""
    private var partialInFlight: Set<UInt8> = []
    private var partialDirty: Set<UInt8> = []
    private var lastPartialRequest: [UInt8: Date] = [:]
    /// How often the in-progress words are translated, per side.
    private let partialInterval: TimeInterval = 0.4

    init(language: String, translateTo: String) {
        self.language = language
        self.translateTo = translateTo
    }

    var sourceCode: String { liveLanguageCode(language) }
    var translating: Bool { !translateTo.isEmpty && translateTo != sourceCode }

    func update(source: UInt8, text: String, final: Bool) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if final {
            partial[source] = nil
            // Show the last in-progress translation until the finished one replaces it.
            let interim = partialTranslation.removeValue(forKey: source)
            partialDirty.remove(source)
            if !clean.isEmpty {
                lines.append(Line(isMe: source == 0, text: clean, translation: interim))
                if lines.count > 1000 { lines.removeFirst(lines.count - 1000) }
                translate(lines[lines.count - 1].id)
            }
        } else {
            partial[source] = clean.isEmpty ? nil : clean
            if clean.isEmpty {
                partialTranslation[source] = nil
            } else {
                translatePartial(source)
            }
        }
        revision += 1
    }

    func clear() {
        lines = []
        partial = [:]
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

    private var panel: NSPanel?
    private let lock = NSLock()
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

    var isOpen: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isOpen { panel?.close() } else { show() }
    }

    func show() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 580, height: 460),
                                styleMask: [.titled, .closable, .resizable, .utilityWindow],
                                backing: .buffered, defer: false)
            panel.title = "Live Captions"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: LiveCaptionsView(model: model, companion: companion))
            panel.delegate = self
            panel.center()
            panel.setFrameAutosaveName("LiveCaptions")
            self.panel = panel
        }
        panel?.orderFrontRegardless()
        startIfNeeded()
    }

    func windowWillClose(_ notification: Notification) {
        stopTranscribers()
    }

    func recordingStarted(at start: Date = Date()) {
        model.recording = true
        model.recordingStart = start
        companion.notesSaved = []
        model.status = ""
        if isOpen { startIfNeeded() }
    }

    func recordingEnded() {
        model.recording = false
        stopTranscribers()
    }

    /// Called from the audio server's thread.
    func feed(source: UInt8, samples: [Float]) {
        lock.lock()
        let transcriber = transcribers[source]
        lock.unlock()
        transcriber?.feed(samples)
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
                        })
                }
                self.model.status = ""
            } catch {
                self.model.status = "Live captions couldn't start: \(error.localizedDescription)"
                self.stopTranscribers()
            }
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

    func ask(_ text: String?) {
        guard !busy else { return }
        let q = (text ?? askText).trimmingCharacters(in: .whitespacesAndNewlines)
        let live = transcript?() ?? ""
        guard !live.isEmpty else {
            question = q.isEmpty ? "What did I miss?" : q
            answer = "Nothing has been captioned yet."
            return
        }
        guard FileManager.default.isExecutableFile(atPath: ownscribePath) else {
            answer = "ownscribe wasn't found at \(ownscribePath)."
            return
        }
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tw-live-\(UUID().uuidString).txt")
        guard (try? live.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
        question = q.isEmpty ? "What did I miss?" : q
        askText = ""
        answer = ""
        askStatus = "Starting the local model…"
        busy = true

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ownscribePath)
        process.arguments = ["ask", "--json", "--transcript-file", file.path, q]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = shellPath
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        var buffer = Data()
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                DispatchQueue.main.async { self?.handle(event) }
            }
        }
        process.terminationHandler = { [weak self] proc in
            out.fileHandleForReading.readabilityHandler = nil
            try? FileManager.default.removeItem(at: file)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.askStatus = ""
                self.process = nil
                if self.answer.isEmpty && proc.terminationStatus != 0 {
                    self.answer = "The local model couldn't answer (status \(proc.terminationStatus))."
                }
            }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            busy = false
            askStatus = ""
            answer = "Couldn't start ownscribe: \(error.localizedDescription)"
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
                        Text(companion.question).font(.callout.bold())
                        Spacer()
                        if companion.busy {
                            ProgressView().controlSize(.small)
                        }
                        Button { companion.dismissAnswer() } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .foregroundColor(.secondary)
                            .help(companion.busy ? "Stop" : "Close")
                    }
                    if companion.answer.isEmpty {
                        Text(companion.askStatus).font(.callout).foregroundColor(.secondary)
                    } else {
                        ScrollView {
                            Text(markdown(companion.answer))
                                .font(.callout)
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
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .help(companion.notesSaved.joined(separator: "\n"))
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "questionmark.bubble").foregroundColor(.secondary)
                TextField("Ask about this call, e.g. \"what did they just ask me?\"", text: $companion.askText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { companion.ask(nil) }
                    .disabled(companion.busy)
                Button("What did I miss?") { companion.ask("") }
                    .disabled(companion.busy)
                    .help("A quick catch-up on the last few minutes, from the local model")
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

@available(macOS 26.0, *)
struct LiveCaptionsView: View {
    @ObservedObject var model: LiveCaptionsModel
    let companion: CallCompanion
    @AppStorage("liveCaptionsTextSize") private var textSize = 15.0
    @AppStorage("liveCaptionsTranslationFirst") private var translationFirst = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Spoken", selection: $model.language) {
                    ForEach(liveLanguages, id: \.id) { Text($0.name).tag($0.id) }
                }
                .fixedSize()
                Picker("Translate to", selection: $model.translateTo) {
                    Text("Off").tag("")
                    ForEach(liveLanguages, id: \.id) { Text($0.name).tag(liveLanguageCode($0.id)) }
                }
                .fixedSize()
                if model.translating {
                    Toggle("English first", isOn: $translationFirst)
                        .toggleStyle(.checkbox)
                        .help("Show the translation in large type, with what was said under it")
                }
                Spacer()
                Button { textSize = max(11, textSize - 2) } label: { Image(systemName: "textformat.size.smaller") }
                    .help("Smaller text")
                Button { textSize = min(32, textSize + 2) } label: { Image(systemName: "textformat.size.larger") }
                    .help("Larger text")
                Button(action: model.clear) { Image(systemName: "trash") }
                    .help("Clear the window (the saved transcript isn't affected)")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if model.lines.isEmpty && model.partial.isEmpty {
                            Text(model.recording ? "Listening…" : "Live captions appear here while a call is being recorded.")
                                .foregroundColor(.secondary)
                        }
                        ForEach(model.lines) { line in
                            row(isMe: line.isMe, text: line.text, translation: line.translation, live: false)
                        }
                        ForEach(model.partial.keys.sorted(), id: \.self) { source in
                            row(isMe: source == 0, text: model.partial[source] ?? "",
                                translation: model.partialTranslation[source], live: true)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.revision) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            Divider()
            CompanionBar(companion: companion, recording: model.recording)
            if !model.status.isEmpty || model.needsDownload {
                Divider()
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
                .font(.callout)
                .foregroundColor(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
        .frame(minWidth: 380, minHeight: 200)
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

    @ViewBuilder
    private func row(isMe: Bool, text: String, translation: String?, live: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(isMe ? model.meLabel : model.themLabel)
                .font(.system(size: textSize * 0.8, weight: .semibold))
                .foregroundColor(isMe ? .accentColor : .orange)
                .frame(width: textSize * 3.6, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                if translationFirst, let translation {
                    Text(translation)
                        .font(.system(size: textSize))
                        .foregroundColor(live ? .secondary : .primary)
                        .textSelection(.enabled)
                    Text(text)
                        .font(.system(size: textSize * 0.8))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                } else {
                    Text(text)
                        .font(.system(size: textSize))
                        .foregroundColor(live ? .secondary : .primary)
                        .textSelection(.enabled)
                    if let translation {
                        Text(translation)
                            .font(.system(size: textSize * 0.9))
                            .italic()
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
