import AppKit
import SwiftUI
import AVFoundation

// The menu bar, shown while one of TeamsWatcher's windows is open. macOS also looks here for ⌘C, ⌘V
// and the other standard shortcuts: without a main menu they do nothing in text fields and lists.

private let projectPage = "https://github.com/pbarcio/homebrew-teamswatcher"

func makeMainMenu() -> NSMenu {
    let main = NSMenu()

    @discardableResult
    func menu(_ title: String, _ build: (NSMenu) -> Void) -> NSMenu {
        let menu = NSMenu(title: title)
        build(menu)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
        return menu
    }

    menu("TeamsWatcher") { m in
        m.add("About TeamsWatcher", #selector(AppDelegate.showAbout))
        m.add("Check for Updates…", #selector(AppDelegate.checkForUpdatesNow))
        m.addItem(.separator())
        m.add("Settings…", #selector(AppDelegate.openSettings), ",")
        m.addItem(.separator())
        let services = NSMenu(title: "Services")
        m.add("Services", nil).submenu = services
        NSApp.servicesMenu = services
        m.addItem(.separator())
        m.add("Hide TeamsWatcher", #selector(NSApplication.hide(_:)), "h")
        m.add("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        m.add("Show All", #selector(NSApplication.unhideAllApplications(_:)))
        m.addItem(.separator())
        m.add("Quit TeamsWatcher", #selector(AppDelegate.quit), "q")
    }

    menu("File") { m in
        // The same shortcuts as in the menu bar icon's menu.
        m.add("Start Recording", #selector(AppDelegate.manualStart), "r")
        m.add("Start In-Person Meeting", #selector(AppDelegate.recordRoom), "r", [.command, .shift])
        m.add("Record Voice Memo", #selector(AppDelegate.recordMemo), "r", [.command, .option])
        m.add("Stop Recording", #selector(AppDelegate.manualStop))  // no shortcut: a slip would end the recording
        m.addItem(.separator())
        m.add("Import Recording…", #selector(AppDelegate.importRecording), "i")
        m.add("Import Voice Memo…", #selector(AppDelegate.importVoiceMemo))
        m.addItem(.separator())
        m.add("Copy Summary", #selector(AppDelegate.copyMeeting), "c", [.command, .shift])
        m.add("Export as PDF…", #selector(AppDelegate.exportMeetingPDF), "e", [.command, .shift])
        m.add("Print…", #selector(AppDelegate.printMeeting), "p")
        m.add("Show Meeting in Finder", #selector(AppDelegate.showMeetingInFinder))
        m.addItem(.separator())
        m.add("Close Window", #selector(NSWindow.performClose(_:)), "w")
    }

    menu("Edit") { m in
        m.add("Undo", Selector(("undo:")), "z")
        m.add("Redo", Selector(("redo:")), "z", [.command, .shift])
        m.addItem(.separator())
        m.add("Cut", #selector(NSText.cut(_:)), "x")
        m.add("Copy", #selector(NSText.copy(_:)), "c")
        m.add("Paste", #selector(NSText.paste(_:)), "v")
        m.add("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
        m.add("Delete", #selector(NSText.delete(_:)))
        m.add("Select All", #selector(NSText.selectAll(_:)), "a")
        m.addItem(.separator())
        m.add("Find in Transcript", #selector(AppDelegate.findInTranscript), "f")
        m.add("Search Meetings", #selector(AppDelegate.searchMeetings), "f", [.command, .option])
    }

    menu("View") { m in
        for (index, tab) in LibraryModel.Tab.allCases.enumerated() {
            m.add(tab.rawValue, #selector(AppDelegate.showMeetingTab(_:)), String(index + 1)).tag = index
        }
        m.addItem(.separator())
        m.add("Bigger Text", #selector(AppDelegate.biggerText), "+")
        // ⌘= too, the same key without Shift on most keyboards.
        let equals = m.add("Bigger Text", #selector(AppDelegate.biggerText), "=")
        equals.isHidden = true
        equals.allowsKeyEquivalentWhenHidden = true
        m.add("Smaller Text", #selector(AppDelegate.smallerText), "-")
        m.add("Actual Size", #selector(AppDelegate.actualSizeText), "0")
        m.addItem(.separator())
        m.add("Reload Meetings", #selector(AppDelegate.reloadMeetings))
        m.add("Show or Hide Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])
        m.add("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
    }

    menu("Go") { m in
        for (index, page) in AppDelegate.pages.enumerated() {
            m.add(page.title, #selector(AppDelegate.goToPage(_:)), page.key, [.command, .shift]).tag = index
        }
        m.addItem(.separator())
        m.add("Previous Meeting", #selector(AppDelegate.previousMeeting), "[")
        m.add("Next Meeting", #selector(AppDelegate.nextMeeting), "]")
    }

    NSApp.windowsMenu = menu("Window") { m in
        m.add("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        m.add("Zoom", #selector(NSWindow.performZoom(_:)))
        m.addItem(.separator())
        m.add("TeamsWatcher", #selector(AppDelegate.openLibrary), "o")
        m.addItem(.separator())
        m.add("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
    }

    NSApp.helpMenu = menu("Help") { m in
        m.add("TeamsWatcher Help", #selector(AppDelegate.openHelp), "?")
        m.add("Welcome Tour", #selector(AppDelegate.showTour))
        m.add("What's New", #selector(AppDelegate.openReleaseNotes))
        m.addItem(.separator())
        m.add("AI Tools and Commands", #selector(AppDelegate.showReference))
        m.add("Report a Problem…", #selector(AppDelegate.reportProblem))
        m.add("Copy Support Details", #selector(AppDelegate.copySupportDetails))
        m.add("Show Logs", #selector(AppDelegate.openLogs))
    }
    return main
}

private extension NSMenu {
    @discardableResult
    func add(_ title: String, _ action: Selector?, _ key: String = "",
             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        return item
    }
}

extension AppDelegate: NSMenuItemValidation {
    static let pages: [(title: String, id: String, key: String)] = [
        ("Home", LibraryModel.homeID, "h"),
        ("Inbox", LibraryModel.reviewID, "i"),
        ("Ask", LibraryModel.askAllID, "a"),
        ("I Owe", LibraryModel.actionsID, "t"),
        ("Waiting On", LibraryModel.waitingID, "w"),
        ("People", LibraryModel.peopleID, "p"),
        ("Project Status", LibraryModel.projectID, "j"),
    ]

    /// The meeting on screen, when the main window is the one in front.
    private var shownMeeting: MeetingItem? {
        guard let window = libraryWindow, window.isKeyWindow else { return nil }
        return libraryModel?.selectedMeeting
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(manualStart), #selector(recordRoom), #selector(recordMemo):
            return current == nil
        case #selector(manualStop):
            return current != nil
        case #selector(importRecording), #selector(importVoiceMemo):
            return libraryModel?.busyMessage == nil
        case #selector(showMeetingInFinder), #selector(findInTranscript):
            return shownMeeting != nil
        case #selector(copyMeeting), #selector(exportMeetingPDF), #selector(printMeeting):
            return shownMeeting?.hasSummary == true
        case #selector(showMeetingTab(_:)):
            let tabs = LibraryModel.Tab.allCases
            item.state = shownMeeting != nil && tabs.indices.contains(item.tag) && libraryModel?.tab == tabs[item.tag] ? .on : .off
            return shownMeeting != nil
        case #selector(previousMeeting), #selector(nextMeeting), #selector(reloadMeetings):
            return libraryWindow?.isKeyWindow == true
        case #selector(goToPage(_:)):
            let id = libraryWindow?.isVisible == true ? libraryModel?.selection : nil
            item.state = Self.pages.indices.contains(item.tag) && Self.pages[item.tag].id == id ? .on : .off
            return true
        default:
            return true
        }
    }

    @objc func showAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .version: "",  // the build number, which is the same as the version
            .credits: NSAttributedString(
                string: "Records, transcribes and summarizes your calls.\nEverything stays on this Mac.",
                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
                             .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }()]),
        ])
    }

    @objc func importVoiceMemo() {
        openLibrary()
        libraryModel?.chooseFilesToImport(memo: true)
    }

    @objc func showMeetingInFinder() {
        guard let meeting = shownMeeting else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: meeting.id)])
    }

    private func withMeeting(_ use: (MeetingItem, String?, [ActionEntry], [ChapterItem]) -> Void) {
        guard let meeting = shownMeeting, let model = libraryModel else { return }
        let summary = MeetingFiles.summary(meeting.folder).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        use(meeting, summary, model.actions(of: meeting.id), MeetingFiles.chapters(meeting.folder))
    }

    @objc func copyMeeting() {
        withMeeting { MeetingExport.copy(meeting: $0, summary: $1, actions: $2, chapters: $3) }
    }

    @objc func exportMeetingPDF() {
        withMeeting { MeetingExport.save(.pdf, meeting: $0, summary: $1, actions: $2, chapters: $3) }
    }

    @objc func printMeeting() {
        withMeeting { MeetingExport.printOut(meeting: $0, summary: $1, actions: $2, chapters: $3) }
    }

    @objc func findInTranscript() {
        guard let model = libraryModel, shownMeeting != nil else { return }
        let wasTranscript = model.tab == .transcript
        model.tab = .transcript
        DispatchQueue.main.asyncAfter(deadline: .now() + (wasTranscript ? 0 : 0.2)) {
            NotificationCenter.default.post(name: .twShowFind, object: nil)
        }
    }

    @objc func searchMeetings() {
        openLibrary()
        guard let window = libraryWindow, let frame = window.contentView?.superview else { return }
        func field(in view: NSView) -> NSSearchField? {
            if let found = view as? NSSearchField, !found.isHiddenOrHasHiddenAncestor { return found }
            for child in view.subviews { if let found = field(in: child) { return found } }
            return nil
        }
        if let search = field(in: frame) { window.makeFirstResponder(search) }
    }

    @objc func showMeetingTab(_ sender: NSMenuItem) {
        let tabs = LibraryModel.Tab.allCases
        if shownMeeting != nil, tabs.indices.contains(sender.tag) { libraryModel?.tab = tabs[sender.tag] }
    }

    @objc func goToPage(_ sender: NSMenuItem) {
        guard Self.pages.indices.contains(sender.tag) else { return }
        openLibrary()
        libraryModel?.selection = Self.pages[sender.tag].id
    }

    @objc func previousMeeting() { libraryModel?.selectAdjacent(-1) }
    @objc func nextMeeting() { libraryModel?.selectAdjacent(1) }
    @objc func reloadMeetings() { libraryModel?.reload() }

    @objc func openHelp() { NSWorkspace.shared.open(URL(string: projectPage + "#readme")!) }
    @objc func openReleaseNotes() { NSWorkspace.shared.open(URL(string: projectPage + "/releases")!) }
    @objc func showTour() { NotificationCenter.default.post(name: .twShowWelcome, object: nil) }

    /// Versions and permissions, for asking for help. Nothing about your meetings.
    func supportDetails() -> [String] {
        let info = Bundle.main.infoDictionary ?? [:]
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var chip = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &chip, &size, nil, 0)
        let free = (try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let mic: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = "allowed"
        case .denied, .restricted: mic = "not allowed"
        default: mic = "not asked yet"
        }
        let file = SummaryModelOption.configured?.file
        return [
            "TeamsWatcher \(info["CFBundleShortVersionString"] as? String ?? "?") (\(InstallInfo.load().mode))",
            "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "\(String(cString: chip)), \(ProcessInfo.processInfo.physicalMemory >> 30) GB memory, \(free / 1_000_000_000) GB free",
            "Microphone: \(mic)",
            "Screen & System Audio Recording: \(CGPreflightScreenCaptureAccess() ? "allowed" : "not allowed")",
            "Transcription tool: \(FileManager.default.isExecutableFile(atPath: config.ownscribeCommand) ? "found" : "missing")",
            "Transcription model: \(SetupModelFile.forThisMac.first?.ready == true ? "downloaded" : "not downloaded")",
            "Summary model: \(file.map { $0.id.components(separatedBy: "--").last ?? "" } ?? "your own")"
                + (file.map { $0.ready ? "" : ", not downloaded" } ?? ""),
        ]
    }

    @objc func reportProblem() {
        let window = reportWindow ?? {
            let w = NSWindow(contentViewController: NSHostingController(rootView: ReportView(model: reportModel).themed()))
            w.title = "Report a Problem"
            w.styleMask = [.titled, .closable, .resizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 620, height: 640))
            w.center()
            return w
        }()
        reportWindow = window
        reportModel.collect(supportDetails())
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    @objc func showReference() { reference.show(config.ownscribeCommand) }

    @objc func copySupportDetails() {
        let lines = supportDetails()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        showAlert("Support details copied", lines.joined(separator: "\n") + "\n\nPaste them into a message when you ask for help.")
    }
}
