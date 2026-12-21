// Draft a reply (⌃⇧W): select a message in Outlook or Teams, press the shortcut, and the local
// model drafts a reply from what was actually said and agreed in your meetings, listing the
// meetings it used. The same panel rewrites, shortens or fixes your own text.
//
// Runs `ownscribe draft --json --mode <mode> --text-file <file>`, the same JSON lines as Ask.
// Reading the selection and pasting back need Accessibility; without it the panel works from
// what you copied and leaves the draft on the clipboard.

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

enum DraftMode: String, CaseIterable, Identifiable {
    case reply, rewrite, shorten, fix, polish
    var id: String { rawValue }
    var label: String {
        switch self {
        case .reply: return "Reply from my meetings"
        case .rewrite: return "Rewrite"
        case .shorten: return "Shorten"
        case .fix: return "Fix spelling"
        case .polish: return "Clean up rough notes"
        }
    }
}

/// The selected text in the app you're in, and pasting into it (Accessibility).
enum Selection {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// The focused element's selected text, when the app exposes it.
    static func selectedText() -> String? {
        guard trusted else { return nil }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &value)
                == .success, let text = value as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    static func postKey(_ key: CGKeyCode, flags: CGEventFlags = .maskCommand) {
        // The flags are set outright, so keys of the shortcut still held down don't mix in.
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// Copies the selection with ⌘C (for apps like Teams and the new Outlook that don't expose it),
    /// then puts the clipboard back as it was.
    static func copySelection(done: @escaping (String?) -> Void) {
        guard trusted else { return done(nil) }
        let pasteboard = NSPasteboard.general
        let saved = savedItems()
        let before = pasteboard.changeCount
        postKey(CGKeyCode(kVK_ANSI_C))
        var tries = 0
        func check() {
            tries += 1
            if pasteboard.changeCount != before {
                let text = pasteboard.string(forType: .string)
                restore(saved)
                done(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? text : nil)
            } else if tries < 8 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
            } else {
                done(nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
    }

    /// Types *text* where the cursor is: through the clipboard and ⌘V, then puts the clipboard back.
    /// Returns false (text left on the clipboard) when TeamsWatcher may not paste.
    @discardableResult
    static func paste(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        guard trusted else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return false
        }
        let saved = savedItems()
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        postKey(CGKeyCode(kVK_ANSI_V))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { restore(saved) }
        return true
    }

    private static func savedItems() -> [[NSPasteboard.PasteboardType: Data]] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
    }

    private static func restore(_ saved: [[NSPasteboard.PasteboardType: Data]]) {
        guard !saved.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(saved.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        })
    }
}

final class DraftModel: ObservableObject {
    @Published var source = ""
    /// Where the text came from: "Selected in Outlook", "From the clipboard".
    @Published var origin = ""
    @Published var mode: DraftMode = .reply
    @Published var note = ""
    @Published var output = ""
    @Published var status: String?
    @Published var error: String?
    @Published var sources: [AskSource] = []
    @Published var folders: [Int: (String, String)] = [:]  // ref → (folder, at)
    @Published var busy = false
    var ownscribePath = ""
    /// Runs this ownscribe command instead of `draft` (for the weekly project update).
    var customArgs: [String]?
    private var process: Process?

