// The welcome tour: five short pages shown once, the first time TeamsWatcher starts after
// installing (and again from Settings › About › Show Welcome Tour).

import AppKit
import SwiftUI

extension Notification.Name {
    static let twShowWelcome = Notification.Name("twShowWelcome")
}

struct WelcomePage: Identifiable {
    let id: Int
    let symbol: String
    let tint: Color
    let title: String
    let body: String
    let points: [(String, String)]  // keys or symbol, text
}

let welcomePages: [WelcomePage] = [
    WelcomePage(id: 0, symbol: "mic.fill", tint: .red, title: "Calls are recorded on their own",
                body: "When Teams, Zoom or Webex starts using the microphone, TeamsWatcher records the call. When it "
                    + "ends, it's transcribed and summarized on this Mac. Nothing leaves it.",
                points: [("waveform", "The menu bar icon turns red and moves while recording"),
                         ("bookmark", "⌃⌥B marks a moment to come back to"),
                         ("captions.bubble", "Live Captions show what's said as it's said")]),
    WelcomePage(id: 1, symbol: "sun.max.fill", tint: .orange, title: "Start the day on Today",
                body: "Open the meetings window from the menu bar. Today shows what you recorded, what you promised "
                    + "people and what's overdue.",
                points: [("tray", "Inbox: everything new to sort, one key each"),
                         ("checklist", "Action Items, by meeting, person or due date"),
                         ("folder", "Project Status, and a weekly update email for the client")]),
    WelcomePage(id: 2, symbol: "keyboard", tint: .blue, title: "Shortcuts that work in any app",
                body: "You don't need the window open for these.",
                points: [("⌃⇧Space", "Search everything that was said. Try “@ana labels last week”"),
                         ("⌃⇧W", "Draft a reply to the selected email from your meetings"),
                         ("⌃⌥D", "Hold and speak to type anywhere; ⌃⌥⇧D also tidies it up")]),
    WelcomePage(id: 3, symbol: "person.2.fill", tint: .purple, title: "Voices get names",
                body: "Voices you've named before are recognised. New ones are named from the conversation (“Thanks, "
                    + "Mike”), and you can see why and undo it.",
                points: [("checkmark.seal", "Accept All takes every suggestion at once"),
                         ("text.book.closed", "Settings › Spell These Correctly helps with names and jargon"),
                         ("arrow.triangle.merge", "A call split in two can be joined back together")]),
    WelcomePage(id: 4, symbol: "sparkles", tint: .teal, title: "Ask your meetings",
                body: "Ask answers questions about your calls, emails and to-dos, with links to the source. Claude Code and Claude "
                    + "for Mac can read them too, once you connect them in Settings › About.",
                points: [("sparkle.magnifyingglass", "“What did we decide about the cutover?”"),
                         ("calendar", "A weekly digest every Friday"),
                         ("lock", "Everything stays in your recordings folder")]),
]

struct WelcomeView: View {
    var close: () -> Void
    var openLibrary: () -> Void
    @State private var page = 0

    var body: some View {
        let p = welcomePages[page]
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                ZStack {
                    Circle().fill(p.tint.opacity(0.15)).frame(width: 84, height: 84)
                    Image(systemName: p.symbol).font(.system(size: 36, weight: .semibold)).foregroundColor(p.tint)
                }
                .padding(.top, 30)
                Text(p.title).font(.ui(.title2).bold()).multilineTextAlignment(.center)
                Text(p.body)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(p.points.enumerated()), id: \.offset) { _, point in
                        HStack(spacing: 12) {
                            if point.0.unicodeScalars.first.map({ "⌃⌥⇧⌘".unicodeScalars.contains($0) }) ?? false {
                                Text(point.0)
                                    .font(.system(.callout, design: .rounded).weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
                                    .frame(width: 84, alignment: .leading)
                            } else {
                                Image(systemName: point.0).foregroundColor(p.tint).frame(width: 24)
                            }
                            Text(point.1).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 460, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
                .padding(.top, 6)
            }
            .padding(.horizontal, 30)
            .id(page)
            .transition(.opacity)
            Spacer(minLength: 16)
            HStack {
                Button("Skip") { close() }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)
                    .opacity(page == welcomePages.count - 1 ? 0 : 1)
                Spacer()
                HStack(spacing: 7) {
                    ForEach(welcomePages) { q in
                        Circle()
                            .fill(q.id == page ? Theme.accent : Color.primary.opacity(0.2))
                            .frame(width: 7, height: 7)
                            .onTapGesture { withAnimation { page = q.id } }
                    }
                }
                Spacer()
                if page > 0 {
                    Button("Back") { withAnimation { page -= 1 } }
                }
                if page < welcomePages.count - 1 {
                    Button("Next") { withAnimation { page += 1 } }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Open Meetings") {
                        close()
                        openLibrary()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(18)
        }
        .frame(width: 560, height: 520)
    }
}

final class WelcomeController {
    private var window: NSWindow?
    static let seenKey = "welcomeSeen"

    /// Shows the tour if it hasn't been seen.
    func showOnce(openLibrary: @escaping () -> Void) {
        guard !UserDefaults.standard.bool(forKey: Self.seenKey) else { return }
        show(openLibrary: openLibrary)
    }

    func show(openLibrary: @escaping () -> Void) {
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WelcomeView(close: { [weak self] in
            self?.window?.close()
        }, openLibrary: openLibrary).themed())
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
