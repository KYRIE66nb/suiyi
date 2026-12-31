import AppKit
import DesktopBridge
import RegionKit
import Translation

enum Pane { case read, write }
enum SettingsTab: String, CaseIterable {
    case models = "翻译模型"
    case windows = "跟随应用"
    case general = "偏好设置"
}

struct Preferences: Codable {
    var profiles = [ModelProfile]()
    var activeID: UUID?
    var readMode = ReadMode.both
    var autoDraft = false
    var paused = false
    var floating = true
    var clients: Set<DesktopClient> = []
    var approved: Set<DesktopClient> = []
    var pinned: DesktopClient?
    var shortcut = "E"
    var startHidden = false
    // Optional, because preferences saved before 1.1 do not contain these keys.
    var inline: Set<DesktopClient>?
    var inlineStyle: InlineStyle?
}

struct ProfileEdit {
    var profile = ModelProfile() { didSet { verified = false } }
    var secret = "" { didSet { verified = false } }
    var verified = false
    func preparedForSave(testOnly: Bool, existing: [ModelProfile]) throws -> ModelProfile {
        guard verified || testOnly else { throw TranslationError.invalidReply }
        _ = try profile.endpoint()
        guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !profile.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw TranslationError.invalidModel }
        var next = profile
        if testOnly, existing.contains(where: { $0.id == next.id && !$0.isTestOnly }) {
            next.id = UUID()
            next.revision = 0
        }
        next.testOnly = testOnly ? true : nil
        next.revision += 1
        return next
    }

    mutating func updateURL(_ url: String) {
        if profile.baseURL != url { secret = "" }
        profile.baseURL = url
    }
}

@MainActor
final class AppModel: ObservableObject {
    let engine: TranslationEngine
    private let defaults: UserDefaults?
    @Published var prefs: Preferences {
        didSet { defaults?.set(try? JSONEncoder().encode(prefs), forKey: "preferences.v1") }
    }
    @Published var pane = Pane.read
    @Published var book = Notebook()
    @Published var notice: String?
    @Published var tokens = 0
    @Published var busyWriting = false
    @Published var translating: Set<UUID> = []
    @Published var learning = false
    @Published var unread = 0
    @Published var focusRequest = 0
    @Published var settingsTab = SettingsTab.models
    @Published var collapsed = false
    @Published var atEnd = true
    @Published var shortcutError: String?
    @Published var snapshot: DesktopSnapshot?
    @Published var preview: Preview?
    @Published var linkMessage: String?
    @Published var windows: [DesktopClient: [DesktopWindow]] = [:]
    @Published var selected: [DesktopClient: DesktopWindow] = [:]
    @Published var region: RegionLink?
    @Published var inspecting = false
    let reader = RegionReader()
    let bridge: any DesktopReading
    let foreground: () -> FrontApp?
    var locked = false
    var polling = false
    var frontID: pid_t?
    var observing = UUID()
    var selectionJob: Task<Void, Never>?
    var autoRow: UUID?
    var serviceVersion = UUID()
    var lastPlacement: CGRect?
    var showSettings: (SettingsTab) -> Void = { _ in }
    var showPanel: (Bool) -> Void = { _ in }
    var hidePanel: () -> Void = {}
    var place: (CGRect) -> Void = { _ in }
    var beginArea: (DesktopWindow) -> Void = { _ in }
    var refreshHotkey: () -> Void = {}
    var refreshLevel: () -> Void = {}
    var didTranslate: () -> Void = {}
    var reads = [UUID: Task<Void, Never>]()
    var writing: Task<Void, Never>?
    var lesson: Task<Void, Never>?
    private var writeVersion = UUID()
    private var lessonVersion = UUID()
    private var rateLimited = false

    init(
        defaults: UserDefaults? = .standard, bridge: any DesktopReading = AccessQueue(),
        foreground: @escaping () -> FrontApp? = FrontApp.current, engine: TranslationEngine = TranslationEngine()
    ) {
        self.engine = engine
        self.bridge = bridge
        self.foreground = foreground
        self.defaults = defaults
        prefs =
            defaults?.data(forKey: "preferences.v1").flatMap {
                try? JSONDecoder().decode(Preferences.self, from: $0)
            } ?? Preferences()
    }

    var active: ModelProfile? { prefs.profiles.first { $0.id == prefs.activeID } }
    var testingOnly: Bool { active?.isTestOnly == true }
    var canFill: Bool {
        guard let snapshot, snapshot.canFill, !locked, !prefs.paused,
            book.target == snapshot.conversation, canCopy
        else { return false }
        return TextSafety.canInsert(book.current.draft.english, source: book.current.draft.source)
    }
    var canCopy: Bool {
        let draft = book.current.draft
        return draft.practice == nil && !busyWriting && draft.raw == nil && !draft.invalidOutput
            && TextSafety.isEnglishDraft(draft.english)
    }

