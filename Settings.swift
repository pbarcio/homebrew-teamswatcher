// The Settings page of the TeamsWatcher window (SwiftUI).
//
// TeamsWatcher's own settings are edited in memory and saved to its JSON config.
// Transcription settings live in ownscribe's config.toml; they're read with
// `ownscribe settings show` and saved with `ownscribe settings set`, which change only
// the affected lines and keep the file's comments.

import AppKit
import ServiceManagement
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

/// A model that writes summaries, action items and answers.
struct SummaryModelOption: Identifiable {
    let id: String  // as in config.toml
    let folder: String  // in Hugging Face's cache
    let name: String
    let detail: String
    let bytes: Int64
    let context: Int
    let memory: UInt64  // the least a Mac needs, in GB

    var fits: Bool { ProcessInfo.processInfo.physicalMemory >> 30 >= memory }

    static let large = SummaryModelOption(
        id: "hf:bartowski/Qwen_Qwen3.6-35B-A3B-GGUF/Qwen_Qwen3.6-35B-A3B-Q4_K_M.gguf",
        folder: "models--bartowski--Qwen_Qwen3.6-35B-A3B-GGUF",
        name: "Qwen 3.6 35B", detail: "best, 21 GB", bytes: 21_000_000_000, context: 32768, memory: 32)
    static let small = SummaryModelOption(
        id: "hf:bartowski/Meta-Llama-3.1-8B-Instruct-GGUF/Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf",
        folder: "models--bartowski--Meta-Llama-3.1-8B-Instruct-GGUF",
        name: "Llama 3.1 8B", detail: "lighter, 5 GB", bytes: 4_920_000_000, context: 16384, memory: 8)
    static let all = [large, small]
    static var recommended: SummaryModelOption { large.fits ? large : small }

