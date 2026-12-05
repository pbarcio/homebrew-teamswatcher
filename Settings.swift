// TeamsWatcher Settings window (SwiftUI).
//
// TeamsWatcher's own settings are edited in memory and saved to its JSON config.
// Transcription settings live in ownscribe's config.toml; they're read with
// `ownscribe settings show` and saved with `ownscribe settings set`, which change only
// the affected lines and keep the file's comments.

import AppKit
import SwiftUI

// MARK: - Model

struct EditableApp: Identifiable {
    let id = UUID()
    var app: MeetingApp
    let isBuiltIn: Bool
}

enum CopyMode: String, CaseIterable, Identifiable {
    case none, oneDrive, folder
    var id: String { rawValue }
}

struct WhisperModelOption: Identifiable {
    let tag: String
    let label: String
    var id: String { tag }
}

let knownWhisperModels: [WhisperModelOption] = [
    WhisperModelOption(tag: "large-v3-turbo", label: "Large v3 Turbo (recommended)"),
    WhisperModelOption(tag: "large-v3", label: "Large v3 (most accurate, slower)"),
    WhisperModelOption(tag: "medium", label: "Medium (lighter)"),
    WhisperModelOption(tag: "small", label: "Small (fastest, least accurate)"),
]

final class SettingsModel: ObservableObject {
    // TeamsWatcher (config.json)
    @Published var saveRecording = false
    @Published var createSummary = true
    @Published var notifications = true
    @Published var captureAppAudioOnly = true
    @Published var useWindowTitles = true
    @Published var bookmarkShortcut = true
    @Published var liveCaptions = false
    @Published var liveLanguage = "en-US"
    @Published var liveTranslateTo = ""
    @Published var liveListenAllCall = true
    @Published var liveRecall = true
    @Published var quickAskShortcut = true
    @Published var briefAtCallStart = true
    @Published var weeklyDigest = true
    @Published var useCalendar = true
    @Published var meetingReminders = true
    @Published var projects: [ProjectRule] = []
    @Published var startDebounceSeconds = 10.0
    @Published var stopGraceSeconds = 30.0
    @Published var meetingApps: [EditableApp] = []
    @Published var newAppName = ""
    @Published var newAppBundleID = ""

    // Transcription (ownscribe config.toml)
    @Published var transcriptionLoaded = false
    @Published var transcriptionError: String?
    @Published var myName = ""
    @Published var myNamePlaceholder = "Your macOS name"
    @Published var theirLabel = "Them"
    @Published var splitThem = true
    @Published var rememberVoices = false
    /// Set by the app: confirms, then forgets every remembered voice.
    var forgetAllVoices: (() -> Void)?
    @Published var english = true
    @Published var spanish = false
    @Published var otherLanguages = ""
    @Published var translateToEnglish = true
    @Published var model = "large-v3-turbo"
    @Published var vocabulary = ""
    @Published var hotwords = ""
    @Published var outputDir = "~/ownscribe"
    @Published var writeNotes = true
    @Published var includeTranscript = true
    @Published var titlesFromTranscript = true
    @Published var actionItems = true
    @Published var chapters = true
    @Published var followupEmail = true
    /// "" picks the summary style from the meeting's name.
    @Published var summaryTemplate = ""
    @Published var copyMode: CopyMode = .none
    @Published var copyFolder = ""

    // Window state
    @Published var saving = false
    @Published var saveError: String?

    /// Values as loaded, so only real changes are written back.
    private var loadedTranscription: [String: Any] = [:]