    func stopWriting() {
        writing?.cancel()
        writing = nil
        writeVersion = UUID()
        busyWriting = false
    }

    func invalidate() {
        book.invalidate()
        stopWriting()
        for task in reads.values { task.cancel() }
        reads.removeAll()
        translating.removeAll()
        autoRow = nil
        lesson?.cancel()
        lessonVersion = UUID()
        learning = false
    }

    func switchPage(_ target: Conversation) {
        guard target != book.target else { return }
        invalidate()
        book.open(target)
        atEnd = true
        unread = 0
        notice = nil
        snapshot = nil
    }

    func togglePause() {
        prefs.paused.toggle()
        observing = UUID()
        if prefs.paused {
            invalidate()
            snapshot = nil
            stopRegion()
        }
        notice = nil
    }

    func activate(_ profile: ModelProfile) {
        guard prefs.profiles.contains(profile) else { return }
        invalidate()
        rateLimited = false
        serviceVersion = UUID()
        observing = UUID()
        prefs.activeID = profile.id
        if profile.isTestOnly {
            stopRegion()
            switchPage(.manual)
            snapshot = nil
            lastPlacement = nil
        }
        notice = nil
    }

    func save(_ edit: ProfileEdit, testOnly: Bool = false) throws {
        let profile = try edit.preparedForSave(testOnly: testOnly, existing: prefs.profiles)
        try KeyVault.save(edit.secret, for: profile)
        if let index = prefs.profiles.firstIndex(where: { $0.id == profile.id }) {
            let old = prefs.profiles[index]
            if try KeyVaultOrigin(old) != KeyVaultOrigin(profile) {
                do { try KeyVault.delete(for: old) } catch {
                    try? KeyVault.delete(for: profile)
                    throw error
                }
            }
            prefs.profiles[index] = profile
        } else {
            prefs.profiles.append(profile)
        }
        activate(profile)
    }

    func saveCodingTrial(secret: String) throws {
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let edit = ProfileEdit(profile: .codingPlan, secret: key)
        let prior = prefs
        try save(edit, testOnly: true)
        do {
            guard let active, active.id == edit.profile.id, active.isTestOnly,
                try KeyVault.read(for: active) == key
            else { throw TranslationError.keychain }
        } catch {
            prefs = prior
            try? KeyVault.delete(for: edit.profile)
            throw error
        }
    }

    func delete(_ profile: ModelProfile) throws {
        try KeyVault.delete(for: profile)
        if prefs.activeID == profile.id {
            invalidate()
            prefs.activeID = nil
        }
        prefs.profiles.removeAll { $0.id == profile.id }
    }

    func check(_ text: String, automatic: Bool = false) -> ModelProfile? {
        guard !locked, !automatic || (!prefs.paused && !rateLimited && !testingOnly) else { return nil }
        if TextSafety.isSensitive(text) {
            notice = TranslationError.sensitive.localizedDescription
            return nil
        }
        guard let active else {
            notice = "请在「翻译模型」测试并启用服务。"
            return nil
        }
        if !automatic { rateLimited = false }
        notice = nil
        return active
    }

    func record(_ result: TranslationResult) {
        if !result.cached { tokens += result.tokens }
    }

    func report(_ error: Error) {
        if (error as? TranslationError) == .rateLimited { rateLimited = true }
        notice = error.localizedDescription
    }

    func readInput() {
        let text = book.current.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard !TextSafety.isSensitive(text) else {
            notice = TranslationError.sensitive.localizedDescription
            return
        }
        guard let ticket = book.receive(id: UUID().uuidString, text: text) else { return }
        book.current.input = ""
        if prefs.readMode != .onDemand { translate(ticket) }
    }

    func retry(_ row: Paragraph) {
        if let ticket = book.retry(row.id) { translate(ticket, refresh: true) }
    }