    /// The one in config.toml, or nil when it's one that isn't listed here.
    static var configured: SummaryModelOption? {
        guard let text = try? String(contentsOfFile: expand("~/.config/ownscribe/config.toml"), encoding: .utf8) else {
            return recommended
        }
        var section = ""
        for line in text.components(separatedBy: .newlines) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { section = line }
            guard section.hasPrefix("[summarization]"), line.hasPrefix("model") else { continue }
            return all.first { line.contains("\"\($0.id)\"") }
        }
        return recommended
    }

    var file: SetupModelFile {
        SetupModelFile(id: folder, title: "Summaries", bytes: bytes, warmup: ["warmup", "--summary-model"])
    }
}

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
    @Published var quickSearchShortcut = true
    @Published var draftShortcut = true
    @Published var quickAddShortcut = true
    @Published var dictationShortcut = true
    @Published var briefAtCallStart = true
    @Published var weeklyDigest = true
    @Published var mailSync = false
    /// Only emails sent in the last this many days; 0 = all of them.
    @Published var mailDays = 30
    @Published var useCalendar = false
    @Published var meetingReminders = true
    @Published var appearance = "light"
    @Published var dockIcon = "whileOpen"
    @Published var menuBarTimer = false
    @Published var quietMenuIcon = false
    @Published var liveCaptionsDark = true
    @Published var hideFromSharing = true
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
    @Published var autoName = true
    /// Set by the app: confirms, then forgets every remembered voice.
    var forgetAllVoices: (() -> Void)?
    @Published var english = true
    @Published var spanish = false
    @Published var otherLanguages = ""
    @Published var translateToEnglish = true
    @Published var model = "large-v3-turbo"
    @Published var summaryModel = SummaryModelOption.recommended.id
    private var summaryContext = 0  // of a model that isn't listed here
    @Published var vocabulary = ""
    @Published var hotwords = ""
    @Published var outputDir = "~/ownscribe"
    @Published var writeNotes = true
    @Published var includeTranscript = true
    @Published var titlesFromTranscript = true
    @Published var skipShortCalls = true
    @Published var actionItems = true
    @Published var chapters = true
    @Published var followupEmail = true
    @Published var askByMeaning = true
    /// "" picks the summary style from the meeting's name.
    @Published var summaryTemplate = ""
    @Published var copyMode: CopyMode = .none
    @Published var copyFolder = ""

    // Page state
    @Published var saving = false
    @Published var saveError: String?
    @Published var justSaved = false

    /// Values as loaded, so only real changes are written back.
    private var loadedTranscription: [String: Any] = [:]
    /// What `wantedTranscription` was before anything was changed here.
    private var untouched: [String: Any]?
    private var loaded: Config?
    private var loadedProjects: [ProjectRule]?

    /// Shows *config*, keeping what was changed here and isn't saved yet.
    func load(from config: Config) {
        var shown = config
        apply(to: &shown)
        loaded = config
        show(shown)

        let now = ProjectsFile.load()
        projects = withProjectsAddedElsewhere(now)
        loadedProjects = now
    }

    private func show(_ config: Config) {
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
        quickSearchShortcut = config.quickSearchShortcut
        draftShortcut = config.draftShortcut
        quickAddShortcut = config.quickAddShortcut
        dictationShortcut = config.dictationShortcut
        briefAtCallStart = config.briefAtCallStart
        weeklyDigest = config.weeklyDigest
        mailSync = config.mailSync
        mailDays = config.mailDays
        useCalendar = config.useCalendar
        meetingReminders = config.meetingReminders
        appearance = config.appearance
        dockIcon = config.dockIcon
        menuBarTimer = config.menuBarTimer
        quietMenuIcon = config.quietMenuIcon
        liveCaptionsDark = config.liveCaptionsDark
        hideFromSharing = config.hideFromSharing
        startDebounceSeconds = config.startDebounceSeconds
        stopGraceSeconds = config.stopGraceSeconds
        let builtInNames = Set(MeetingApp.defaults.map { $0.name })
        meetingApps = config.meetingApps.map { EditableApp(app: $0, isBuiltIn: builtInNames.contains($0.name)) }
    }

    /// Puts what was changed here into *config*. The rest stays as it is there: the menu and the
    /// live captions window change some of these too.
    func apply(to config: inout Config) {
        guard let loaded else { return }
        func set<T: Equatable>(_ key: WritableKeyPath<Config, T>, _ mine: T) {
            if mine != loaded[keyPath: key] { config[keyPath: key] = mine }
        }
        set(\.saveRecording, saveRecording)
        set(\.createSummary, createSummary)
        set(\.notifications, notifications)
        set(\.captureAppAudioOnly, captureAppAudioOnly)
        set(\.useWindowTitles, useWindowTitles)
        set(\.bookmarkShortcut, bookmarkShortcut)
        set(\.liveCaptions, liveCaptions)
        set(\.liveLanguage, liveLanguage)
        set(\.liveTranslateTo, liveTranslateTo)
        set(\.liveListenAllCall, liveListenAllCall)
        set(\.liveRecall, liveRecall)
        set(\.quickAskShortcut, quickAskShortcut)
        set(\.quickSearchShortcut, quickSearchShortcut)
        set(\.draftShortcut, draftShortcut)
        set(\.quickAddShortcut, quickAddShortcut)
        set(\.dictationShortcut, dictationShortcut)
        set(\.briefAtCallStart, briefAtCallStart)
        set(\.weeklyDigest, weeklyDigest)
        set(\.mailSync, mailSync)
        set(\.mailDays, mailDays)
        set(\.useCalendar, useCalendar)
        set(\.meetingReminders, meetingReminders)
        set(\.appearance, appearance)
        set(\.dockIcon, dockIcon)
        set(\.menuBarTimer, menuBarTimer)
        set(\.quietMenuIcon, quietMenuIcon)
        set(\.liveCaptionsDark, liveCaptionsDark)
        set(\.hideFromSharing, hideFromSharing)
        set(\.startDebounceSeconds, startDebounceSeconds)
        set(\.stopGraceSeconds, stopGraceSeconds)
        set(\.meetingApps, meetingApps.map { $0.app })
    }

    /// Something here was changed and isn't saved.
    var edited: Bool {
        guard let loaded else { return false }
        var config = loaded
        apply(to: &config)
        return config != loaded || projectsEdited || !transcriptionEdits.isEmpty
    }

    /// Back to what's saved.
    func revert(to config: Config) {
        loaded = nil
        loadedProjects = nil
        untouched = nil
        load(from: config)
        if transcriptionLoaded { loadTranscription(loadedTranscription) }
        saveError = nil
        justSaved = false
    }

    private var projectsEdited: Bool {
        guard let loadedProjects else { return false }
        return projects.map { [$0.name, $0.keywords] } != loadedProjects.map { [$0.name, $0.keywords] }
    }

    /// The projects to show, given what's in the file *now*: what you changed here, plus any that
    /// were added on another page meanwhile.
    private func withProjectsAddedElsewhere(_ now: [ProjectRule]) -> [ProjectRule] {
        guard let loadedProjects, projectsEdited else { return now }
        let known = Set((loadedProjects + projects).map { $0.name })
        return projects + now.filter { !known.contains($0.name) }
    }

    func saveProjects() {
        guard projectsEdited else { return }
        ProjectsFile.save(withProjectsAddedElsewhere(ProjectsFile.load()))
        projects = ProjectsFile.load()
        loadedProjects = projects
    }

    /// Fills the transcription fields from `ownscribe settings show` output, keeping what was
    /// changed here and isn't saved yet.
    func loadTranscription(_ values: [String: Any]) {
        let edits = transcriptionEdits
        loadedTranscription = values
        showTranscription(values)
        untouched = wantedTranscription
        if !edits.isEmpty { showTranscription(values.merging(edits) { _, mine in mine }) }
        transcriptionLoaded = true
        transcriptionError = nil
    }

    /// These are saved now.
    func savedTranscription(_ changes: [String: Any]) {
        if let id = changes["summarization.model"] as? String {
            UserDefaults.standard.set(id, forKey: "summaryModelChosen")  // updates leave it alone
            if bundledOwnscribe != nil, let option = SummaryModelOption.all.first(where: { $0.id == id }), !option.file.ready {
                NotificationCenter.default.post(name: .twShowSetup, object: nil)  // to download it
            }
        }
        loadTranscription(loadedTranscription.merging(changes) { _, new in new })
    }

    private var transcriptionEdits: [String: Any] {
        guard let untouched else { return [:] }
        return wantedTranscription.filter { key, value in
            guard let before = untouched[key] as? NSObject else { return true }
            return !before.isEqual(value)
        }
    }

    private func showTranscription(_ values: [String: Any]) {
        myName = values["speakers.me"] as? String ?? ""
        if let fallback = values["speakers.default_me"] as? String, !fallback.isEmpty {
            myNamePlaceholder = fallback
        }
        theirLabel = values["speakers.them"] as? String ?? "Them"
        splitThem = values["speakers.split_them"] as? Bool ?? true
        rememberVoices = values["speakers.remember_voices"] as? Bool ?? false
        autoName = values["speakers.auto_name"] as? Bool ?? true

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
        skipShortCalls = values["output.skip_short_calls"] as? Bool ?? true
        actionItems = values["export.action_items"] as? Bool ?? true
        chapters = values["export.chapters"] as? Bool ?? true
        followupEmail = values["export.followup_email"] as? Bool ?? true
        askByMeaning = values["search.by_meaning"] as? Bool ?? true
        let template = values["summarization.template"] as? String ?? ""
        summaryTemplate = template == "auto" ? "" : template
        summaryModel = values["summarization.model"] as? String ?? SummaryModelOption.recommended.id
        summaryContext = values["summarization.context_size"] as? Int ?? 0

        let copyTo = (values["export.copy_to"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        switch copyTo.lowercased() {
        case "": copyMode = .none
        case "auto": copyMode = .oneDrive
        default:
            copyMode = .folder
            copyFolder = copyTo
        }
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
        if copyMode == .folder, copyFolder.trimmingCharacters(in: .whitespaces).isEmpty {
            return .failure(SettingsProblem("Choose a folder to copy notes to, or pick Nowhere."))
        }
        if outputDir.trimmingCharacters(in: .whitespaces).isEmpty {
            return .failure(SettingsProblem("Choose a folder for recordings."))
        }

        var changes: [String: Any] = [:]
        for (key, value) in wantedTranscription {
            if let before = loadedTranscription[key] as? NSObject, before.isEqual(value) {
                continue
            }
            changes[key] = value
        }
        return .success(changes)
    }

    /// The transcription settings as chosen here.
    private var wantedTranscription: [String: Any] {
        let codes = languageCodes
        let copyTo: String
        switch copyMode {
        case .none: copyTo = ""
        case .oneDrive: copyTo = "auto"
        case .folder: copyTo = copyFolder
        }
        return [
            "speakers.me": myName.trimmingCharacters(in: .whitespaces),
            "speakers.them": theirLabel.trimmingCharacters(in: .whitespaces).isEmpty ? "Them" : theirLabel,
            "speakers.split_them": splitThem,
            "speakers.remember_voices": rememberVoices,
            "speakers.auto_name": autoName,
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
            "output.skip_short_calls": skipShortCalls,
            "export.action_items": actionItems,
            "export.chapters": chapters,
            "export.followup_email": followupEmail,
            "search.by_meaning": askByMeaning,
            "summarization.template": summaryTemplate,
            "summarization.model": summaryModel,
            "summarization.context_size": SummaryModelOption.all.first { $0.id == summaryModel }?.context ?? summaryContext,
        ]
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
//
// Four tabs, as in the redesign: Recording, People & Language, Notes, About.

func footnote(_ text: String) -> some View {
    Text(text).font(.ui(.caption)).foregroundStyle(.secondary)
}

/// "The last 30 days"; 0 is every email Mail has.
private func mailDaysLabel(_ days: Int) -> String {
    switch days {
    case 0: return "Any time (can take days)"
    case 1: return "The last day"
    case 365: return "The last year"
    default: return "The last \(days) days"
    }
}

struct RecordingTab: View {
    /// YYYY-MM-DD; "" = off. Open items from meetings and emails before it are set aside.
    @AppStorage("freshStart") private var freshStart = ""
    @ObservedObject var model: SettingsModel
    @State private var showMore = false

    /// The usual limits, plus one typed into the config file.
    private var mailDayChoices: [Int] {
        let usual = [3, 7, 14, 30, 60, 90, 180, 365]
        return Set(usual + [model.mailDays]).filter { $0 > 0 }.sorted() + [0]
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.createSummary) {
                    Text("Create summary")
                    Text("Key points, decisions and action items, written on this Mac.")
                }
                if model.createSummary {
                    Picker("Summary style", selection: $model.summaryTemplate) {
                        Text("Automatic, from the meeting's name").tag("")
                        Divider()
                        ForEach(summaryTemplates, id: \.name) { Text($0.label).tag($0.name) }
                        if !model.summaryTemplate.isEmpty,
                           !summaryTemplates.contains(where: { $0.name == model.summaryTemplate }) {
                            Text(model.summaryTemplate).tag(model.summaryTemplate)
                        }
                    }
                    .disabled(!model.transcriptionLoaded)
                    Picker("Summary model", selection: $model.summaryModel) {
                        ForEach(SummaryModelOption.all) { option in
                            Text(option.fits ? "\(option.name) (\(option.detail))"
                                 : "\(option.name) (needs \(option.memory) GB of memory)")
                                .tag(option.id)
                                .selectionDisabled(!option.fits)
                        }
                        if !SummaryModelOption.all.contains(where: { $0.id == model.summaryModel }) {
                            Text(model.summaryModel.components(separatedBy: "/").last ?? "").tag(model.summaryModel)
                        }
                    }
                    .disabled(!model.transcriptionLoaded)
                    Toggle("List action items (who, what, by when)", isOn: $model.actionItems)
                        .disabled(!model.transcriptionLoaded)
                    Toggle("Split the meeting into chapters", isOn: $model.chapters)
                        .disabled(!model.transcriptionLoaded)
                    Toggle("Draft a follow-up email", isOn: $model.followupEmail)
                        .disabled(!model.transcriptionLoaded)
                }
                Toggle(isOn: $model.saveRecording) {
                    Text("Keep audio")
                    Text("Otherwise audio is deleted once it's transcribed.")
                }
            } header: {
                Text("For each call")
            } footer: {
                footnote("The summary model also lists action items, drafts emails and answers questions. One you haven't "
                         + "used yet is downloaded once. Nothing leaves the Mac. The follow-up email is a draft and is never sent by itself.")
            }

            Section {
                ForEach($model.meetingApps) { $entry in
                    HStack {
                        Toggle(isOn: $entry.app.enabled) {
                            Text(entry.app.name)
                            if entry.app.name == "Browsers" {
                                Text("Any website that uses the mic, such as Google Meet.")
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
                AddAppRow(model: model)
            } header: {
                Text("Record when these apps use the microphone")
            }

            Section {
                if #available(macOS 26, *) {
                    Toggle(isOn: $model.liveCaptions) {
                        Text("Show Live Captions when a recording starts")
                        Text("Captions, notes and questions about the call, on this Mac.")
                    }
                }
                Toggle(isOn: $model.hideFromSharing) {
                    Text("Hide TeamsWatcher when I share my screen")
                    Text("During a call. macOS also leaves it out of screenshots; turn this off to take one.")
                }
                Toggle(isOn: $model.bookmarkShortcut) {
                    LabeledContent("Bookmark shortcut", value: bookmarkShortcutLabel)
                }
                Toggle(isOn: $model.menuBarTimer) {
                    Text("Show the call's time in the menu bar")
                    Text("Off, the menu bar shows only the red icon. The menu bar appears when you share your whole screen.")
                }
                Toggle(isOn: $model.quietMenuIcon) {
                    Text("Keep the menu bar icon plain while recording")
                    Text("A quieter menu bar: the usual icon instead of the red, moving one. macOS still shows "
                         + "its own microphone indicator while the mic is in use.")
                }
                Toggle("Show a notification when a call is done", isOn: $model.notifications)
                DisclosureGroup("More: record only the app's audio, start and stop delays", isExpanded: $showMore) {
                    Toggle("Record only the meeting app's audio, plus your mic", isOn: $model.captureAppAudioOnly)
                    Stepper(value: $model.startDebounceSeconds, in: 3...60, step: 1) {
                        LabeledContent("Start once the app has used the mic for",
                                       value: "\(Int(model.startDebounceSeconds)) s")
                    }
                    Stepper(value: $model.stopGraceSeconds, in: 10...300, step: 5) {
                        LabeledContent("Stop once the mic has been released for",
                                       value: "\(Int(model.stopGraceSeconds)) s")
                    }
                    if #available(macOS 26, *) {
                        Toggle("Listen for questions for you all through the call", isOn: $model.liveListenAllCall)
                        Toggle("Show earlier meetings about what's being discussed", isOn: $model.liveRecall)
                    }
                }
            } header: {
                Text("During a call")
            } footer: {
                footnote("The caption language and translation are chosen in the Live Captions panel's options.")
            }

            Section {
                Toggle("Use my calendar", isOn: $model.useCalendar)
                Toggle("Ten minutes before a meeting, offer a one-page prep", isOn: $model.meetingReminders)
                    .disabled(!model.useCalendar)
                Toggle("Show what happened last time when a call starts", isOn: $model.briefAtCallStart)
                Toggle("Save the week across all meetings on Friday afternoon", isOn: $model.weeklyDigest)
            } header: {
                Text("Before and after calls")
            } footer: {
                footnote("Off by default. Reads Apple's Calendar app on this Mac (it asks for full calendar access) "
                         + "for meeting names, who was invited and the Today page. Outlook meetings only show there if "
                         + "your work account is added in System Settings › Internet Accounts. Nothing leaves your Mac.")
            }

            Section {
                Toggle("File new emails from Apple Mail under their projects", isOn: $model.mailSync)
                if model.mailSync {
                    Picker(selection: $model.mailDays) {
                        ForEach(mailDayChoices, id: \.self) { days in Text(mailDaysLabel(days)).tag(days) }
                    } label: {
                        Text("Only emails from")
                        Text("By when they were sent. Older ones in Mail are passed over.")
                    }
                    Button("Open Full Disk Access Settings") {
                        NSWorkspace.shared.open(URL(string:
                            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                }
            } header: {
                Text("Email")
            } footer: {
                footnote("Every 15 minutes (not during calls), new emails in Mail are filed when they continue a "
                         + "thread you've filed, have a project's keywords in the subject, or come from a company or "
                         + "people only ever filed under one project. Others are left alone. Reads Mail's copies on "
                         + "this Mac, so TeamsWatcher needs Full Disk Access (turn it on for TeamsWatcher there). "
                         + "Mail itself is never changed and nothing leaves your Mac.")
            }

            Section {
                Toggle("Set aside open items from before a date", isOn: Binding(
                    get: { !freshStart.isEmpty },
                    set: { on in
                        freshStart = on ? DigestModel.dayString(Date().addingTimeInterval(-14 * 86400)) : ""
                    }))
                if !freshStart.isEmpty {
                    DatePicker("Fresh start", selection: Binding(
                        get: { DigestModel.parseDay(freshStart) ?? Date() },
                        set: { freshStart = DigestModel.dayString($0) }), displayedComponents: .date)
                }
            } header: {
                Text("Keeping lists calm")
            } footer: {
                footnote("For old meetings you imported: open items from meetings and emails before this date move "
                         + "to I Owe › Before Fresh Start, out of Home, the counts and notifications. Nothing is "
                         + "closed or deleted; right-click one to bring it back. Separately, items you owe with no "
                         + "date and no change in 60 days move to Stale, and Snooze (right-click) hides one until a day "
                         + "you pick.")
            }

            Section {
                Toggle(isOn: $model.quickSearchShortcut) {
                    LabeledContent("Search my meetings", value: quickSearchShortcutLabel)
                    Text("Find where something was said, or type a command like “record”.")
                }
                Toggle(isOn: $model.quickAskShortcut) {
                    LabeledContent("Ask my meetings", value: quickAskShortcutLabel)
                }
                Toggle(isOn: $model.quickAddShortcut) {
                    LabeledContent("Add a commitment", value: quickAddShortcutLabel)
                    Text("Something you owe, or someone owes you. It shows up in I Owe or Waiting On.")
                }
                Toggle(isOn: $model.draftShortcut) {
                    LabeledContent("Draft a reply", value: draftShortcutLabel)
                    Text("Select a message in Outlook or Teams first. Also rewrites, shortens or fixes your own text.")
                }
                if #available(macOS 26, *) {
                    Toggle(isOn: $model.dictationShortcut) {
                        LabeledContent("Dictation", value: "hold " + dictationShortcutLabel)
                        Text("Hold, speak, let go: the words are typed where your cursor is. Tap once to keep listening. "
                             + "Hold \(polishShortcutLabel) instead to have it tidied up first (filler words, "
                             + "punctuation, paragraphs). Say “new line”, “new paragraph”, “comma” or “period” as you go.")
                    }
                }
                PastePermissionRow()
            } header: {
                Text("Shortcuts in any app")
            } footer: {
                footnote("Everything runs on this Mac: dictation uses macOS's on-device speech model, drafts use the "
                         + "local model. Nothing is sent anywhere.")
            }
        }
        .formStyle(.grouped)
    }
}

/// "Add App…" opens two fields: the app's name and its bundle ID.
struct AddAppRow: View {
    @ObservedObject var model: SettingsModel
    @State private var adding = false

    var body: some View {
        if adding {
            TextField("Name", text: $model.newAppName, prompt: Text("e.g. GoTo Meeting"))
            TextField("Bundle ID", text: $model.newAppBundleID, prompt: Text("e.g. com.logmein.GoToMeeting"))
            HStack {
                footnote("Find it in Terminal: osascript -e 'id of app \"AppName\"'").textSelection(.enabled)
                Spacer()
                Button("Cancel") { adding = false }
                Button("Add") {
                    model.addNewApp()
                    adding = false
                }
                .disabled(!model.canAddNewApp)
            }
        } else {
            HStack {
                Spacer()
                Button("Add App…") { adding = true }
            }
        }
    }
}

/// Shown while ownscribe's settings are read, or if they couldn't be.
struct TranscriptionGate<Content: View>: View {
    @ObservedObject var model: SettingsModel
    @ViewBuilder var content: () -> Content

    var body: some View {
        if let error = model.transcriptionError {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.ui(.largeTitle)).foregroundStyle(.secondary)
                Text("Couldn't read the transcription settings.")
                Text(error).font(.ui(.caption)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.transcriptionLoaded {
            ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content()
        }
    }
}

struct PeopleLanguageTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TranscriptionGate(model: model) {
            Form {
                Section("You") {
                    TextField("Your name", text: $model.myName, prompt: Text(model.myNamePlaceholder))
                }
                Section {
                    Toggle(isOn: $model.splitThem) {
                        Text("Tell voices apart")
                        Text("Labels them Speaker 1, Speaker 2… to name after the call.")
                    }
                    Toggle(isOn: $model.rememberVoices) {
                        Text("Remember voices I name")
                        Text("Keeps a voiceprint on this Mac and labels them next time.")
                    }
                    .disabled(!model.splitThem)
                    Toggle(isOn: $model.autoName) {
                        Text("Name voices from the conversation")
                        Text("When someone is called by name and answers, more than once (“hey Mike…”). "
                             + "Once only, it's a suggestion. You can undo it in Name Speakers.")
                    }
                    .disabled(!model.splitThem)
                    TextField("Label for everyone else", text: $model.theirLabel, prompt: Text("Them"))
                        .disabled(model.splitThem)
                    HStack {
                        Text("Remembered voices")
                        Spacer()
                        Button("Forget All…") { model.forgetAllVoices?() }
                    }
                } header: {
                    Text("Other people on the call")
                } footer: {
                    footnote("Voiceprints are biometric data and stay on this Mac. Tell people, and follow your "
                             + "company's rules.")
                }
                Section {
                    Toggle("English", isOn: $model.english)
                    Toggle("Spanish", isOn: $model.spanish)
                    TextField("Others", text: $model.otherLanguages, prompt: Text("codes, e.g. pt, fr"))
                    Toggle("Add an English translation under other languages", isOn: $model.translateToEnglish)
                } header: {
                    Text("Languages spoken")
                } footer: {
                    footnote(model.languagesFooter)
                }
                Section("Spell these correctly") {
                    TextField("Names and terms", text: $model.vocabulary,
                              prompt: Text("Product, system and client names"), axis: .vertical)
                        .lineLimit(3...6)
                    TextField("Key terms", text: $model.hotwords, prompt: Text("comma-separated"))
                    Picker("Accuracy", selection: $model.model) {
                        ForEach(knownWhisperModels) { option in
                            Text(option.label).tag(option.tag)
                        }
                        if !knownWhisperModels.contains(where: { $0.tag == model.model }) {
                            Text(model.model).tag(model.model)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct NotesTab: View {
    @ObservedObject var model: SettingsModel
    var tidy: () -> Void
    var nameCalls: () -> Void
    var backfill: BackfillRunner?

    var body: some View {
        TranscriptionGate(model: model) {
            Form {
                Section {
                    FolderRow(title: "Folder", path: $model.outputDir)
                    Toggle("Name recordings after the meeting's window title", isOn: $model.useWindowTitles)
                    Toggle("Otherwise title them from what was said", isOn: $model.titlesFromTranscript)
                    Toggle(isOn: $model.skipShortCalls) {
                        Text("Skip calls under 2 minutes with almost nothing said")
                        Text("A Teams join that never became a call goes to the Trash instead of your list.")
                    }
                } header: {
                    Text("Recordings")
                } footer: {
                    footnote("2026 › 2026-10 October › 2026-10-19 Mon 14.05 – Spec handoff")
                }
                Section("Notes file") {
                    Toggle("Write a notes file in each recording's folder", isOn: $model.writeNotes)
                    Toggle("Include the transcript", isOn: $model.includeTranscript)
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
                }
                Section("Ask") {
                    Toggle(isOn: $model.askByMeaning) {
                        Text("Find answers by meaning, not only by words")
                        Text("A question about the budget also finds “it'll cost forty thousand”. Uses a small model "
                             + "on this Mac, downloaded once (330 MB).")
                    }
                }
                ProjectsSection(model: model)
                if let backfill {
                    BackfillSection(runner: backfill)
                    QualitySection(ownscribePath: backfill.ownscribePath, callBusy: backfill.callBusy)
                }
                Section("Older recordings") {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tidy the recordings folder")
                            footnote("Moves older recordings into year and month folders. You see every change first.")
                        }
                        Spacer()
                        Button("Tidy…", action: tidy)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Name calls from the calendar")
                            footnote("Replaces “Teams NRC” and added topics with the meeting's own name. You see every change first.")
                        }
                        Spacer()
                        Button("Check…", action: nameCalls)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct AboutTab: View {
    @ObservedObject var model: SettingsModel
    var checkForUpdates: () -> Void
    var openLogs: () -> Void
    var logAudioProcesses: () -> Void
    var openTeamsWatcherFile: () -> Void
    var openTranscriptionFile: () -> Void
    var reload: () -> Void

    @State private var opensAtLogin = false

    private func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            tellFailed("Couldn't change that", "You can change it in System Settings › General › Login Items. "
                + error.localizedDescription)
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var lastChecked: String {
        guard let date = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date else { return "Not checked yet." }
        let when = Calendar.current.isDateInToday(date) ? "today"
            : DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none)
        return "Checked \(when). Checks weekly on its own."
    }

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $model.appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                if #available(macOS 26, *) {
                    Toggle(isOn: $model.liveCaptionsDark) {
                        Text("Keep Live Captions dark")
                        Text("Easier to read over a meeting. Off, the panel follows the appearance above.")
                    }
                }
                if bundledOwnscribe != nil {
                    Toggle("Open TeamsWatcher at login", isOn: Binding(get: { opensAtLogin }, set: setOpenAtLogin))
                        .onAppear { opensAtLogin = SMAppService.mainApp.status == .enabled }
                }
                Picker("In the Dock and ⌘Tab", selection: $model.dockIcon) {
                    Text("While a window is open").tag("whileOpen")
                    Text("Always").tag("always")
                    Text("Never (menu bar only)").tag("never")
                }
            } header: {
                Text("Appearance")
            } footer: {
                footnote("System follows your Mac's Light or Dark Mode. TeamsWatcher always stays in the menu bar.")
            }
            Section("TeamsWatcher \(version)") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Updates")
                        footnote(lastChecked)
                    }
                    Spacer()
                    Button("Check Now", action: checkForUpdates)
                }
                HStack {
                    Text("Welcome tour")
                    Spacer()
                    Button("Show Again") { NotificationCenter.default.post(name: .twShowWelcome, object: nil) }
                }
                if bundledOwnscribe != nil {
                    HStack {
                        Text("Permissions and models")
                        Spacer()
                        Button("Open Setup") { NotificationCenter.default.post(name: .twShowSetup, object: nil) }
                    }
                }
            }
            BackupSection(model: .shared)
            AIAppsSection(command: BackupModel.shared.ownscribe())
            StorageSection()
            Section("Troubleshooting") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Something not working?")
                        footnote("Makes a report to send to whoever helps you, without your meetings in it.")
                    }
                    Spacer()
                    Button("Report a Problem…") { NotificationCenter.default.post(name: .twReportProblem, object: nil) }
                }
                HStack {
                    Text("Logs")
                    Spacer()
                    Button("Open Logs", action: openLogs)
                    Button("Log Audio Processes", action: logAudioProcesses)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Settings files")
                        footnote("For settings not shown here. Reload after editing by hand.")
                    }
                    Spacer()
                    Menu("Open…") {
                        Button("TeamsWatcher Settings File", action: openTeamsWatcherFile)
                        Button("Transcription Settings File", action: openTranscriptionFile)
                    }
                    .fixedSize()
                    Button("Reload", action: reload)
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// How much room the meetings and the AI models take up, and where they are.
struct StorageSection: View {
    private struct Use {
        var meetings: Int64 = 0, audio: Int64 = 0, models: Int64 = 0, free: Int64 = 0
    }
    @State private var use: Use?

    private var folder: URL { URL(fileURLWithPath: PeopleStore.shared.root) }

    var body: some View {
        Section("Storage") {
            row("Meetings", use.map { SetupModel.size($0.meetings) + ($0.audio > 0 ? ", \(SetupModel.size($0.audio)) of it saved audio" : "") }) {
                Button("Show in Finder") { NSWorkspace.shared.open(folder) }
            }
            row("AI models on this Mac", use.map { SetupModel.size($0.models) }) { EmptyView() }
            row("Free space", use.map { SetupModel.size($0.free) }) { EmptyView() }
        }
        .task { use = await Self.measure(folder) }
    }

    private func row<Extra: View>(_ title: String, _ value: String?, @ViewBuilder _ extra: () -> Extra) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value ?? "Measuring…").foregroundColor(.secondary).monospacedDigit()
            extra()
        }
    }

    private static func measure(_ folder: URL) async -> Use {
        await Task.detached(priority: .utility) {
            var use = Use()
            let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
            for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
                ?? FileManager.DirectoryEnumerator() {
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
                let size = Int64(values.totalFileAllocatedSize ?? 0)
                use.meetings += size
                if ["wav", "flac", "m4a"].contains(file.pathExtension.lowercased()) { use.audio += size }
            }
            let summaries = SummaryModelOption.all.map(\.file)
            let others = SetupModelFile.forThisMac.filter { file in !summaries.contains { $0.id == file.id } }
            use.models = (summaries + others).reduce(0) { $0 + $1.downloaded }
            use.free = (try? URL(fileURLWithPath: NSHomeDirectory())
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? 0
            return use
        }.value
    }
}

// MARK: - The page

enum SettingsPage: String, CaseIterable, Identifiable {
    case recording = "Recording", people = "People & Language", notes = "Notes", about = "About"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .recording: return "record.circle"
        case .people: return "person.wave.2"
        case .notes: return "doc.text"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    /// The page came up: read the settings again.
    var onShow: () -> Void
    var onSave: () -> Void
    var onRevert: () -> Void
    var openTeamsWatcherFile: () -> Void
    var openTranscriptionFile: () -> Void
    var reload: () -> Void
    var tidy: () -> Void = {}
    var nameCalls: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var openLogs: () -> Void = {}
    var logAudioProcesses: () -> Void = {}
    var backfill: BackfillRunner? = nil
    @AppStorage("settingsPage") private var page: SettingsPage = .recording

    var body: some View {
        let edited = model.edited
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(SettingsPage.allCases) { item in
                    Button {
                        page = item
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: item.symbol).font(.system(size: 18)).frame(height: 20)
                            Text(item.rawValue).font(.system(size: 11))
                        }
                        .frame(minWidth: 76)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundColor(page == item ? Theme.accent : .secondary)
                        .background(RoundedRectangle(cornerRadius: 7)
                            .fill(page == item ? Theme.accent.opacity(0.12) : Color.clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? [.isSelected] : [])
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.bar)
            Divider()

            Group {
                switch page {
                case .recording: RecordingTab(model: model)
                case .people: PeopleLanguageTab(model: model)
                case .notes: NotesTab(model: model, tidy: tidy, nameCalls: nameCalls, backfill: backfill)
                case .about:
                    AboutTab(model: model, checkForUpdates: checkForUpdates, openLogs: openLogs,
                             logAudioProcesses: logAudioProcesses,
                             openTeamsWatcherFile: openTeamsWatcherFile,
                             openTranscriptionFile: openTranscriptionFile, reload: reload)
                }
            }
            .frame(maxWidth: 780, maxHeight: .infinity)  // readable lines in a wide window
            .frame(maxWidth: .infinity)

            Divider()
            HStack {
                if let error = model.saveError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.ui(.callout))
                        .lineLimit(3)
                }
                Spacer()
                if model.saving {
                    ProgressView().controlSize(.small)
                } else if edited {
                    Text("Not saved yet").font(.ui(.callout)).foregroundColor(Theme.warnText)
                } else if model.justSaved {
                    Label("Saved", systemImage: "checkmark").font(.ui(.callout)).foregroundColor(Theme.goodText)
                }
                Button("Undo Changes", action: onRevert)
                    .disabled(!edited || model.saving)
                Button("Save", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!edited || model.saving)
                    .help("Save (⌘S)")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .onAppear(perform: onShow)
    }
}

/// Settings in the sidebar: at the bottom, so it's there however long the list of meetings is.
struct SettingsRow: View {
    @ObservedObject var settings: SettingsModel
    let selected: Bool
    let open: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Button(action: open) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                    Text("Settings")
                    Spacer()
                    if settings.edited {
                        Circle().fill(Theme.amber).frame(width: 7, height: 7)
                            .accessibilityLabel("Changes not saved yet")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .foregroundColor(selected ? Theme.accentText : Theme.text)
                .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.accentSoft : Color.clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(8)
            .help(settings.edited ? "Settings (⌘,): changes not saved yet" : "Settings (⌘,)")
            .accessibilityAddTraits(selected ? [.isSelected] : [])
        }
        .background(.bar)
    }
}

struct ProjectsSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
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
                     + "with the same name follow it. The sidebar, People, Project Status and Ask can then show "
                     + "just one project.")
                    .font(.ui(.caption))
                    .foregroundColor(.secondary)
            }
    }
}

