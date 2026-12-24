// Emails filed in TeamsWatcher: a list on the left and the email itself on the right, read here
// rather than in Mail or Outlook. The page comes from `ownscribe email show`, which removes
// scripts and pictures on the internet (tracking pixels); the web view also blocks any remote
// load and runs no JavaScript, and links open in your browser.

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// What `ownscribe email show` returns.
struct ShownEmail: Decodable {
    struct Attachment: Decodable, Hashable {
        let name: String
        let size: Int
        let type: String
    }

    let subject: String
    let from: String
    let from_address: String
    let to: [String]
    let cc: [String]
    let sent: String?
    let html: String
    let attachments: [Attachment]
    let versions: Int
    let earlier: [String]
}

/// A project's emails (the Email tab), or every email with *project* nil.
struct EmailsPage: View {
    @ObservedObject var model: LibraryModel
    let project: String?
    @State private var selected: String?
    /// Only the last 90 days unless asked: a project's mail piles up.
    @State private var showEarlier = false

    static let format: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return f
    }()

    private var allEmails: [EmailItem] {
        guard let project else { return model.emails }
        return model.emails.filter { $0.project == project }
    }

    private static let window: TimeInterval = 90 * 86400

    private var earlierCount: Int {
        let since = Date().addingTimeInterval(-Self.window)
        return allEmails.filter { ($0.sent ?? Date()) < since }.count
    }

    private var emails: [EmailItem] {
        guard !showEarlier else { return allEmails }
        let since = Date().addingTimeInterval(-Self.window)
        return allEmails.filter { ($0.sent ?? Date()) >= since }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Drag emails from Outlook or Mail onto this window. A newer reply updates its thread.")
                    .font(.ui(.callout)).foregroundColor(.secondary)
                Spacer()
                Button("Add Emails…") { model.chooseEmailsToFile(project: project ?? "") }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()
            if allEmails.isEmpty {
                EmptyState(symbol: "envelope", title: "No emails yet",
                           detail: "Emails you file here become a source of commitments: what people promised you "
                               + "goes to Waiting On, what you promised goes to I Owe.")
            } else {
                HSplitView {
                    VStack(spacing: 0) {
                        List(emails, selection: $selected) { email in
                            row(email).tag(email.id)
                        }
                        if earlierCount > 0 {
                            Divider()
                            Button(showEarlier ? "Only the last 90 days"
                                               : "\(earlierCount) earlier email\(earlierCount == 1 ? "" : "s")") {
                                showEarlier.toggle()
                            }
                            .buttonStyle(.link)
                            .font(.ui(.caption))
                            .padding(8)
                        }
                    }
                    .frame(minWidth: 260, idealWidth: 320, maxWidth: 440)
                    if let email = emails.first(where: { $0.id == selected }) ?? emails.first {
                        EmailReader(model: model, email: email)
                            .id(email.id)
                            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    private func row(_ email: EmailItem) -> some View {
        let items = model.actions.filter { $0.meetingID == email.id }
        let open = items.filter { !$0.done }.count
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(email.from).font(.ui(.body).weight(.medium)).lineLimit(1)
                Spacer()
                if let sent = email.sent {
                    Text(Self.format.string(from: sent)).font(.ui(.caption).monospacedDigit()).foregroundColor(.secondary)
                }
            }
            Text(email.subject).font(.ui(.callout)).lineLimit(1)
            if !email.preview.isEmpty {
                Text(email.preview).font(.ui(.caption)).foregroundColor(.secondary).lineLimit(2)
            }
            if !items.isEmpty {
                Text("\(items.count) commitment\(items.count == 1 ? "" : "s"), \(open) open")
                    .font(.ui(.caption)).foregroundColor(.orange)
            }
        }
        .padding(.vertical, 3)
        .contextMenu { EmailMenu(model: model, email: email) }
    }
}

/// Right-click on an email, and the ⋯ menu in the reader.
struct EmailMenu: View {
    @ObservedObject var model: LibraryModel
    let email: EmailItem

    var body: some View {
        Button("Open in Mail") { NSWorkspace.shared.open(email.message) }
        Menu("Move to Project") {
            ForEach(model.knownProjects, id: \.self) { name in
                Button(name) { if EmailsFile.setProject(email, name) { model.reload() } }
            }
            Divider()
            Button("No Project") { if EmailsFile.setProject(email, "") { model.reload() } }
        }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([email.message]) }
        Divider()
        Button("Remove from TeamsWatcher") {
            NSWorkspace.shared.recycle([email.folder]) { _, _ in DispatchQueue.main.async { model.reload() } }
        }
    }
}

/// One email: who, when, attachments, the commitments found in it, then the email itself.
struct EmailReader: View {
    @ObservedObject var model: LibraryModel
    let email: EmailItem
    @State private var shown: ShownEmail?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let shown {
                EmailWebView(html: shown.html)
            } else if failed {
                EmptyState(symbol: "envelope.badge", title: "This email couldn't be shown",
                           detail: "Open it in Mail from the ⋯ menu instead.")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear(perform: load)
    }