    func load(from config: Config) {
        saveRecording = config.saveRecording
        createSummary = config.createSummary
        notifications = config.notifications
        captureAppAudioOnly = config.captureAppAudioOnly
        useWindowTitles = config.useWindowTitles
        bookmarkShortcut = config.bookmarkShortcut
        liveCaptions = config.liveCaptions
        liveLanguage = config.liveLanguage
        liveTranslateTo = config.liveTranslateTo
        liveListenAllCall = config.liveListenAllCall
        liveRecall = config.liveRecall
        quickAskShortcut = config.quickAskShortcut
        briefAtCallStart = config.briefAtCallStart
        weeklyDigest = config.weeklyDigest
        useCalendar = config.useCalendar
        meetingReminders = config.meetingReminders
        projects = ProjectsFile.load()
        startDebounceSeconds = config.startDebounceSeconds
        stopGraceSeconds = config.stopGraceSeconds
        let builtInNames = Set(MeetingApp.defaults.map { $0.name })
        meetingApps = config.meetingApps.map { EditableApp(app: $0, isBuiltIn: builtInNames.contains($0.name)) }
    }

    /// Fills the transcription fields from `ownscribe settings show` output.
    func loadTranscription(_ values: [String: Any]) {
        loadedTranscription = values
        myName = values["speakers.me"] as? String ?? ""
        if let fallback = values["speakers.default_me"] as? String, !fallback.isEmpty {
            myNamePlaceholder = fallback
        }
        theirLabel = values["speakers.them"] as? String ?? "Them"
        splitThem = values["speakers.split_them"] as? Bool ?? true
        rememberVoices = values["speakers.remember_voices"] as? Bool ?? false

        var languages = values["transcription.languages"] as? [String] ?? []
        if languages.isEmpty, let single = values["transcription.language"] as? String, !single.isEmpty {
            languages = [single]
        }
        english = languages.isEmpty || languages.contains("en")
        spanish = languages.contains("es")
        otherLanguages = languages.filter { $0 != "en" && $0 != "es" }.joined(separator: ", ")
        translateToEnglish = (values["transcription.translate_to"] as? String ?? "en") == "en"

        model = values["transcription.model"] as? String ?? "large-v3-turbo"
        vocabulary = values["transcription.initial_prompt"] as? String ?? ""
        hotwords = values["transcription.hotwords"] as? String ?? ""
        outputDir = values["output.dir"] as? String ?? "~/ownscribe"
        writeNotes = values["export.notes"] as? Bool ?? true
        includeTranscript = values["export.include_transcript"] as? Bool ?? true
        titlesFromTranscript = values["export.titles_from_transcript"] as? Bool ?? true
        actionItems = values["export.action_items"] as? Bool ?? true
        chapters = values["export.chapters"] as? Bool ?? true
        followupEmail = values["export.followup_email"] as? Bool ?? true
        let template = values["summarization.template"] as? String ?? ""
        summaryTemplate = template == "auto" ? "" : template

        let copyTo = (values["export.copy_to"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        switch copyTo.lowercased() {
        case "": copyMode = .none
        case "auto": copyMode = .oneDrive
        default:
            copyMode = .folder
            copyFolder = copyTo
        }
        transcriptionLoaded = true
        transcriptionError = nil
    }

    var languagesFooter: String {
        if languageCodes.count > 1 {
            return "People can switch languages at any point; each stretch of speech is transcribed in its own language."
        }
        return "Everything is transcribed as this one language."
    }

    var canAddNewApp: Bool {
        !newAppName.trimmingCharacters(in: .whitespaces).isEmpty
            && !newAppBundleID.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func addNewApp() {
        guard canAddNewApp else { return }
        let app = MeetingApp(name: newAppName.trimmingCharacters(in: .whitespaces),
                             enabled: true,
                             bundlePrefixes: [newAppBundleID.trimmingCharacters(in: .whitespaces)],
                             pathMarkers: [])
        meetingApps.append(EditableApp(app: app, isBuiltIn: false))
        newAppName = ""
        newAppBundleID = ""
    }

    var languageCodes: [String] {
        var codes: [String] = []
        if english { codes.append("en") }
        if spanish { codes.append("es") }
        for part in otherLanguages.split(whereSeparator: { $0 == "," || $0 == " " }) {
            let code = part.trimmingCharacters(in: .whitespaces).lowercased()
            if !code.isEmpty && !codes.contains(code) { codes.append(code) }
        }
        return codes
    }

    /// Changed transcription settings as {"section.key": value}, or an error to show.
    func transcriptionChanges() -> Result<[String: Any], SettingsProblem> {
        guard transcriptionLoaded else { return .success([:]) }
        let codes = languageCodes
        if codes.isEmpty {
            return .failure(SettingsProblem("Choose at least one language."))
        }
        if let bad = codes.first(where: { !$0.allSatisfy({ $0.isLetter }) || !(2...3).contains($0.count) }) {
            return .failure(SettingsProblem("\"\(bad)\" isn't a language code. Use codes like pt or fr."))
        }
        let copyTo: String
        switch copyMode {
        case .none: copyTo = ""
        case .oneDrive: copyTo = "auto"
        case .folder:
            if copyFolder.trimmingCharacters(in: .whitespaces).isEmpty {
                return .failure(SettingsProblem("Choose a folder to copy notes to, or pick Nowhere."))
            }
            copyTo = copyFolder
        }
        if outputDir.trimmingCharacters(in: .whitespaces).isEmpty {
            return .failure(SettingsProblem("Choose a folder for recordings."))
        }

        let wanted: [String: Any] = [
            "speakers.me": myName.trimmingCharacters(in: .whitespaces),
            "speakers.them": theirLabel.trimmingCharacters(in: .whitespaces).isEmpty ? "Them" : theirLabel,
            "speakers.split_them": splitThem,
            "speakers.remember_voices": rememberVoices,
            "transcription.languages": codes,
            "transcription.translate_to": translateToEnglish ? "en" : "",
            // One language: fix it, so Whisper never guesses wrong. Several: detect per stretch.
            "transcription.language": codes.count == 1 ? codes[0] : "",
            "transcription.model": model,
            "transcription.initial_prompt": vocabulary,
            "transcription.hotwords": hotwords,
            "output.dir": outputDir,
            "export.notes": writeNotes,
            "export.include_transcript": includeTranscript,
            "export.copy_to": copyTo,
            "export.titles_from_transcript": titlesFromTranscript,
            "export.action_items": actionItems,
            "export.chapters": chapters,
            "export.followup_email": followupEmail,
            "summarization.template": summaryTemplate,
        ]
        var changes: [String: Any] = [:]
        for (key, value) in wanted {
            if let before = loadedTranscription[key] as? NSObject, before.isEqual(value) {
                continue
            }
            changes[key] = value
        }
        return .success(changes)
    }
}

struct SettingsProblem: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

// MARK: - Helpers

func chooseFolder(startingAt path: String) -> String? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Choose"
    panel.directoryURL = URL(fileURLWithPath: expand(path))
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    return (url.path as NSString).abbreviatingWithTildeInPath
}

struct FolderRow: View {
    let title: String
    @Binding var path: String

    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(path.isEmpty ? "Not set" : path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundColor(path.isEmpty ? Color.secondary : Color.primary)
                Button("Choose…") {
                    if let chosen = chooseFolder(startingAt: path.isEmpty ? "~" : path) {
                        path = chosen
                    }
                }
            }
        }
    }
}

