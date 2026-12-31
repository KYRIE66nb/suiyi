import Foundation

enum ReadMode: String, Codable, CaseIterable {
    case both = "双语对照"
    case first = "先读英文"
    case onDemand = "按需提示"
}
enum Style: String, CaseIterable {
    case short = "简短指令"
    case spoken = "自然口语"
    case formal = "正式表达"
}
struct Conversation: Hashable {
    var client: String
    var window: String
    var session: String
    static let manual = Conversation(client: "", window: "", session: "")
}
struct Draft {
    var style: Style = .short
    var source = ""
    var english = ""
    var note: String?
    var raw: String?
    var invalidOutput = false
    var locked = false
    var composing = false
    var practice: String?
    var comparing = false
    var revision = UUID()

    var shouldTranslate: Bool {
        !composing && !locked && source.range(of: #"\p{Han}"#, options: .regularExpression) != nil
    }
    mutating func editSource(_ text: String, composing: Bool) {
        revision = UUID()
        self.composing = composing
        source = text
        if !locked {
            english = ""
            note = nil
            raw = nil
        }
    }
    mutating func editEnglish(_ text: String) {
        revision = UUID()
        english = text
        invalidOutput = false
        locked = true
        note = nil
        raw = nil
    }
    mutating func install(_ text: String, note: String?) {
        revision = UUID()
        english = text
        invalidOutput = false
        self.note = note
        locked = false
        raw = nil
        practice = nil
        comparing = false
    }
}
struct Paragraph: Identifiable {
    let id = UUID()
    let messageID: String
    let english: String
    var chinese: String?
    var warning: String?
    var revealed = false
    var request = UUID()
}

struct Page {
    var draft = Draft()
    var input = ""
    var rows = [Paragraph]()
    var selected = ""
    var context = ""
    var lesson: String?
    var pendingRead: (row: UUID, service: UUID)?
}

struct Ticket: Hashable {
    let stamp: UUID
    let row: UUID
    let version: UUID
}

struct Notebook {
    private(set) var target = Conversation.manual
    private(set) var stamp = UUID()
    var current = Page()
    private var stored = [Conversation: Page]()
    private var order = [Conversation]()

    mutating func invalidate() { stamp = UUID() }

    mutating func open(_ new: Conversation) {
        guard new != target else { return }
        invalidate()
        stored[target] = current
        order.append(target)
        order.removeAll { $0 == new }
        if order.count > 32 { stored.removeValue(forKey: order.removeFirst()) }
        target = new
        current =
            stored.removeValue(forKey: new)
            ?? Page(draft: Draft(style: new.client == "claude" ? .spoken : .short))
    }

    @discardableResult
    mutating func receive(id: String, text: String) -> Ticket? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let index = current.rows.lastIndex(where: { $0.messageID == id }) {
            if current.rows[index].english == text { return nil }
            current.rows.remove(at: index)
        }
        let row = Paragraph(messageID: id, english: text)
        current.rows.append(row)
        if current.rows.count > 200 { current.rows.removeFirst() }
        return Ticket(stamp: stamp, row: row.id, version: row.request)
    }

    mutating func retry(_ rowID: UUID) -> Ticket? {
        guard let i = current.rows.firstIndex(where: { $0.id == rowID }) else { return nil }
        let version = UUID()
        current.rows[i].request = version
        current.rows[i].warning = nil
        return Ticket(stamp: stamp, row: rowID, version: version)
    }

    func accepts(_ ticket: Ticket) -> Bool {
        ticket.stamp == stamp && current.rows.contains { $0.id == ticket.row && $0.request == ticket.version }
    }
}

func sentence(for phrase: String, in context: String) -> String {
    guard !phrase.isEmpty, let range = context.range(of: phrase) else { return phrase }
    let delimiters = ".?!。！？\n"
    let start =
        context[..<range.lowerBound].lastIndex(where: delimiters.contains).map { context.index(after: $0) }
        ?? context.startIndex
    let end =
        context[range.upperBound...].firstIndex(where: delimiters.contains).map { context.index(after: $0) }
        ?? context.endIndex
    let part = context[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    return part.count <= 800 ? part : phrase
}