// MARK: - Catching up older meetings

/// Runs `ownscribe backfill` in the background: writes the summaries, action items and
/// chapters older meetings don't have yet, newest first. Pauses while a call is recorded
/// or processed (both need the summary model), then carries on.
final class BackfillRunner: ObservableObject {
    struct Plan: Equatable {
        var meetings = 0, summaries = 0, actions = 0, chapters = 0, topics = 0, steps = 0
    }

    @Published var plan: Plan?
    @Published var running = false
    /// Waiting for a call to finish before carrying on.
    @Published var waitingForCall = false
    @Published var position = 0
    @Published var total = 0
    @Published var current = ""
    @Published var done = 0
    @Published var failed = 0
    @Published var message: String?

    var ownscribePath = ""
    /// Which steps to do (from Settings: summary, action items, chapters).
    var steps: (summaries: Bool, actions: Bool, chapters: Bool) = (true, true, true)
    /// Whether a call is being recorded or processed right now.
    var callBusy: () -> Bool = { false }
    /// Something was written: the window and menu should reload.
    var onProgress: (() -> Void)?
    var onFinished: ((_ done: Int, _ failed: Int) -> Void)?

    private var process: Process?
    private var buffer = Data()
    private var stoppedByUser = false
    private var lastReload = Date.distantPast

