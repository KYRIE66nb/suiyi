import AppKit
import DesktopBridge
import OSLog
import RegionKit
import Translation

extension AppModel {
    var inlineClients: Set<DesktopClient> { prefs.inline ?? [] }

    func setInline(_ client: DesktopClient, _ on: Bool) {
        var next = inlineClients
        if on { next.insert(client) } else { next.remove(client) }
        prefs.inline = next
    }

    var inlineStyle: InlineStyle {
        get { prefs.inlineStyle ?? .both }
        set { prefs.inlineStyle = newValue }
    }

    /// Why an enabled chat window shows no translation. Shown on that window instead of failing silently.
    var inlineBlocker: String? {
        if active == nil { return "请先在设置中启用翻译模型" }
        if testingOnly { return "当前模型未验证，请先通过连接测试" }
        return nil
    }
}

/// Reads the front chat window, translates its paragraphs both ways and draws them in place.
@MainActor
final class InlineMode {
    private let model: AppModel
    private let reader: PageReader
    let overlay = InlineOverlay()
    let switcher = InlineSwitch()
    private var loop: Task<Void, Never>?
    private var scrollMonitor: Any?

    private var window: PageWindow?
    private var page: ChatPage?
    /// Where the paragraphs were at last.
    private var match: ChatPage.Match?
    /// Kept while windows and pages change, so that text does not change its size.
    private var textSize: CGFloat = 0
    private var fingerprint: [UInt64] = []
    /// Rows of the last image without a conversation.
    private var empty: [UInt64] = []
    private var readAt = Date.distantPast
    private var changedAt = Date.distantPast
    private var interval = InlineMode.shortest
    private static let shortest: TimeInterval = 1.5
    private var isPermitted = false

    /// Runs while the page moves and a little longer. Without it, the translations hide until the page rests.
    private(set) var stream: PageStream?
    private var isStarting = false
    /// Where the page is now, where it was read and where `match` was made. In points, only differences count.
    private var position: CGFloat = 0
    private var readPosition: CGFloat = 0
    private var matchPosition: CGFloat = 0
    /// Where the page was for what the overlay draws. New paragraphs take a few images to prepare.
    private var drawnPosition: CGFloat = 0
    private var movedAt = Date.distantPast
    /// The last image of the window, to stand still until the first one of the stream arrives.
    private var still: PageFrame?
    private var heldAt = Date.distantPast
    private var holder: Task<Void, Never>?
    private var isMoving: Bool { Date().timeIntervalSince(movedAt) < InlineMode.rest }
    private static let rest: TimeInterval = 0.15

    private(set) var translations: [String: String] = [:]
    /// Some translations arrived after the last drawing.
    private var hasArrived = false
    /// Finding out takes up to a millisecond for each paragraph, too long for each step of a moving page.
    private var languages: [String: Bool] = [:]
    private var requests: [UUID: (texts: [String], task: Task<Void, Never>)] = [:]
    /// Paragraphs without a usable answer in a shared response. They are retried once, alone.
    private var alone: Set<String> = []
    private var rejected: Set<String> = []
    private var service: UUID
    private var failure: (message: String, until: Date)?

    /// Counts, durations and outcomes only. Never log message text.
    private let log = Logger(subsystem: "local.suiyi.desktop", category: "inline")
    static let permissionHint = "请允许随译录制屏幕，然后重新打开随译"

    init(model: AppModel, reader: PageReader = PageReader()) {
        self.model = model
        self.reader = reader
        service = model.serviceVersion
        switcher.choose = { [weak self] in self?.choose($0) }
    }

    /// The switch, the menu and the settings all change the same preference.
    func choose(_ style: InlineStyle) {
        model.inlineStyle = style
        switcher.style = style
        if let match, overlay.panel.isVisible { Task { await show(match, at: matchPosition) } }
    }

