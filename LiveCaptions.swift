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
        var id = UUID()
        var at = Date()
        let isMe: Bool
        let text: String
        var translation: String?
    }

    /// A line as shown: finished, or still being heard (live).
    struct Row: Identifiable, Equatable {
        let id: UUID
        let isMe: Bool
        let text: String
        let translation: String?
        let live: Bool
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
    }

    var sourceCode: String { liveLanguageCode(language) }
    var translating: Bool { !translateTo.isEmpty && translateTo != sourceCode }

    /// Finished lines, then what's being heard now, with ids that don't change when a line
    /// is finished (so it settles in place instead of being replaced).
    var rows: [Row] {
        var out = lines.map { Row(id: $0.id, isMe: $0.isMe, text: $0.text, translation: $0.translation, live: false) }
        for source in partial.keys.sorted() {
            guard let text = partial[source], !text.isEmpty else { continue }
            out.append(Row(id: partialIDs[source] ?? UUID(), isMe: source == 0, text: text,
                           translation: partialTranslation[source], live: true))
        }
        return out
    }

    func update(source: UInt8, text: String, final: Bool) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if final {
            partial[source] = nil
            let id = partialIDs.removeValue(forKey: source) ?? UUID()
            // Show the last in-progress translation until the finished one replaces it.
            let interim = partialTranslation.removeValue(forKey: source)
            partialDirty.remove(source)
            if !clean.isEmpty {
                lines.append(Line(id: id, isMe: source == 0, text: clean, translation: interim))
                if lines.count > 1000 { lines.removeFirst(lines.count - 1000) }
                translate(lines[lines.count - 1].id)
            }
        } else {
            partial[source] = clean.isEmpty ? nil : clean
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

    func clear() {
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

    /// Shows the pop-out caption strip: a few lines that float over the meeting app.
    func show() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 170),
                                styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "Live Captions"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            // Captions and notes are private: keep them out of screen sharing and recordings.
            panel.sharingType = .none
            panel.contentView = NSHostingView(rootView: LiveStripView(
                model: model,
                openFull: { [weak self] in self?.onOpenFull?() }))
            panel.delegate = self
            panel.setFrameAutosaveName("LiveCaptionsStrip")
            if !panel.setFrameUsingName("LiveCaptionsStrip"), let screen = NSScreen.main {
                let area = screen.visibleFrame
                panel.setFrameOrigin(NSPoint(x: area.midX - 260, y: area.minY + 40))
            }
            self.panel = panel
        }
        panel?.orderFrontRegardless()
        startIfNeeded()
    }

    /// Closes the pop-out strip (the live page keeps the captions going if it's open).
    func closeStrip() {
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if !pageVisible { stopTranscribers() }
    }

    /// The live page in the TeamsWatcher window appeared or went away.
    func setPageVisible(_ visible: Bool) {
        pageVisible = visible
        if visible { startIfNeeded() } else if !isOpen { stopTranscribers() }
    }

    func recordingStarted(at start: Date = Date()) {
        model.recording = true
        model.recordingStart = start
        model.meetingTitle = nil
        model.clear()
        companion.notesSaved = []
        model.status = ""
        if isOpen || pageVisible { startIfNeeded() }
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
                        CaptionRowView(row: row, meLabel: model.meLabel, themLabel: model.themLabel,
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

@available(macOS 26.0, *)
struct CaptionRowView: View {
    let row: LiveCaptionsModel.Row
    let meLabel: String
    let themLabel: String
    let textSize: Double
    let translationFirst: Bool
    let reduceMotion: Bool
    let compact: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            HStack(spacing: 4) {
                if row.live && !reduceMotion {
                    Image(systemName: "waveform")
                        .font(.system(size: textSize * 0.6))
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                }
                Text(row.isMe ? meLabel : themLabel)
                    .font(.system(size: textSize * 0.8, weight: .semibold))
            }
            .foregroundColor(row.isMe ? .accentColor : .orange)
            .frame(width: textSize * (compact ? 4 : 4.6), alignment: .trailing)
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
                            .textSelection(.enabled)
                            .contentTransition(.opacity)
                            .transition(.opacity)
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeIn(duration: 0.35), value: row.translation)
            .animation(.easeOut(duration: 0.3), value: row.live)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// While a line is still being heard, its words appear one by one; once it's final it's
    /// ordinary selectable text.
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
                .textSelection(.enabled)
        }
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
            .font(.callout)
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
                Text(model.meetingTitle ?? "Live call").font(.title3.bold()).lineLimit(1)
                Spacer()
                Button(action: bookmark) { Image(systemName: "bookmark") }
                    .help("Bookmark this moment (\(bookmarkShortcutLabel))")
                    .disabled(!model.recording)
                Menu {
                    Picker("Spoken", selection: $model.language) {
                        ForEach(liveLanguages, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Picker("Translate to", selection: $model.translateTo) {
                        Text("Off").tag("")
                        ForEach(liveLanguages, id: \.id) { Text($0.name).tag(liveLanguageCode($0.id)) }
                    }
                    if model.translating {
                        Toggle("Show the Translation First", isOn: $translationFirst)
                    }
                    Divider()
                    Button("Larger Text") { textSize = min(32, textSize + 2) }
                    Button("Smaller Text") { textSize = max(11, textSize - 2) }
                    Divider()
                    Button("Clear Captions", action: model.clear)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Language, translation and text size")
                Button(action: popOut) { Image(systemName: "pip.exit") }
                    .help("Pop out a small caption strip that floats over the meeting")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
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

/// The pop-out: the last few caption lines, floating over the meeting app.
@available(macOS 26.0, *)
struct LiveStripView: View {
    @ObservedObject var model: LiveCaptionsModel
    var openFull: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(model.recording ? Color.red : Color.secondary).frame(width: 7, height: 7)
                Text(model.meetingTitle ?? (model.recording ? "Live captions" : "Not recording"))
                    .font(.caption.bold())
                    .lineLimit(1)
                Spacer()
                if model.needsDownload || !model.status.isEmpty {
                    Text(model.needsDownload ? "Translation needs a download" : model.status)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Button(action: openFull) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless)
                    .help("Open the whole call in TeamsWatcher: notes, questions, options")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            CaptionStream(model: model, compact: true)
        }
        .frame(minWidth: 320, minHeight: 110)
    }
}