    private var flags: [String] {
        [steps.summaries ? "--summaries" : "--no-summaries",
         steps.actions ? "--actions" : "--no-actions",
         steps.chapters ? "--chapters" : "--no-chapters"]
    }

    /// Counts what's missing (quick; no model).
    func refreshPlan() {
        guard !running else { return }
        let path = ownscribePath, args = ["backfill", "--plan", "--json"] + flags
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let output = Self.runQuietly(path, args)
            let event = output.split(separator: "\n").lazy
                .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                .first { $0["event"] as? String == "plan" }
            DispatchQueue.main.async {
                guard let self, let event else { return }
                self.plan = Self.plan(from: event)
            }
        }
    }

    func start() {
        guard !running, FileManager.default.isExecutableFile(atPath: ownscribePath) else { return }
        message = nil
        if callBusy() {
            waitingForCall = true
            message = "Starts once the current call is processed."
            return
        }
        waitingForCall = false
        stoppedByUser = false
        done = 0
        failed = 0
        position = 0
        current = "Loading the summary model…"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ownscribePath)
        process.arguments = ["backfill", "--json"] + flags
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = shellPath
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        // To a file: a pipe nobody reads fills up, and ownscribe would wait on it for ever.
        let errorURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("teamswatcher-backfill-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        process.standardError = (try? FileHandle(forWritingTo: errorURL)) ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        buffer = Data()
        do {
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: errorURL)
            message = "Couldn't start ownscribe: \(error.localizedDescription)"
            return
        }
        self.process = process
        running = true
        log("Catching up older meetings")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let handle = out.fileHandleForReading
            while true {
                let data = handle.availableData
                if data.isEmpty { break }  // end of output
                DispatchQueue.main.async { self?.consume(data) }
            }
            process.waitUntilExit()
            let errorText = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: errorURL)
            let status = process.terminationStatus
            DispatchQueue.main.async { self?.ended(status: status, errorText: errorText) }
        }
    }

    /// Stops after asking ownscribe to; what's finished so far is kept.
    func stop() {
        stoppedByUser = true
        waitingForCall = false
        process?.interrupt()
    }

    /// A call started: stop for now and carry on once it's processed.
    func pauseForCall() {
        guard running else { return }
        waitingForCall = true
        process?.interrupt()
        log("Catching up paused for a call")
    }

    /// The call is processed: carry on where it left off.
    func resumeAfterCall() {
        guard waitingForCall, !running, !callBusy() else { return }
        start()
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let kind = event["event"] as? String else { continue }
            switch kind {
            case "plan":
                plan = Self.plan(from: event)
                total = plan?.steps ?? 0
            case "step":
                position = event["position"] as? Int ?? position
                total = event["total"] as? Int ?? total
                current = "\(Self.stepLabel(event["step"] as? String)) · \(event["title"] as? String ?? "")"
            case "done":
                done += 1
                // Reload the window now and then, so new summaries show up as they're written; at once
                // after a rename, so the window never holds a folder that's gone.
                if event["step"] as? String == "topic" || Date().timeIntervalSince(lastReload) > 20 {
                    lastReload = Date()
                    onProgress?()
                }
            case "failed":
                failed += 1
                log("Catching up: \(event["step"] as? String ?? "") failed for \(event["title"] as? String ?? ""): "
                    + "\(event["error"] as? String ?? "")")
            default:
                break
            }
        }
    }

    private func ended(status: Int32, errorText: String) {
        process = nil
        running = false
        current = ""
        onProgress?()
        if waitingForCall {
            message = "Paused for your call. It carries on once the call is processed."
            if !callBusy() { start() }  // the call was over before this had stopped
        } else if stoppedByUser {
            message = "Stopped. \(done) done; Review Older Meetings carries on from here."
        } else if status == 0 || failed > 0 {
            message = failed > 0 ? "Done, but \(failed) couldn't be written. Run it again to retry them."
                                 : "All caught up."
            onFinished?(done, failed)
        } else {
            let detail = errorText.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n").suffix(4).joined(separator: "\n")
            message = detail.isEmpty ? "ownscribe stopped (status \(status))." : detail.replacingOccurrences(of: "Error: ", with: "")
            log("Catching up stopped: \(detail)")
        }
        refreshPlan()
    }

    private static func plan(from event: [String: Any]) -> Plan {
        Plan(meetings: event["meetings"] as? Int ?? 0, summaries: event["summary"] as? Int ?? 0,
             actions: event["actions"] as? Int ?? 0, chapters: event["chapters"] as? Int ?? 0,
             topics: event["topic"] as? Int ?? 0, steps: event["steps"] as? Int ?? 0)
    }

    static func stepLabel(_ step: String?) -> String {
        switch step {
        case "summary": return "Summary"
        case "actions": return "Action items"
        case "topic": return "Title"
        default: return "Chapters"
        }
    }

    private static func runQuietly(_ path: String, _ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = shellPath
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// Settings › Notes: what older meetings are missing, and the button that fills it in.
struct BackfillSection: View {
    @ObservedObject var runner: BackfillRunner

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Review older meetings")
                        footnote(summaryLine)
                    }
                    Spacer()
                    if runner.running {
                        Button("Stop") { runner.stop() }
                    } else if runner.waitingForCall {
                        Button("Cancel") { runner.stop(); runner.waitingForCall = false; runner.message = nil }
                    } else {
                        Button("Review Older Meetings") { runner.start() }
                            .disabled((runner.plan?.steps ?? 1) == 0)
                    }
                }
                if runner.running {
                    ProgressView(value: Double(runner.position), total: Double(max(runner.total, 1)))
                    HStack {
                        Text(runner.current).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if runner.total > 0 { Text("\(runner.position) of \(runner.total)").monospacedDigit() }
                    }
                    .font(.ui(.caption))
                    .foregroundStyle(.secondary)
                }
                if let message = runner.message {
                    footnote(message)
                }
            }
        } header: {
            Text("Older meetings")
        } footer: {
            footnote("Writes what's missing with the local model, newest meetings first, so Project Status, People, "
                     + "briefs and Ask can use them. It runs in the background (about a minute per meeting) "
                     + "and pauses during calls. Stop any time; it carries on from there next time. Meetings that "
                     + "only have a generic name, like \"Microsoft Teams call\", get a title from their summary.")
        }
        .onAppear { runner.refreshPlan() }
    }

    private var summaryLine: String {
        guard let plan = runner.plan else { return "Checking your meetings…" }
        guard plan.steps > 0 else { return "Every meeting has its summary, action items and chapters." }
        var parts: [String] = []
        if plan.summaries > 0 { parts.append("\(plan.summaries) without a summary") }
        if plan.actions > 0 { parts.append("\(plan.actions) without action items") }
        if plan.chapters > 0 { parts.append("\(plan.chapters) without chapters") }
        if plan.topics > 0 { parts.append("\(plan.topics) titles to make specific") }
        return "\(plan.meetings) meetings to review: " + parts.joined(separator: ", ") + "."
    }
}


