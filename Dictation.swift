// Dictation (hold ⌃⌥D): hold the shortcut, speak, let go, and the words are typed where your
// cursor is, in any app. A quick tap keeps it listening until the next tap. ⌃⌥⇧D does the same
// and then has the local model tidy it up (filler words, punctuation, paragraphs) first.
// Spoken commands work in both: "new line", "new paragraph", "period", "comma", "question mark".
//
// The mic goes to macOS's on-device speech model (SpeechTranscriber, macOS 26), the same one
// Live Captions use; nothing leaves the Mac and no model needs loading in ownscribe. Typing goes
// through the clipboard and ⌘V (which needs Accessibility); without it the words are left on
// the clipboard.

import AppKit
import Combine
import AVFAudio
import AVFoundation
import Speech
import SwiftUI

@available(macOS 26.0, *)
final class DictationModel: ObservableObject {
    enum Phase { case idle, starting, listening, finishing, polishing, done(String), failed(String) }
    @Published var phase: Phase = .idle
    @Published var committed = ""
    @Published var partial = ""
    @Published var level: Float = 0
    /// A tap started it: it keeps listening until the next tap.
    @Published var latched = false
    /// Tidy it up with the local model before typing it.
    @Published var polish = false

    var text: String {
        [committed, partial].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

@available(macOS 26.0, *)
final class DictationController {
    let model = DictationModel()
    var language = "en-US"
    var ownscribePath = ""
    private var panel: NSPanel?
    private var engine: AVAudioEngine?
    private var transcriber: LiveTranscriber?
    private var pressedAt = Date.distantPast
    private var listening = false
    private var hideWork: DispatchWorkItem?
    /// Audio captured before the speech model was ready, fed to it once it is.
    private var early: [[Float]] = []
    private var ready = false
    /// Let go before the speech model was ready: finish as soon as it is.
    private var finishWhenReady = false
    private let lock = NSLock()

    // MARK: Shortcut

    func keyDown(polish: Bool) {
        if listening {
            if model.latched { finish() }  // the tap that ends a tapped dictation
            return
        }
        pressedAt = Date()
        model.polish = polish
        start()
    }

    func keyUp() {
        guard listening, !model.latched else { return }
        if Date().timeIntervalSince(pressedAt) < 0.35 {
            model.latched = true  // a tap: keep listening until the next one
        } else {
            finish()
        }
    }

    // MARK: Listening

    private func start() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            show(.failed("Allow the microphone, then try again."))
            return
        default:
            show(.failed("TeamsWatcher can't use the microphone. Allow it in System Settings › Privacy & Security › Microphone."))
            return
        }
        listening = true
        model.latched = false
        model.committed = ""
        model.partial = ""
        lock.withLock {
            early = []
            ready = false
            finishWhenReady = false
        }
        show(.starting)
        NSSound(named: "Tink")?.play()

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1,
                                         interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            listening = false
            show(.failed("No microphone found."))
            return
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.capture(buffer, converter: converter, target: target)
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            listening = false
            show(.failed("The microphone couldn't start: \(error.localizedDescription)"))
            return
        }
        self.engine = engine

        let transcriber = LiveTranscriber()
        lock.withLock { self.transcriber = transcriber }
        let requested = Locale(identifier: language)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
                self.abort("Dictation isn't available in \(liveLanguageName(self.language)) on this Mac.")
                return
            }
            do {
                try await transcriber.start(
                    locale: locale,
                    onDownload: { Task { @MainActor in self.model.partial = "Downloading the speech model (once)…" } },
                    onResult: { text, final in
                        Task { @MainActor in
                            if final {
                                self.model.committed += (self.model.committed.isEmpty ? "" : " ") + text
                                self.model.partial = ""
                            } else {
                                self.model.partial = text
                            }
                        }
                    })
            } catch {
                self.abort("Dictation couldn't start: \(error.localizedDescription)")
                return
            }
            let backlog: [[Float]]? = self.lock.withLock {
                guard self.transcriber === transcriber else { return nil }
                self.ready = true
                defer { self.early = [] }
                return self.early
            }
            guard let backlog else { return }
            backlog.forEach { transcriber.feed($0) }
            if self.lock.withLock({ self.finishWhenReady }) {
                self.complete(transcriber)
                return
            }
            if case .starting = self.model.phase { self.model.phase = .listening }
        }
    }

    /// Called on the audio thread: 16 kHz mono for the speech model, and a level for the meter.
    private func capture(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, target: AVAudioFormat) {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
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
        guard error == nil, out.frameLength > 0, let data = out.floatChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
        let rms = sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(1, samples.count)))
        DispatchQueue.main.async { [weak self] in self?.model.level = min(1, rms * 12) }
        let transcriber: LiveTranscriber? = lock.withLock {
            if ready { return self.transcriber }
            if early.count < 400 { early.append(samples) }  // ~25 s
            return nil
        }
        transcriber?.feed(samples)
    }

    private func stopMic() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func abort(_ message: String) {
        stopMic()
        let transcriber: LiveTranscriber? = lock.withLock {
            defer { self.transcriber = nil; ready = false }
            return self.transcriber
        }
        transcriber?.stop()
        listening = false
        show(.failed(message))
    }

    private func finish() {
        guard listening else { return }
        listening = false
        model.latched = false
        // A little more audio, so the last word isn't cut off.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.stopMic()
            self.model.phase = .finishing
            let transcriber: LiveTranscriber? = self.lock.withLock {
                guard self.ready else {
                    self.finishWhenReady = true  // the start task finishes once the backlog is in
                    return nil
                }
                return self.transcriber
            }
            if let transcriber { self.complete(transcriber) }
        }
    }

    private func complete(_ transcriber: LiveTranscriber) {
        lock.withLock {
            if self.transcriber === transcriber { self.transcriber = nil }
            ready = false
            finishWhenReady = false
        }
        Task { @MainActor in
            await transcriber.finish()
            self.deliver(self.model.text)
        }
    }

    private func deliver(_ raw: String) {
        let text = SpokenCommands.apply(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            show(.failed("Didn't catch anything."))
            return
        }
        guard model.polish, FileManager.default.isExecutableFile(atPath: ownscribePath) else {
            type(text)
            return
        }
        show(.polishing)
        let draft = DraftModel()
        draft.ownscribePath = ownscribePath
        draft.mode = .polish
        draft.source = text
        polisher = draft
        polishWatch = draft.$busy.dropFirst().filter { !$0 }.first().sink { [weak self, weak draft] _ in
            DispatchQueue.main.async {
                guard let self, let draft else { return }
                let polished = draft.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if let error = draft.error { log("Polish failed, typing it as spoken: \(error)") }
                self.type(polished.isEmpty ? text : polished)
                self.polisher = nil
            }
        }
        draft.run()
    }

    private var polisher: DraftModel?
    private var polishWatch: AnyCancellable?

    private func type(_ text: String) {
        let typed = Selection.paste(text)
        show(.done(typed ? text : "Copied: press ⌘V to paste."))
        log("Dictation: \(text.count) characters\(typed ? "" : ", left on the clipboard")")
    }

    // MARK: Panel

    private func show(_ phase: DictationModel.Phase) {
        model.phase = phase
        hideWork?.cancel()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.minY + 90))
        }
        panel.orderFrontRegardless()
        switch phase {
        case .done, .failed:
            let work = DispatchWorkItem { [weak self] in self?.panel?.orderOut(nil) }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
        default: break
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 64),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.sharingType = Privacy.sharing
        panel.contentView = NSHostingView(rootView: DictationHUD(model: model))
        return panel
    }
}