    func translate(_ ticket: Ticket, automatic: Bool = false, refresh: Bool = false) {
        guard let row = book.current.rows.first(where: { $0.id == ticket.row }),
            let profile = check(row.english, automatic: automatic)
        else { return }
        reads[row.id]?.cancel()
        if automatic {
            autoRow = row.id
            book.current.pendingRead = (row.id, serviceVersion)
        } else if book.current.pendingRead?.row == row.id {
            book.current.pendingRead = nil
        }
        translating.insert(row.id)
        reads[row.id] = Task {
            defer {
                if !Task.isCancelled {
                    translating.remove(row.id)
                    reads[row.id] = nil
                    if autoRow == row.id { autoRow = nil }
                }
            }
            do {
                if automatic {
                    try await Task.sleep(for: .milliseconds(1200))
                    guard canAutoRead, book.accepts(ticket), await matchesTarget(row),
                        book.accepts(ticket), canAutoRead, prefs.readMode != .onDemand,
                        !rateLimited, !Task.isCancelled
                    else { return }
                    book.current.pendingRead = nil
                }
                let result = try await engine.run(.read, text: row.english, profile: profile, refresh: refresh)
                guard !Task.isCancelled, book.accepts(ticket),
                    let index = book.current.rows.firstIndex(where: { $0.id == row.id })
                else { return }
                record(result)
                if result.valid {
                    book.current.rows[index].chinese = result.text
                    if collapsed || !atEnd { unread += 1 }
                    didTranslate()
                } else {
                    book.current.rows[index].warning = result.text
                }
            } catch {
                guard !Task.isCancelled, book.accepts(ticket) else { return }
                report(error)
            }
        }
    }

    func sourceChanged(_ value: String, composing: Bool) {
        stopWriting()
        book.current.draft.editSource(value, composing: composing)
        if prefs.autoDraft && book.current.draft.shouldTranslate { write(automatic: true) }
    }

    func englishChanged(_ value: String) {
        stopWriting()
        book.current.draft.editEnglish(value)
    }

    func write(correct: Bool = false, automatic: Bool = false) {
        let draft = book.current.draft
        let input = correct && !draft.english.isEmpty ? draft.english : draft.source
        guard !draft.composing, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let profile = check(input, automatic: automatic)
        else { return }
        stopWriting()
        let version = writeVersion
        let action: TranslationTask = correct ? .correct : .write(style: draft.style.rawValue)
        busyWriting = true
        writing = Task {
            defer { if version == writeVersion { busyWriting = false } }
            do {
                if automatic {
                    try await Task.sleep(for: .milliseconds(800))
                    guard prefs.autoDraft, !testingOnly, !prefs.paused, !rateLimited, !locked else { return }
                }
                try Task.checkCancellation()
                let response = try await engine.run(
                    action, text: input, profile: profile, refresh: !automatic && !draft.english.isEmpty)
                guard !Task.isCancelled, version == writeVersion, draft.revision == book.current.draft.revision else {
                    return
                }
                record(response)
                if response.valid {
                    book.current.draft.install(response.text, note: response.note)
                } else {
                    book.current.draft.raw = response.text
                    notice = "结果格式不完整，仅供查看。请重试。"
                }
            } catch {
                guard !Task.isCancelled, version == writeVersion else { return }
                if let failure = error as? TranslationError, [.truncated, .invalidReply].contains(failure) {
                    book.current.draft.invalidOutput = true
                }
                report(error)
            }
        }
    }

    func explain(_ phrase: String, in context: String) {
        let line = sentence(for: phrase, in: context)
        guard !phrase.isEmpty, let profile = check(phrase + "\n" + line) else { return }
        lesson?.cancel()
        lessonVersion = UUID()
        let version = lessonVersion
        learning = true
        book.current.lesson = nil
        lesson = Task {
            defer { if lessonVersion == version { learning = false } }
            do {
                let result = try await engine.run(.usage(sentence: line), text: phrase, profile: profile)
                guard !Task.isCancelled, lessonVersion == version else { return }
                record(result)
                book.current.lesson = result.text
            } catch { if !Task.isCancelled { report(error) } }
        }
    }

    func copyEnglish() {
        guard canCopy else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(book.current.draft.english, forType: .string)
        notice = "已复制英文"
    }

    func submit() {
        if pane == .read {
            readInput()
            return
        }
        guard canFill, let destination = snapshot else {
            copyEnglish()
            return
        }
        let english = book.current.draft.english
        snapshot = nil
        do {
            try DesktopAccess.fill(english, into: destination)
            notice = "已填入，请回到原窗口检查并发送。"
        } catch { notice = "无法确认空输入框，请复制英文。\(error.localizedDescription)" }
    }
}

private struct KeyVaultOrigin: Equatable {
    let scheme: String
    let host: String
    let port: Int
    init(_ profile: ModelProfile) throws {
        let url = try profile.endpoint()
        scheme = url.scheme?.lowercased() ?? ""
        host = url.host?.lowercased() ?? ""
        port = url.port ?? (scheme == "https" ? 443 : 80)
    }
}