/// How well the local model lists action items, scored against meetings you've checked.
struct QualityScore: Codable {
    struct Slips: Codable {
        let summaries: Int
        let with_slips: Int
        let stray_none: Int
        let attendance: Int
    }

    struct Total: Codable {
        let when: String
        let meetings: Int
        let right: Int
        let matched: Int
        let missed: Int
        let extra: Int
        let wrong_owner: Int

        var line: String {
            "\(matched) of \(right) found, \(missed) missed, \(extra) extra, \(wrong_owner) with the wrong owner "
                + "(\(meetings) meeting\(meetings == 1 ? "" : "s"), \(when.prefix(10)))"
        }
    }

    struct WrongOwner: Codable, Hashable {
        let text: String
        let right: String?
        let got: String?
    }

    struct Meeting: Codable, Identifiable {
        let folder: String
        let title: String
        let missed: [String]?
        let extra: [String]?
        let wrong_owner: [WrongOwner]?
        let error: String?
        var id: String { folder }
    }

    struct Saved: Codable {
        let checked: [String]
        let results: [Total]
        let summaries: Slips
    }

    struct Report: Codable {
        let total: Total
        let previous: Total?
        let meetings: [Meeting]
    }
}

struct QualitySection: View {
    let ownscribePath: String
    let callBusy: () -> Bool
    @State private var saved: QualityScore.Saved?
    @State private var report: QualityScore.Report?
    @State private var scoring = false
    @State private var fixing = false
    @State private var message: String?

