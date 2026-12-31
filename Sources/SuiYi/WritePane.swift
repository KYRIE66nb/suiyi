import DesktopBridge
import SwiftUI
import Translation

struct WritePane: View {
    @ObservedObject var model: AppModel
    @State private var selected = ""
    @State private var confirmReset = false
    @State private var nextPhrase: Int?
    private let phrases = [
        ("先说你的计划，我确认后再动手。", "Walk me through your plan first. Wait for my approval before making any changes."),
        ("只给我一个提示，让我自己试试。", "Give me just one hint and let me try it myself."),
        ("能换个更简单的说法，再举个例子吗？", "Could you put that in simpler terms and give me an example?"),
        (
            "聊聊今天做的事，一次只问一个简短问题。",
            "Let's talk about what I built today. Ask me one short question at a time. If my English sounds unnatural, suggest one small improvement before you ask the next question."
        ),
    ]
    var draft: Draft { model.book.current.draft }
    var name: String? { DesktopClient(rawValue: model.book.target.client)?.name }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(name.map { "写给 " + $0 } ?? "英文草稿").font(.system(size: 14, weight: .semibold))
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { draft.style },
                        set: {
                            model.book.current.draft.style = $0
                            model.sourceChanged(draft.source, composing: false)
                        })
                ) {
                    ForEach(Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize().controlSize(.small)
                GlyphButton("trash", "清空草稿") {
                    nextPhrase = nil
                    confirmReset = true
                }
            }.padding(.horizontal, 16).frame(height: 40)
            ScrollView {
                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("原意").fontWeight(.medium)
                            Spacer()
                            Menu("快捷短语") {
                                ForEach(phrases.indices, id: \.self) { i in
                                    Button(phrases[i].0) {
                                        nextPhrase = i
                                        if draft.english.isEmpty && draft.source.isEmpty {
                                            reset()
                                        } else {
                                            confirmReset = true
                                        }
                                    }
                                }
                            }.menuStyle(.borderlessButton).fixedSize()
                        }.foregroundStyle(.secondary)
                        WritingField(
                            placeholder: "用中文、英文或中英混合写下想法…", text: draft.source, height: 75,
                            focus: model.focusRequest, change: model.sourceChanged)
                        HStack {
                            if model.busyWriting {
                                ProgressView().controlSize(.small)
                            } else {
                                Button("帮我改") { model.write(correct: true) }.buttonStyle(.link)
                                    .disabled(draft.english.isEmpty && draft.source.isEmpty)
                            }
                            Spacer()
                            Button(draft.english.isEmpty && !draft.locked ? "翻成英文" : "重新翻译") {
                                model.write()
                            }.buttonStyle(ActionStyle(filled: false)).disabled(draft.source.isEmpty)
                        }
                    }.paper()
                    if draft.practice != nil { practice } else { english }
                    if model.learning || model.book.current.lesson != nil { Lesson(model: model) }
                    if !model.prefs.autoDraft && !model.testingOnly {
                        Button {
                            model.showSettings(.general)
                        } label: {
                            Label("设置停笔后自动翻译", systemImage: "timer")
                        }.buttonStyle(.plain).foregroundStyle(.secondary).font(.callout)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 3)
            }
            HStack {
                if draft.practice != nil {
                    Button("结束练习") { model.book.current.draft.practice = nil }.buttonStyle(.plain)
                    Spacer()
                    Button(draft.comparing ? "再遮住" : "对照原稿") { model.book.current.draft.comparing.toggle() }
                        .buttonStyle(ActionStyle())
                } else {
                    if model.canFill {
                        Button("复制英文") { model.copyEnglish() }.buttonStyle(.link)
                    } else {
                        Text("由你发送").foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer()
                    Button {
                        model.submit()
                    } label: {
                        HStack {
                            Text(model.canFill ? "填入 \(name ?? "")" : "复制英文")
                            Text("⌘↩").font(.caption).opacity(0.75)
                        }
                    }.buttonStyle(ActionStyle()).disabled(!model.canCopy).opacity(model.canCopy ? 1 : 0.55)
                }
            }.padding(.horizontal, 16).frame(height: 56)
        }.alert("替换当前草稿？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button(nextPhrase == nil ? "清空" : "替换", role: .destructive) { reset() }
        } message: {
            Text("当前原意和英文草稿将被清除。")
        }
    }

    var english: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("英文草稿").fontWeight(.medium).foregroundStyle(Color.ink)
                Spacer()
                if draft.locked {
                    Label("手改已锁定", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("可编辑").font(.caption).foregroundStyle(.secondary)
                }
            }
            WritingField(
                placeholder: "译文会出现在这里，也可以自己试写。", text: draft.english,
                height: 98, selection: { selected = $0 }
            ) { value, _ in
                selected = ""
                model.englishChanged(value)
            }
            if let note = draft.note {
                Text(verbatim: "记法 · " + note).foregroundStyle(Color.ink).lineSpacing(4).textSelection(.enabled)
            }
            if let raw = draft.raw { Text(verbatim: raw).foregroundStyle(.secondary).textSelection(.enabled) }
            if !draft.english.isEmpty {
                Divider()
                HStack {
                    Button {
                        let phrase =
                            selected.isEmpty || !draft.english.contains(selected)
                            ? String(draft.english.prefix(while: { !".?!\n".contains($0) })) : selected
                        model.explain(phrase, in: draft.english)
                    } label: {
                        Label(selected.isEmpty ? "这次学一句" : "看用法", systemImage: "lightbulb")
                    }
                    Spacer()
                    Button("遮住再写") {
                        model.book.current.draft.practice = ""
                        model.book.current.draft.comparing = false
                        model.book.current.lesson = nil
                    }
                }.buttonStyle(.plain).foregroundStyle(Color.ink)
            }
        }.paper()
    }

    var practice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("自己写一次", systemImage: "pencil.line").foregroundStyle(Color.ink)
            WritingField(placeholder: "试着写出同样的意思…", text: draft.practice ?? "") { value, _ in
                model.book.current.draft.practice = value
            }
            if draft.comparing {
                Divider()
                HStack(alignment: .top) {
                    comparison("我的表达", draft.practice ?? "")
                    Divider()
                    comparison("参考英文", draft.english)
                }
            }
        }.paper()
    }

    func comparison(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: text).lineSpacing(4).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    func reset() {
        model.stopWriting()
        selected = ""
        model.book.current.draft = Draft(style: draft.style)
        model.book.current.lesson = nil
        if let i = nextPhrase {
            model.book.current.draft.source = phrases[i].0
            model.book.current.draft.install(phrases[i].1, note: nil)
        }
    }
}