@available(macOS 26.0, *)
struct DictationHUD: View {
    @ObservedObject var model: DictationModel

    var body: some View {
        HStack(spacing: 12) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ui(.caption).bold()).foregroundColor(.white.opacity(0.7))
                Text(detail)
                    .font(.ui(.callout))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(width: 420, height: 64)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var icon: some View {
        switch model.phase {
        case .done: Image(systemName: "checkmark.circle.fill").font(.ui(.title2)).foregroundColor(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").font(.ui(.title2)).foregroundColor(.orange)
        case .finishing, .polishing: ProgressView().controlSize(.small).frame(width: 26)
        default:
            ZStack {
                Circle().fill(Color.red.opacity(0.25)).frame(width: 18 + CGFloat(model.level) * 16)
                Image(systemName: "mic.fill").foregroundColor(.red)
            }
            .frame(width: 34, height: 34)
            .animation(.easeOut(duration: 0.1), value: model.level)
        }
    }

    private var title: String {
        switch model.phase {
        case .idle: return "Getting ready…"
        case .starting, .listening:
            let what = model.polish ? "polish and type it" : "type it"
            return model.latched ? "Listening · tap again to \(what)" : "Listening · let go to \(what)"
        case .finishing: return "Typing…"
        case .polishing: return "Polishing…"
        case .done: return "Done"
        case .failed: return "Dictation"
        }
    }

    private var detail: String {
        switch model.phase {
        case .done(let message), .failed(let message): return message
        default:
            let t = model.text
            return t.isEmpty ? "Speak now" : t
        }
    }
}

/// Words said while dictating that mean punctuation or layout.
enum SpokenCommands {
    private static let rules: [(String, String)] = [
        (#"\s*\bnew paragraph\b[.,]?\s*"#, "\n\n"),
        (#"\s*\b(new line|next line)\b[.,]?\s*"#, "\n"),
        // Not "the period", "a trial period"…
        (#"(?<!\b(?:the|a|an|this|that|each|per|trial|grace|same|test|time|pay|notice))\s+(?:full stop|period)\b[.,]?"#,
         "."),
        (#"\s*\bcomma\b[.,]?"#, ","),
        (#"\s*\bquestion mark\b[.,]?"#, "?"),
        (#"\s*\bexclamation (mark|point)\b[.,]?"#, "!"),
        (#"\s*\bcolon\b[.,]?"#, ":"),
        (#"\s*\b(bullet point|bullet)\b[.,]?\s*"#, "\n• "),
    ]

    static func apply(_ text: String) -> String {
        var out = text
        for (pattern, replacement) in rules {
            out = out.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        // A capital after a sentence ends or a line starts.
        var result = ""
        var capitalize = true
        for ch in out {
            if capitalize, ch.isLetter {
                result.append(contentsOf: ch.uppercased())
                capitalize = false
            } else {
                result.append(ch)
                if ".?!\n".contains(ch) { capitalize = true } else if !ch.isWhitespace && ch != "•" { capitalize = false }
            }
        }
        // ".." from "period." and doubled spaces.
        return result.replacingOccurrences(of: #"([.?!,:])\1+"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
    }
}