    var body: some View {
        Section {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Action items")
                    footnote(checkedLine)
                    if let now = report?.total ?? saved?.results.last { footnote("Now: " + now.line) }
                    if let before = previous { footnote("Before: " + before.line) }
                }
                Spacer()
                if scoring { ProgressView().controlSize(.small) }
                Button(scoring ? "Scoring…" : "Score Now", action: score)
                    .disabled(scoring || (saved?.checked.isEmpty ?? true))
            }
            if let report {
                DisclosureGroup("What went wrong") {
                    ForEach(report.meetings) { meeting in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(meeting.title).font(.ui(.callout).weight(.semibold))
                            ForEach(problems(meeting), id: \.self) { footnote($0) }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            if let slips = saved?.summaries, slips.with_slips > 0 {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Summaries")
                        footnote("\(slips.with_slips) of \(slips.summaries) have a stray “None.” or list who was invited "
                                 + "as a decision.")
                    }
                    Spacer()
                    Button(fixing ? "Fixing…" : "Fix Them", action: fix).disabled(fixing)
                }
            }
            if let message { footnote(message) }
        } header: {
            Text("Quality")
        } footer: {
            footnote("On 10 to 15 real meetings, fix the action items once and tick Checked under them. Score Now has the "
                     + "local model list them again, changes nothing, and compares, so you can see whether an update "
                     + "helped. Takes about a minute per meeting. What you correct anywhere is also shown to the model "
                     + "as examples for the next lists. All of it stays on this Mac.")
        }
        .onAppear(perform: load)
    }

    private var checkedLine: String {
        guard let saved else { return "Reading your checked meetings…" }
        let n = saved.checked.count
        return n == 0 ? "No meetings checked yet." : "\(n) meeting\(n == 1 ? "" : "s") checked."
    }

    private var previous: QualityScore.Total? {
        if let report { return report.previous }
        return (saved?.results.count ?? 0) > 1 ? saved?.results.dropLast().last : nil
    }

    private func problems(_ meeting: QualityScore.Meeting) -> [String] {
        if let error = meeting.error { return ["Couldn't be scored: \(error)"] }
        let lines = (meeting.missed ?? []).map { "Missed: \($0)" } + (meeting.extra ?? []).map { "Extra: \($0)" }
            + (meeting.wrong_owner ?? []).map { "Wrong owner: \($0.text) (\($0.got ?? "nobody"), should be \($0.right ?? "nobody"))" }
        return lines.isEmpty ? ["All right."] : lines
    }

    private func load() {
        OwnscribeJSON.run(ownscribePath, ["score", "--list", "--json"]) { data in
            if let found = OwnscribeJSON.decode(QualityScore.Saved.self, data) { saved = found }
            else { message = "Couldn't read the scores. Update ownscribe with ./install.sh --upgrade." }
        }
    }

    private func score() {
        guard !callBusy() else {
            message = "Wait until the current call is processed, then try again."
            return
        }
        scoring = true
        message = nil
        OwnscribeJSON.run(ownscribePath, ["score", "--json"]) { data in
            scoring = false
            report = OwnscribeJSON.decode(QualityScore.Report.self, data)
            if report == nil { message = "Scoring didn't work. Is the summary model downloaded?" }
            load()
        }
    }

    private func fix() {
        fixing = true
        OwnscribeJSON.run(ownscribePath, ["tidy-summaries", "--apply"]) { data in
            fixing = false
            if data == nil { message = "Couldn't fix the summaries." }
            load()
        }
    }
}

/// Whether TeamsWatcher may read the selected text and paste for you (Accessibility).
/// Without it, ⌃⇧W uses what you copied and dictation leaves the words on the clipboard.
struct PastePermissionRow: View {
    @State private var trusted = AXIsProcessTrusted()
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        LabeledContent {
            if trusted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundColor(.green)
            } else {
                Button("Allow…") {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                }
            }
        } label: {
            Text("Read the selection and paste for you")
            Text(trusted ? "⌃⇧W picks up the selected text and dictation types into the app you're in."
                 : "Optional. Without it, copy the message (⌘C) before ⌃⇧W, and dictated words are left on the "
                 + "clipboard for ⌘V. Asks for Accessibility in System Settings › Privacy & Security.")
        }
        .onReceive(timer) { _ in trusted = AXIsProcessTrusted() }
    }
}