    func run() {
        stop()
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || customArgs != nil else {
            error = "Select a message (or copy it) and press \(draftShortcutLabel), or paste it above."
            return
        }
        guard FileManager.default.isExecutableFile(atPath: ownscribePath) else {
            error = "ownscribe wasn't found at \(ownscribePath)."
            return
        }
        output = ""
        error = nil
        sources = []
        folders = [:]
        status = mode == .reply || customArgs != nil ? "Looking through your meetings…" : "Writing…"
        busy = true

        let dir = FileManager.default.temporaryDirectory
        let input = dir.appendingPathComponent("teamswatcher-draft-\(UUID().uuidString).txt")
        let errors = dir.appendingPathComponent("teamswatcher-draft-\(UUID().uuidString).log")
        try? text.write(to: input, atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: errors.path, contents: nil)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ownscribePath)
        var args = ["draft", "--json", "--mode", mode.rawValue, "--text-file", input.path]
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { args += ["--note", n] }
        process.arguments = customArgs ?? args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = shellPath
        env["PYTHONUNBUFFERED"] = "1"
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = (try? FileHandle(forWritingTo: errors)) ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            busy = false
            status = nil
            self.error = "Couldn't start ownscribe: \(error.localizedDescription)"
            return
        }
        self.process = process
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let handle = pipe.fileHandleForReading
            var pending = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 0x0A) {
                    let line = Data(pending[pending.startIndex..<newline])
                    pending = Data(pending[pending.index(after: newline)...])
                    DispatchQueue.main.async { self?.handle(line, process) }
                }
            }
            process.waitUntilExit()
            let detail = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: errors)
            try? FileManager.default.removeItem(at: input)
            let code = process.terminationStatus
            DispatchQueue.main.async {
                guard let self, self.process === process else { return }
                self.process = nil
                self.busy = false
                self.status = nil
                if code != 0 && code != 15 && self.error == nil {
                    let tail = detail.split(separator: "\n").suffix(5).joined(separator: "\n")
                    self.error = tail.isEmpty ? "ownscribe exited with status \(code)." : tail
                    log("Draft failed (status \(code)): \(tail)")
                }
            }
        }
    }

    func stop() {
        if let process, process.isRunning { process.terminate() }
        process = nil
        busy = false
        status = nil
    }

    private func handle(_ line: Data, _ from: Process) {
        guard from === process,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let event = object["event"] as? String else { return }
        switch event {
        case "status": status = object["message"] as? String
        case "token": output += object["text"] as? String ?? ""
        case "answer": output = object["text"] as? String ?? output
        case "error": error = object["message"] as? String
        case "sources":
            let list = object["sources"] as? [[String: Any]] ?? []
            sources = list.map { s in
                AskSource(ref: s["ref"] as? Int ?? 0, title: s["title"] as? String ?? "",
                          date: s["date"] as? String ?? "", time: s["time"] as? String ?? "",
                          at: s["at"] as? String ?? "", notes: s["notes"] as? String ?? "")
            }
            for s in list {
                if let ref = s["ref"] as? Int, let folder = s["folder"] as? String {
                    folders[ref] = (folder, s["at"] as? String ?? "")
                }
            }
        default: break
        }
    }
}

final class DraftController: NSObject, NSWindowDelegate {
    let model = DraftModel()
    var ownscribePath = "" { didSet { model.ownscribePath = ownscribePath } }
    /// Opens a meeting at a time in its transcript.
    var openMeeting: ((String, Double?) -> Void)?
    private var panel: NSPanel?
    /// The app the text came from, to paste the draft back into.
    private var targetApp: NSRunningApplication?

    /// Picks up the selected text (or the clipboard), then shows the panel and starts a reply.
    func open(useClipboard: Bool = false) {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier { targetApp = front }
        let appName = targetApp?.localizedName ?? "the app"
        if useClipboard {
            present(NSPasteboard.general.string(forType: .string), origin: "From the clipboard")
            return
        }
        if let text = Selection.selectedText() {
            present(text, origin: "Selected in \(appName)")
            return
        }
        // Let go of ⌃⇧ first, so the copy isn't ⌃⇧⌘C.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            Selection.copySelection { [weak self] text in
                if let text {
                    self?.present(text, origin: "Selected in \(appName)")
                } else {
                    let clip = NSPasteboard.general.string(forType: .string)
                    self?.present(clip, origin: clip == nil ? "" : Selection.trusted
                                  ? "Nothing selected · from the clipboard" : "From the clipboard")
                }
            }
        }
    }

    private func present(_ text: String?, origin: String) {
        let changed = (text ?? "") != model.source || model.output.isEmpty
        if let text, changed {
            model.source = text
            model.origin = origin
            model.mode = .reply
            model.note = ""
        }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        if text != nil, changed { model.run() }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 640),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Draft"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none  // client email doesn't show up in screen sharing
        panel.delegate = self
        panel.setFrameAutosaveName("TeamsWatcherDraft")
        if !panel.setFrameUsingName("TeamsWatcherDraft") { panel.center() }
        panel.contentView = NSHostingView(rootView: DraftView(
            model: model,
            targetName: { [weak self] in self?.targetApp?.localizedName },
            paste: { [weak self] in self?.pasteBack() },
            openSource: { [weak self] ref in self?.openSource(ref) }))
        return panel
    }

    func windowWillClose(_ notification: Notification) { model.stop() }

    private func pasteBack() {
        let text = model.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        panel?.orderOut(nil)
        guard let target = targetApp else {
            Selection.paste(text)  // nowhere to go back to: leave it on the clipboard
            return
        }
        target.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if !Selection.paste(text) { NSSound.beep() }  // on the clipboard: press ⌘V
        }
    }

    private func openSource(_ ref: Int) {
        guard let (folder, at) = model.folders[ref] else { return }
        openMeeting?(folder, at.isEmpty ? nil : parseClock(at))
    }
}

