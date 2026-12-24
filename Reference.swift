// AI apps (Settings › About): connecting Claude to the read-only MCP server, and the reference of everything
// the part behind the app can do. `ownscribe reference` makes that page from its own code.

import AppKit
import SwiftUI
import WebKit

/// Claude for Mac's list of MCP servers. Only our own entry is ever added, changed or removed.
enum ClaudeApp {
    static let name = "teamswatcher"
    private static let file = expand("~/Library/Application Support/Claude/claude_desktop_config.json")

    static var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") != nil
    }

    static func entry(_ command: String) -> [String: Any] { ["command": command, "args": ["mcp"]] }

    static func json(_ value: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Everything in the file; nil when it's there but can't be read, so it isn't overwritten.
    private static func read() -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: file) else { return [:] }
        guard let data = FileManager.default.contents(atPath: file) else { return nil }
        if data.allSatisfy({ [0x20, 0x0A, 0x0D, 0x09].contains($0) }) { return [:] }
        guard let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              all["mcpServers"] == nil || all["mcpServers"] is [String: Any] else { return nil }
        return all
    }

    static var connected: Bool { (read()?["mcpServers"] as? [String: Any])?[name] != nil }

    /// Adds TeamsWatcher, or with nil takes it out. Returns what went wrong.
    static func set(_ command: String?) -> String? {
        guard var all = read() else { return "Claude's settings file can't be read, so it was left as it is:\n\(file)" }
        var servers = all["mcpServers"] as? [String: Any] ?? [:]
        servers[name] = command.map(entry)
        all["mcpServers"] = servers
        guard let data = json(all) else { return "Claude's settings couldn't be written." }
        let url = URL(fileURLWithPath: file)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let old = FileManager.default.contents(atPath: file) {
                try old.write(to: url.appendingPathExtension("before-teamswatcher"), options: .atomic)
            }
            try data.write(to: url, options: .atomic)
        } catch { return error.localizedDescription }
        return nil
    }
}

struct AIAppsSection: View {
    let command: String
    @State private var connected = false
    @State private var copied = ""
    @State private var note: String?

    private func copy(_ what: String, _ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = what
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if copied == what { copied = "" } }
    }

    private func connect() {
        let alert = NSAlert()
        alert.messageText = "Let Claude read your meetings?"
        alert.informativeText = "Claude can then search and read your meetings, summaries and to-dos when you ask it something. "
            + "Whatever it reads is sent to Claude, so don't connect it if your calls have to stay on this Mac. "
            + "It can't change anything here, and you can disconnect it at any time."
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        change(command, "Connected. Quit and reopen Claude to use it.")
    }

    private func change(_ command: String?, _ done: String) {
        if let problem = ClaudeApp.set(command) { tellFailed("Couldn't change Claude's settings", problem) } else { note = done }
        connected = ClaudeApp.connected
    }

    private var status: String {
        if let note { return note }
        if connected { return "Connected. It can read your meetings, not change them." }
        return ClaudeApp.isInstalled ? "Not connected." : "Claude isn't installed on this Mac."
    }

    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude for Mac")
                    footnote(status)
                }
                Spacer()
                if connected {
                    Button("Disconnect") { change(nil, "Disconnected. Quit and reopen Claude to finish.") }
                } else {
                    Button("Connect…", action: connect).disabled(!ClaudeApp.isInstalled)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude Code and other AI apps")
                    footnote("The command to run in Terminal, or the settings to paste into another app that uses MCP.")
                }
                Spacer()
                Button(copied == "command" ? "Copied" : "Copy Command") {
                    let quoted = "'" + command.replacingOccurrences(of: "'", with: "'\\''") + "'"
                    copy("command", "claude mcp add --scope user \(ClaudeApp.name) -- \(quoted) mcp")
                }
                Button(copied == "settings" ? "Copied" : "Copy Settings") {
                    let all = ["mcpServers": [ClaudeApp.name: ClaudeApp.entry(command)]]
                    copy("settings", ClaudeApp.json(all).map { String(decoding: $0, as: UTF8.self) } ?? "")
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reference")
                    footnote("Every AI tool, to look up and try, and every Terminal command.")
                }
                Spacer()
                Button("Open Reference") { NotificationCenter.default.post(name: .twShowReference, object: nil) }
            }
        } header: {
            Text("AI Apps and Commands")
        } footer: {
            footnote("AI apps can only read. Whatever one reads from your meetings is sent to the company that makes it. "
                     + "Nothing is connected until you connect it.")
        }
        .onAppear { connected = ClaudeApp.connected }
    }
}

/// The reference in its own window. Its Try It buttons run one read-only tool; the page can't reach anything else.
final class ReferenceController: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private var window: NSWindow?
    private var web: WKWebView?
    private var command = ""

    func show(_ command: String) {
        self.command = command
        if window == nil { make() }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        OwnscribeJSON.run(command, ["reference"], timeout: 60) { [weak self] data in
            guard let data, !data.isEmpty else {
                self?.window?.close()
                return tellFailed("Couldn't open the reference", "Help › Report a Problem has the details.")
            }
            self?.web?.loadHTMLString(String(decoding: data, as: UTF8.self), baseURL: nil)
        }
    }

    private func make() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "teamswatcher")
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 860, height: 720), configuration: configuration)
        view.navigationDelegate = self
        let w = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "AI Tools and Commands"
        w.contentView = view
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 560, height: 400)
        w.center()
        (window, web) = (w, view)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: String], let tool = body["tool"], let args = body["args"] else {
            return replyHandler(nil, "That didn't work.")
        }
        OwnscribeJSON.run(command, ["mcp", "--call=\(tool)", "--args=\(args)"], timeout: 120, evenIfFailed: true) { data in
            let text = data.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            replyHandler(text.isEmpty ? "No answer. Check what you filled in." : text, nil)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.navigationType == .other ? .allow : .cancel)
    }
}