// MARK: - Tabs

struct GeneralTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Write a summary", isOn: $model.createSummary)
                Picker("Summary style", selection: $model.summaryTemplate) {
                    Text("Automatic, from the meeting's name").tag("")
                    Divider()
                    ForEach(summaryTemplates, id: \.name) { Text($0.label).tag($0.name) }
                    if !model.summaryTemplate.isEmpty,
                       !summaryTemplates.contains(where: { $0.name == model.summaryTemplate }) {
                        Text(model.summaryTemplate).tag(model.summaryTemplate)
                    }
                }
                .disabled(!model.createSummary || !model.transcriptionLoaded)
                Toggle("List action items (who, what, by when)", isOn: $model.actionItems)
                    .disabled(!model.transcriptionLoaded)
                Toggle("Split the meeting into chapters", isOn: $model.chapters)
                    .disabled(!model.transcriptionLoaded)
                Toggle("Draft a follow-up email", isOn: $model.followupEmail)
                    .disabled(!model.createSummary || !model.transcriptionLoaded)
            } header: {
                Text("After each call")
            } footer: {
                Text("Written on this Mac by a local AI model (Qwen 3.6). The first call downloads it, about 21 GB; "
                     + "nothing leaves the Mac. Automatic style uses one-on-one, stand-up, client or project "
                     + "summaries when the meeting's name says so. The follow-up email is drafted from the summary, "
                     + "and never sent by itself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Save the recording (keep the audio)", isOn: $model.saveRecording)
            } footer: {
                Text("Needed to play back from the transcript and to save audio clips. "
                     + "When it's off, the audio is deleted once it's transcribed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Recording") {
                Toggle("Record only the meeting app's audio, plus your mic", isOn: $model.captureAppAudioOnly)
                Stepper(value: $model.startDebounceSeconds, in: 3...60, step: 1) {
                    LabeledContent("Start once the app has used the mic for",
                                   value: "\(Int(model.startDebounceSeconds)) seconds")
                }
                Stepper(value: $model.stopGraceSeconds, in: 10...300, step: 5) {
                    LabeledContent("Stop once the mic has been released for",
                                   value: "\(Int(model.stopGraceSeconds)) seconds")
                }
            }
            Section {
                Toggle("Name recordings after the meeting's window title", isOn: $model.useWindowTitles)
                Toggle("Bookmark shortcut: \(bookmarkShortcutLabel)", isOn: $model.bookmarkShortcut)
                Toggle("Show what happened last time in a meeting with the same name", isOn: $model.briefAtCallStart)
                if #available(macOS 26, *) {
                    Toggle("Show the caption strip when a recording starts", isOn: $model.liveCaptions)
                    Picker("Live captions language", selection: $model.liveLanguage) {
                        ForEach(liveLanguages, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    Picker("Translate live captions to", selection: $model.liveTranslateTo) {
                        Text("Don't translate").tag("")
                        ForEach(liveLanguages, id: \.id) { Text($0.name).tag(liveLanguageCode($0.id)) }
                    }
                    Toggle("Listen for questions for you all through the call", isOn: $model.liveListenAllCall)
                    Toggle("Show earlier meetings about what's being discussed", isOn: $model.liveRecall)
                }
            } header: {
                Text("During a call")
            } footer: {
                Text("Teams names its meeting window after the meeting, so notes get the real meeting name. "
                     + "The shortcut marks the moment as important; it works in any app while a call is recorded. "
                     + "Listening all through the call captions it on this Mac even when the live page is closed, "
                     + "so questions for you are pinned (with a notification) and you can catch up on time away. "
                     + "Last time's decisions, open questions and to-dos come from the previous meeting of that name.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section {
                Toggle("Use my calendar", isOn: $model.useCalendar)
                Toggle("Before a meeting I've had before, show what happened last time", isOn: $model.meetingReminders)
                    .disabled(!model.useCalendar)
            } header: {
                Text("Calendar")
            } footer: {
                Text("Reads the Calendar app on this Mac (add your work account in System Settings → Internet "
                     + "Accounts to include Outlook and Teams meetings). Recordings get the meeting's name when the "
                     + "window doesn't show it, the people invited are offered when you name voices, and the Today "
                     + "page lists today's meetings. Nothing leaves your Mac.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section {
                Toggle("Ask My Meetings shortcut: \(quickAskShortcutLabel)", isOn: $model.quickAskShortcut)
                Toggle("Weekly digest on Friday afternoon", isOn: $model.weeklyDigest)
            } header: {
                Text("Across meetings")
            } footer: {
                Text("The shortcut opens Ask My Meetings from any app. The digest sums up the week: meetings, "
                     + "decisions, open questions and action items. It's saved in the Digests folder next to your "
                     + "meetings, with highlights from the local model when summaries are on.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section("Notifications") {
                Toggle("Show notifications", isOn: $model.notifications)
            }
        }
        .formStyle(.grouped)
    }
}

struct AppsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                ForEach($model.meetingApps) { $entry in
                    HStack {
                        Toggle(isOn: $entry.app.enabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.app.name)
                                Text(entry.app.bundlePrefixes.joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !entry.isBuiltIn {
                            Button {
                                let id = entry.id
                                DispatchQueue.main.async { model.meetingApps.removeAll { $0.id == id } }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove \(entry.app.name)")
                        }
                    }
                }
            } header: {
                Text("Start recording when one of these apps uses the microphone")
            } footer: {
                Text("Browsers start a recording for any website that uses the mic, such as Google Meet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                TextField("Name", text: $model.newAppName, prompt: Text("e.g. GoTo Meeting"))
                TextField("Bundle ID", text: $model.newAppBundleID, prompt: Text("e.g. com.logmein.GoToMeeting"))
                Button("Add App") {
                    model.addNewApp()
                }
                .disabled(!model.canAddNewApp)
            } header: {
                Text("Add another app")
            } footer: {
                Text("Find an app's bundle ID in Terminal: osascript -e 'id of app \"AppName\"'")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }
}

struct TranscriptionTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        if let error = model.transcriptionError {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
                Text("Couldn't read the transcription settings.")
                Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.transcriptionLoaded {
            ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Form {
                Section("Speaker labels") {
                    TextField("Your name", text: $model.myName, prompt: Text(model.myNamePlaceholder))
                    TextField("Everyone else", text: $model.theirLabel, prompt: Text("Them"))
                }
                Section {
                    Toggle("Tell the other people apart by voice", isOn: $model.splitThem)
                    Toggle("Remember voices I name", isOn: $model.rememberVoices)
                        .disabled(!model.splitThem)
                    Button("Forget All Remembered Voices…") { model.forgetAllVoices?() }
                } header: {
                    Text("Other people on the call")
                } footer: {
                    Text("Voices are labeled Speaker 1, Speaker 2… and you can name them after the call "
                         + "(Name Speakers… in the menu). With Remember voices on, TeamsWatcher keeps a "
                         + "voiceprint of each person you name, only on this Mac, and labels them in later "
                         + "calls. Voiceprints are biometric data: tell people, and follow your company's rules.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Toggle("English", isOn: $model.english)
                    Toggle("Spanish", isOn: $model.spanish)
                    TextField("Other languages", text: $model.otherLanguages, prompt: Text("codes, e.g. pt, fr"))
                    Toggle("Add an English translation under lines in other languages", isOn: $model.translateToEnglish)
                } header: {
                    Text("Languages spoken in your calls")
                } footer: {
                    Text(model.languagesFooter)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Accuracy") {
                    Picker("Whisper model", selection: $model.model) {
                        ForEach(knownWhisperModels) { option in
                            Text(option.label).tag(option.tag)
                        }
                        if !knownWhisperModels.contains(where: { $0.tag == model.model }) {
                            Text(model.model).tag(model.model)
                        }
                    }
                }
                Section {
                    TextField("Vocabulary", text: $model.vocabulary, axis: .vertical)
                        .lineLimit(3...6)
                    TextField("Key terms", text: $model.hotwords, prompt: Text("comma-separated"))
                } header: {
                    Text("Vocabulary hints")
                } footer: {
                    Text("Names and terms to spell correctly, such as product, system and client names.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct NotesTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        if !model.transcriptionLoaded {
            ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Form {
                Section {
                    FolderRow(title: "Recordings folder", path: $model.outputDir)
                    Toggle("Title recordings from what was said", isOn: $model.titlesFromTranscript)
                } header: {
                    Text("Where recordings are saved")
                } footer: {
                    Text("Recordings are grouped by year and month, one folder each, like "
                         + "2026 › 2026-10 October › 2026-10-19 Mon 14.05 – Spec handoff, with Notes.md, "
                         + "Transcript.md and Summary.md inside. The title is the meeting's name from Teams; "
                         + "without one, the local model writes a title from what was said (once it's downloaded).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Notes file") {
                    Toggle("Write a notes file in each recording's folder", isOn: $model.writeNotes)
                    Toggle("Include the transcript in the notes file", isOn: $model.includeTranscript)
                        .disabled(!model.writeNotes)
                    Picker("Also copy notes to", selection: $model.copyMode) {
                        Text("Nowhere").tag(CopyMode.none)
                        Text("Work OneDrive › Meeting Notes").tag(CopyMode.oneDrive)
                        Text("A folder…").tag(CopyMode.folder)
                    }
                    .disabled(!model.writeNotes)
                    if model.copyMode == .folder {
                        FolderRow(title: "Copy to", path: $model.copyFolder)
                    }
                    if model.copyMode == .oneDrive {
                        Text("OneDrive syncs these notes to your company's cloud storage.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct AdvancedTab: View {
    var openTeamsWatcherFile: () -> Void
    var openTranscriptionFile: () -> Void
    var reload: () -> Void
    @State private var showFiles = false

    var body: some View {
        Form {
            Section {
                Button("Open Logs") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: logDirectory, isDirectory: true))
                }
            } header: {
                Text("Troubleshooting")
            } footer: {
                Text("Every setting is in this window; you don't need to edit any files. "
                     + "If something goes wrong, the logs show what happened.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("Settings files", isExpanded: $showFiles) {
                    Button("Open TeamsWatcher settings file", action: openTeamsWatcherFile)
                    Button("Open transcription settings file", action: openTranscriptionFile)
                    Button("Reload settings files", action: reload)
                    Text("Only for support. After editing a file by hand, choose Reload.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Window content

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    var onSave: () -> Void
    var onCancel: () -> Void
    var openTeamsWatcherFile: () -> Void
    var openTranscriptionFile: () -> Void
    var reload: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TabView {
                GeneralTab(model: model).tabItem { Text("General") }
                AppsTab(model: model).tabItem { Text("Meeting Apps") }
                ProjectsTab(model: model).tabItem { Text("Projects") }
                TranscriptionTab(model: model).tabItem { Text("Transcription") }
                NotesTab(model: model).tabItem { Text("Notes") }
                AdvancedTab(openTeamsWatcherFile: openTeamsWatcherFile,
                            openTranscriptionFile: openTranscriptionFile,
                            reload: reload)
                    .tabItem { Text("Troubleshooting") }
            }
            .padding([.top, .horizontal])

            HStack {
                if let error = model.saveError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                        .lineLimit(3)
                }
                Spacer()
                if model.saving { ProgressView().controlSize(.small) }
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: onSave)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.saving)
            }
            .padding()
        }
        .frame(width: 640, height: 640)
    }
}

struct ProjectsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                if model.projects.isEmpty {
                    Text("No projects yet.").foregroundColor(.secondary)
                }
                ForEach($model.projects) { $rule in
                    HStack(alignment: .firstTextBaseline) {
                        TextField("Name", text: $rule.name, prompt: Text("Project or client"))
                            .frame(width: 170)
                        TextField("Words in the meeting's name", text: $rule.keywords,
                                  prompt: Text("e.g. northwind, cutover"))
                        Button {
                            model.projects.removeAll { $0.id == rule.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove this project (its meetings keep their files)")
                    }
                }
                Button("Add Project") { model.projects.append(ProjectRule(name: "", keywords: "")) }
            } header: {
                Text("Projects")
            } footer: {
                Text("A meeting goes under the first project whose words appear in its name (with no words, the "
                     + "project's own name). You can also choose a project on a meeting's page; later meetings "
                     + "with the same name follow it. The sidebar, Decisions, People, Topics and Ask can then show "
                     + "just one project.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