    func start() {
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            // Fingers that only rest on a trackpad also send events.
            let hasMoved = event.scrollingDeltaY != 0
            MainActor.assumeIsolated {
                guard let self, self.overlay.panel.isVisible, self.overlay.panel.frame.contains(NSEvent.mouseLocation)
                else { return }
                self.scroll(hasMoved: hasMoved)
            }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    // MARK: Moving with the page

    /// The page is about to move, or moves already. Its image and the translations stay together from now on.
    func scroll(hasMoved: Bool) {
        if let latest = stream?.latest {
            if let place = latest.position, let image = latest.surface {
                position = place
                if hasMoved { hold(image) }
                return
            }
            endStream()
        }
        follow()
        guard hasMoved else { return }
        if isStarting, let still { hold(still.image) } else { overlay.hide() }
        movedAt = Date()
    }

    private func follow() {
        guard !isStarting, let window, let page, let match else { return }
        isStarting = true
        let start = matchPosition
        Task {
            defer { isStarting = false }
            do {
                let next = try await reader.follow(page, match, position: start, in: window) { [weak self] in
                    self?.advance()
                }
                guard self.window == window, self.page != nil else { return next.stop() }
                endStream()
                stream = next
            } catch {
                log.error("cannot follow: \(error.localizedDescription, privacy: .public)")
                overlay.hide()
            }
        }
    }

    /// A new image of the window arrived.
    private func advance() {
        guard let stream, let frame = stream.latest else { return }
        guard let next = frame.position, let image = frame.surface else {
            // Something else is shown now. A single unclear image while the page moves is left out.
            if !overlay.view.isReflecting { overlay.hide() }
            return
        }
        if next != position {
            position = next
            movedAt = Date()
            hold(image)
        } else if overlay.view.isReflecting {
            overlay.follow(image, moved: position - drawnPosition)
        }
    }

    private func hold(_ image: Any) {
        guard overlay.panel.isVisible, page != nil else { return }
        heldAt = Date()
        overlay.follow(image, moved: position - drawnPosition)
        guard holder == nil else { return }
        holder = Task { [weak self] in
            while let self, Date().timeIntervalSince(heldAt) < (stream?.latest == nil ? 0.5 : Self.rest) {
                try? await Task.sleep(for: .milliseconds(30))
            }
            self?.letGo()
        }
    }

    private func letGo() {
        holder = nil
        // Without a known position, the translations would be at a wrong place.
        if stream?.latest?.position == nil { overlay.hide() } else { overlay.release() }
    }

    private func endStream() {
        stream?.stop()
        stream = nil
    }

    /// The window as it is now, and the position of its page if that is known.
    private func look(at target: PageWindow) async throws -> (frame: PageFrame, position: CGFloat?) {
        if let live = stream?.latest, live.position != nil {
            return (try await reader.copy(live), live.position)
        }
        return (try await reader.capture(target), nil)
    }

    func tick() async {
        if service != model.serviceVersion { reset() }
        // The next movement starts another one.
        if stream != nil, Date().timeIntervalSince(movedAt) > 10 { endStream() }
        guard !model.locked, !model.prefs.paused, let front = model.front else { return leave() }
        // Our own menu or settings may be open over the chat. Keep what is shown and read nothing.
        if front.processIdentifier == getpid() {
            if model.inlineClients.isEmpty { leave() }
            return
        }
        guard let client = model.foregroundClient, model.inlineClients.contains(client),
            let target = PageWindow.front(pid: front.processIdentifier)
        else { return leave() }
        // Asking the system takes milliseconds, so stop asking once access is granted.
        if !isPermitted { isPermitted = RegionReader.hasPermission }
        if let blocker = isPermitted ? model.inlineBlocker : InlineMode.permissionHint {
            page = nil
            switcher.hide()
            overlay.show(InlinePage(), status: blocker, over: target)
            return
        }
        await update(target, pid: front.processIdentifier)
    }

    /// Separate from `tick` so that tests can supply their own window.
    func update(_ target: PageWindow, pid: pid_t) async {
        if window != target {
            window = target
            page = nil
            match = nil
            still = nil
            empty = []
            fingerprint = []
            endStream()
            overlay.hide()
            switcher.hide()
        }
        // Without a stream, nothing is known about a page that is moving.
        guard stream?.latest != nil || !isMoving else { return }
        do {
            let (frame, place) = try await look(at: target)
            guard window == target, place != nil || !isMoving else { return }
            // Another conversation is shown. The old one cannot be followed any more.
            if place == nil, stream?.latest != nil { endStream() }
            still = frame
            if page != nil { switcher.show(model.inlineStyle, on: frame, over: target) }
            guard !isStillEmpty(frame) else { return }
            let isPassing = isMoving
            var match: ChatPage.Match?
            if let page {
                let found = await reader.match(page, frame, moved: place.map { $0 - readPosition })
                guard window == target, self.page != nil else { return }
                match = found
                let settled = found.fingerprint == fingerprint
                fingerprint = found.fingerprint
                if !settled { changedAt = Date() }
                if isPassing {
                    // The next reading may take long on a slow page. What arrived meanwhile must not wait for it.
                    if let place = self.match?.checked(by: found) ?? (hasArrived ? self.match : nil) {
                        await show(place, at: matchPosition)
                        guard window == target, self.page != nil else { return }
                    }
                    // Read what comes into sight, but not each time that the page moved by a few lines.
                    if Date().timeIntervalSince(readAt) < 0.4 || abs(position - readPosition) < 60 { return }
                } else {
                    let last = matchPosition
                    await show(found, at: place ?? readPosition + found.shift)
                    guard window == target, self.page != nil else { return }
                    // A growing reply also moves the page.
                    if stream == nil, matchPosition != last { follow() }
                    // Read a new position at once and a finished reply after a short pause. While something
                    // keeps changing, read at intervals that grow if it is only a timer or spinner.
                    let isQuiet = Date().timeIntervalSince(changedAt) > 1.2
                    // While a button is pressed, text is being selected.
                    guard !found.isUnchanged, NSEvent.pressedMouseButtons == 0,
                        isQuiet || settled && found.isDisturbed || Date().timeIntervalSince(readAt) > interval
                    else {
                        request(found.isUnchanged ? page.blocks : [])
                        return
                    }
                }
            }
            let editor = DesktopAccess.focusedEditor(pid: pid).map {
                $0.offsetBy(dx: -target.frame.minX, dy: -target.frame.minY)
            }
            let next = try await reader.read(frame, previous: page, editor: editor)
            guard window == target, page == nil || self.page != nil else { return }
            readAt = Date()
            let before = Set(page?.blocks.map(\.text) ?? [])
            let known = page.map { page in
                Set(zip(page.blocks, match?.offsets ?? []).compactMap { $1 == nil ? nil : $0.text })
            }
            let origin = place ?? readPosition + (match?.shift ?? 0)
            page = next?.continuing(page, match)
            readPosition = origin
            self.match = nil
            if let size = page?.textSize, abs(size - textSize) >= 1.5 { textSize = size }
            // One replaced paragraph counts twice, as its old and its new text.
            let changes = before.symmetricDifference(page?.blocks.map(\.text) ?? []).count
            interval = changes <= 2 ? min(5, interval * 2) : Self.shortest
            guard let page else {
                empty = frame.rows
                endStream()
                overlay.hide()
                switcher.hide()
                return
            }
            // Recognition takes a moment. Draw only what is still where it was read, or moved with the page.
            var (last, now) = (frame, place)
            if !isMoving { (last, now) = try await look(at: target) }
            guard window == target, now != nil || !isMoving else { return }
            let latest = await reader.match(page, last, moved: now.map { $0 - origin })
            guard window == target, self.page != nil, now != nil || !isMoving else { return }
            still = last
            fingerprint = latest.fingerprint
            await show(latest, at: now ?? origin + latest.shift)
            guard window == target, self.page != nil else { return }
            // Paragraphs seen in two readings are complete. A growing one waits until the page settles.
            request(
                zip(page.blocks, latest.offsets).compactMap { $1 != nil && known?.contains($0.text) == true ? $0 : nil }
            )
        } catch {
            page = nil
            endStream()
            overlay.show(InlinePage(), status: error.localizedDescription, beside: switcher.area, over: target)
        }
    }

    /// A start page or settings. A caret or an animation there is no reason to read it again.
    private func isStillEmpty(_ frame: PageFrame) -> Bool {
        guard page == nil, !empty.isEmpty else { return false }
        let age = Date().timeIntervalSince(readAt)
        let rows = frame.rows
        let changed = zip(rows, empty).filter { $0 != $1 }.count
        return age < 1 || age < 8 && rows.count == empty.count && changed < rows.count / 10
    }

    /// `place` is the position of the page in the image that belongs to `match`.
    private func show(_ match: ChatPage.Match, at place: CGFloat) async {
        guard let window, let page else { return }
        self.match = match
        matchPosition = place
        if stream?.latest?.position == nil { position = place }
        hasArrived = false
        var shown = InlinePage(viewport: page.viewport, textSize: textSize, style: model.inlineStyle)
        for (block, offset) in zip(page.blocks, match.offsets) {
            let isChinese = isChinese(block.text)
            guard shown.style.translates(isChinese: isChinese), let other = translations[block.text] else { continue }
            shown.items.append(
                isChinese
                    ? InlineItem(block: block, chinese: block.text, english: other)
                    : InlineItem(block: block, chinese: other, english: block.text))
            shown.offsets.append(offset)
        }
        var status: String?
        if let failure, failure.until > Date() {
            status = failure.message
        } else if !requests.isEmpty {
            status = "翻译中"
        }
        var layout: InlineView.Layout?
        if let choices = overlay.view.choices(for: shown) {
            let next = shown
            layout = await Task.detached(priority: .userInitiated) { InlineView.Layout(next, choices: choices) }.value
            // The page may have moved or gone meanwhile.
            guard self.window == window, self.match != nil, matchPosition == place else { return }
        }
        drawnPosition = place
        overlay.show(
            shown, status: status, beside: switcher.area, moved: position - place, layout: layout, over: window)
    }

    private func isChinese(_ text: String) -> Bool {
        if let known = languages[text] { return known }
        if languages.count > 1000 { languages.removeAll() }
        let answer = Segments.isChinese(text)
        languages[text] = answer
        return answer
    }

    private func request(_ blocks: [ChatBlock]) {
        guard let profile = model.active, !model.testingOnly, failure.map({ $0.until < Date() }) ?? true else { return }
        failure = nil
        let pending = Set(requests.values.flatMap(\.texts))
        var seen = Set<String>()
        let style = model.inlineStyle
        let missing = blocks.map(\.text).filter {
            style.translates(isChinese: isChinese($0)) && translations[$0] == nil && !pending.contains($0)
                && !rejected.contains($0) && !TextSafety.isSensitive($0)
                && seen.insert($0).inserted
        }
        for batch in Self.batches(missing, alone: alone) { send(batch, profile: profile) }
    }

    static func batches(_ texts: [String], alone: Set<String>) -> [[String]] {
        var output: [[String]] = []
        var size = 0
        for text in texts {
            if let last = output.last, !alone.contains(text), !alone.contains(last[0]), last.count < 8,
                size + text.count <= 1200
            {
                output[output.count - 1].append(text)
                size += text.count
            } else {
                output.append([text])
                size = text.count
            }
        }
        return output
    }

    /// Leaves out answers in the source language and answers that lost a name.
    static func usable(_ parts: [String], for texts: [String]) -> [String: String] {
        var output: [String: String] = [:]
        for (text, part) in zip(texts, parts)
        where Segments.isTranslated(text, part) && Segments.keepsNames(of: text, in: part) {
            output[text] = part
        }
        return output
    }

    private func send(_ texts: [String], profile: ModelProfile) {
        let id = UUID()
        let version = service
        let task = Task {
            defer { if version == service { requests[id] = nil } }
            do {
                let result = try await model.engine.run(.mutual, text: Segments.join(texts), profile: profile)
                guard !Task.isCancelled, version == service else { return }
                model.record(result)
                if translations.count > 1000 { translations.removeAll() }
                let parts = result.valid ? Segments.split(result.text, count: texts.count) : nil
                let usable = Self.usable(parts ?? [], for: texts)
                translations.merge(usable) { $1 }
                if !usable.isEmpty { hasArrived = true }
                let failed = texts.filter { usable[$0] == nil }
                if texts.count > 1 { alone.formUnion(failed) } else { rejected.formUnion(failed) }
                log.notice("batch \(texts.count) in \(result.milliseconds) ms, not usable \(failed.count)")
            } catch {
                guard !Task.isCancelled, version == service else { return }
                failure = (error.localizedDescription, Date().addingTimeInterval(30))
                log.error("batch \(texts.count) failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        requests[id] = (texts, task)
    }

    private func leave() {
        guard window != nil || overlay.panel.isVisible else { return }
        window = nil
        page = nil
        still = nil
        endStream()
        overlay.hide()
        switcher.hide()
    }

    private func reset() {
        service = model.serviceVersion
        for request in requests.values { request.task.cancel() }
        requests.removeAll()
        translations.removeAll()
        alone.removeAll()
        rejected.removeAll()
        failure = nil
    }
}