struct DraftView: View {
    @ObservedObject var model: DraftModel
    let targetName: () -> String?
    let paste: () -> Void
    let openSource: (Int) -> Void
    @State private var showSource = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DisclosureGroup(isExpanded: $showSource) {
                TextEditor(text: $model.source)
                    .font(.ui(.callout))
                    .frame(minHeight: 90, maxHeight: 160)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
            } label: {
                HStack {
                    Text(model.mode == .reply ? "Replying to" : "Your text").font(.ui(.headline))
                    Text(model.source.isEmpty ? "nothing selected" : preview)
                        .foregroundColor(.secondary).lineLimit(1)
                    Spacer()
                    if !model.origin.isEmpty { Text(model.origin).font(.ui(.caption)).foregroundColor(.secondary) }
                }
            }

            HStack(spacing: 8) {
                Picker("", selection: $model.mode) {
                    ForEach(DraftMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: model.mode) { _, _ in model.run() }
            }
            HStack {
                TextField(model.mode == .reply ? "What do you want to say? (optional: “yes, but next week”)"
                          : "Anything to keep in mind? (optional)", text: $model.note)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.run() }
                Button(model.busy ? "Stop" : "Draft Again") { model.busy ? model.stop() : model.run() }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.output)
                    .font(.ui(.body))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.25)))
                if model.output.isEmpty, let status = model.status {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(status).foregroundColor(.secondary)
                    }
                    .padding(14)
                }
            }
            .frame(minHeight: 200)

            if let error = model.error {
                Text(error).foregroundColor(.red).font(.ui(.callout)).textSelection(.enabled)
            }

            if model.mode == .reply && !model.sources.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("From these meetings").font(.ui(.caption).bold()).foregroundColor(.secondary)
                    ForEach(model.sources) { source in
                        Button {
                            openSource(source.ref)
                        } label: {
                            Label("\(source.title) · \(source.date)" + (source.at.isEmpty ? "" : " at \(source.at)"),
                                  systemImage: "waveform")
                        }
                        .buttonStyle(.link)
                    }
                }
            } else if model.mode == .reply && !model.busy && !model.output.isEmpty && model.error == nil {
                Text("No meeting covered this, so the draft only uses the message itself.")
                    .font(.ui(.caption)).foregroundColor(.secondary)
            }

            HStack {
                if !Selection.trusted {
                    Text("Tip: allow pasting in Settings › Recording so \(draftShortcutLabel) reads the selection itself.")
                        .font(.ui(.caption)).foregroundColor(.secondary)
                }
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.output, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .disabled(model.output.isEmpty)
                Button(pasteLabel, action: paste)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.output.isEmpty || model.busy)
            }
        }
        .padding(16)
        .frame(minWidth: 520, minHeight: 520)
    }

    private var preview: String {
        model.source.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    private var pasteLabel: String {
        guard let name = targetName() else { return "Copy and Close" }
        return Selection.trusted ? "Paste into \(name)" : "Copy and Go Back to \(name)"
    }
}