    private var header: some View {
        let items = model.actions.filter { $0.meetingID == email.id }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(shown?.subject ?? email.subject).font(.ui(.title3).bold()).textSelection(.enabled)
                Spacer()
                Menu {
                    EmailMenu(model: model, email: email)
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("More actions")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            Group {
                Text("From ").foregroundColor(.secondary)
                    + Text(email.from).fontWeight(.medium)
                    + Text(email.fromAddress.isEmpty ? "" : " <\(email.fromAddress)>").foregroundColor(.secondary)
                if let shown, !shown.to.isEmpty {
                    Text("To ").foregroundColor(.secondary) + Text(shown.to.joined(separator: ", "))
                }
                if let shown, !shown.cc.isEmpty {
                    Text("Cc ").foregroundColor(.secondary) + Text(shown.cc.joined(separator: ", "))
                }
                HStack(spacing: 10) {
                    if let sent = email.sent {
                        Text(sent.formatted(date: .complete, time: .shortened)).foregroundColor(.secondary)
                    }
                    if let shown, shown.versions > 1 {
                        Label("Latest of \(shown.versions) in this thread", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundColor(.secondary)
                            .help("A newer reply replaced the earlier one here. Earlier versions are kept with the email.")
                    }
                    if !email.project.isEmpty {
                        Label(email.project, systemImage: "folder").foregroundColor(.secondary)
                    }
                }
            }
            .font(.ui(.callout))
            .textSelection(.enabled)
            if let shown, !shown.attachments.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(shown.attachments, id: \.self) { file in
                        Button {
                            save(file)
                        } label: {
                            Label("\(file.name) · \(ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))",
                                  systemImage: "paperclip")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Save to Downloads and show it")
                    }
                }
            }
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Commitments in this email").font(.ui(.caption).weight(.semibold)).foregroundColor(.secondary)
                    ForEach(items) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Toggle("", isOn: Binding(get: { entry.done }, set: { model.complete(entry, $0) }))
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                            Text(entry.text).strikethrough(entry.done)
                                .foregroundColor(entry.done ? .secondary : .primary)
                            if let owner = entry.owner, !owner.isEmpty {
                                Text(owner).font(.ui(.caption)).foregroundColor(.secondary)
                            }
                            if let due = (entry.dueDate ?? entry.due).map({ DueText.short($0) }) {
                                Text(due).font(.ui(.caption)).foregroundColor(.secondary)
                            }
                        }
                        .font(.ui(.callout))
                        DoneNoteView(model: model, entry: entry).padding(.leading, 22)
                        }
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.06)))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func load() {
        OwnscribeJSON.run(model.ownscribePath, ["email", "show", email.folder.path]) { data in
            if let data, let decoded = try? JSONDecoder().decode(ShownEmail.self, from: data) {
                shown = decoded
            } else {
                failed = true
            }
        }
    }

    private func save(_ file: ShownEmail.Attachment) {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        OwnscribeJSON.run(model.ownscribePath, ["email", "save-attachment", email.folder.path, file.name, downloads.path]) { data in
            let path = data.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
            if let path, !path.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            } else {
                model.lastError = "\(file.name) couldn't be saved."
            }
        }
    }
}

/// The email's own formatting, read-only: no JavaScript, nothing loaded from the internet,
/// links open in your browser.
struct EmailWebView: NSViewRepresentable {
    let html: String

    // WebKit's url-filter has no "|": one rule per scheme.
    private static let blockRemote = """
    [{"trigger": {"url-filter": "^https?:"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^ftp:"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^wss?:"}, "action": {"type": "block"}}]
    """

    /// A content security policy in the page too, so nothing remote loads even without the rules:
    /// only inline styles and embedded (data:) images.
    private static func locked(_ html: String) -> String {
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; "
            + "img-src data:; style-src 'unsafe-inline'; font-src data:\">"
        if let head = html.range(of: "<head>", options: .caseInsensitive) {
            return html.replacingCharacters(in: head, with: "<head>" + meta)
        }
        return "<!DOCTYPE html><html><head>" + meta + "</head><body>" + html + "</body></html>"
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        load(html, into: view, context: context)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.html != html { load(html, into: view, context: context) }
    }

    private func load(_ html: String, into view: WKWebView, context: Context) {
        context.coordinator.html = html
        // Remote loads are blocked twice: by the page's own policy and by WebKit rules. The page
        // still shows if the rules don't compile.
        let page = Self.locked(html)
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "TeamsWatcherEmailBlockRemote2",
                                                               encodedContentRuleList: Self.blockRemote) { list, error in
            DispatchQueue.main.async {
                view.configuration.userContentController.removeAllContentRuleLists()
                if let list {
                    view.configuration.userContentController.add(list)
                } else {
                    log("Email reader: couldn't compile the remote-content rules: \(error?.localizedDescription ?? "?")")
                }
                guard context.coordinator.html == html else { return }
                view.loadHTMLString(page, baseURL: nil)
            }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var html = ""

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
