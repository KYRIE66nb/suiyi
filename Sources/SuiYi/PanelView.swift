import SwiftUI
import Translation

struct PanelView: View {
    @ObservedObject var model: AppModel
    @State private var toActivate: ModelProfile?
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Brand()
                Text("随译").font(.system(size: 17, weight: .semibold)).padding(.leading, 4)
                Button {
                    model.showSettings(.windows)
                } label: {
                    HStack(spacing: 5) {
                        Circle().fill(
                            model.prefs.paused
                                ? Color.orange : model.snapshot == nil && model.region == nil ? Color.secondary : .ink
                        )
                        .frame(width: 6, height: 6)
                        Text(model.title).lineLimit(1)
                    }.font(.system(size: 12)).foregroundStyle(.secondary)
                }.buttonStyle(.plain).padding(.leading, 6).help(model.linkMessage ?? "跟随应用")
                Spacer()
                GlyphButton(model.prefs.floating ? "pin.fill" : "pin", "切换置顶") {
                    model.prefs.floating.toggle()
                    model.refreshLevel()
                }
                GlyphButton("gearshape", "设置") { model.showSettings(.models) }
                GlyphButton("minus", "收起为悬浮球 · Esc") { model.hidePanel() }
            }.padding(.horizontal, 14).frame(height: 53)
                .background(WindowDrag())
            HStack(spacing: 5) {
                tab(.read, "读英文", "book")
                tab(.write, "写英文", "square.and.pencil")
            }.padding(4).background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16).padding(.bottom, 8)
            if let notice = model.notice {
                HStack(spacing: 6) {
                    Text(notice).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if model.active == nil {
                        Button("设置") { model.showSettings(.models) }.buttonStyle(.plain).foregroundStyle(Color.ink)
                    }
                    GlyphButton("xmark", "关闭提示") { model.notice = nil }
                }.padding(.leading, 10).padding(.trailing, 3).padding(.vertical, 3)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 16).padding(.top, 5)
            }
            Group {
                if model.pane == .read { ReadPane(model: model) } else { WritePane(model: model) }
            }.id(model.book.target).frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 7) {
                if model.testingOnly {
                    Button("仅手动测试") { model.showSettings(.models) }.buttonStyle(.plain).fixedSize()
                } else {
                    Button {
                        model.togglePause()
                    } label: {
                        Label(
                            model.prefs.paused ? "恢复自动翻译" : "暂停自动翻译",
                            systemImage: model.prefs.paused ? "play.circle" : "pause.circle")
                    }.buttonStyle(.plain).fixedSize()
                }
                Spacer(minLength: 0)
                Menu {
                    ForEach(model.prefs.profiles) { profile in
                        Button((profile.id == model.active?.id ? "✓ " : "") + profile.displayName) {
                            if profile.id != model.active?.id { toActivate = profile }
                        }
                    }
                    Divider()
                    Button("管理翻译模型…") { model.showSettings(.models) }
                } label: {
                    Text(model.active?.displayName ?? "配置翻译模型").foregroundStyle(Color.ink).lineLimit(1)
                }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                    .help(model.active.map { "\($0.name) · \($0.model)" } ?? "设置翻译服务")
            }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 16).frame(height: 43)
        }.frame(width: 360).background(Color.canvas)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.rule))
            .tint(.ink)
            .alert(
                "启用翻译服务", isPresented: Binding(get: { toActivate != nil }, set: { if !$0 { toActivate = nil } }),
                presenting: toActivate
            ) { profile in
                Button(profile.isTestOnly ? "手动测试" : "启用") { model.activate(profile) }
                Button("取消", role: .cancel) {}
            } message: { profile in
                if profile.isTestOnly {
                    Text("此配置未验证。仅手动翻译时向 \(profile.baseURL) 发送文字。")
                } else {
                    Text("之后的翻译将发送到 \(profile.baseURL)。已显示的段落不会自动重发。")
                }
            }
    }

    func tab(_ pane: Pane, _ name: String, _ icon: String) -> some View {
        let selected = model.pane == pane
        return Button {
            model.pane = pane
            model.notice = nil
            if pane == .write { model.focusRequest += 1 }
        } label: {
            Label(name, systemImage: icon).font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Color.ink : .secondary)
                .frame(maxWidth: .infinity).frame(height: 33)
                .background(selected ? Color.sheet : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct WindowDrag: NSViewRepresentable {
    class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

private struct EndPosition: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ReadPane: View {
    @ObservedObject var model: AppModel
    @State private var lessonOpen = false
    var input: String { model.book.current.input }
    var rows: [Paragraph] { model.book.current.rows }
    private let example = "I traced the duplicate requests to the retry logic."
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $model.prefs.readMode) {
                    ForEach(ReadMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.menu).fixedSize().controlSize(.small)
                Spacer()
                Button {
                    model.showSettings(.windows)
                } label: {
                    Label("连接窗口", systemImage: "macwindow.badge.plus")
                }.buttonStyle(.plain).foregroundStyle(Color.ink)
            }.padding(.horizontal, 17).frame(height: 40)
            ScrollViewReader { proxy in
                GeometryReader { viewport in
                    ScrollView {
                        VStack(spacing: 12) {
                            if rows.isEmpty { welcome }
                            ForEach(rows) { row in
                                VStack(alignment: .leading, spacing: 10) {
                                    original(row.english)
                                    if model.translating.contains(row.id) {
                                        HStack {
                                            ProgressView().controlSize(.small)
                                            Text("正在翻译…").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    if let chinese = row.chinese {
                                        if model.prefs.readMode == .first && !row.revealed {
                                            Button("看中文") {
                                                if let i = rows.firstIndex(where: { $0.id == row.id }) {
                                                    model.book.current.rows[i].revealed = true
                                                }
                                            }.buttonStyle(.link)
                                        } else {
                                            translation(chinese)
                                        }
                                    }
                                    if let warning = row.warning {
                                        Text(verbatim: warning).font(.callout).foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                    }
                                    if !model.translating.contains(row.id) {
                                        Button(row.chinese == nil ? "翻译此段" : "重新翻译") { model.retry(row) }
                                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.ink)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).paper()
                            }
                            if model.learning || model.book.current.lesson != nil { Lesson(model: model) }
                            Color.clear.frame(height: 1).id("end").background(
                                GeometryReader { p in
                                    Color.clear.preference(
                                        key: EndPosition.self, value: p.frame(in: .named("reading")).maxY)
                                })
                        }.padding(.horizontal, 16).padding(.top, 3)
                    }.coordinateSpace(name: "reading")
                        .onPreferenceChange(EndPosition.self) { y in
                            let end = y < viewport.size.height + 32
                            if end != model.atEnd { model.atEnd = end }
                            if end && !model.collapsed && model.unread > 0 { model.unread = 0 }
                        }
                        .onChange(of: rows.last?.id) { _, _ in
                            if model.atEnd { proxy.scrollTo("end", anchor: .bottom) }
                        }
                        .onChange(of: rows.last?.chinese) { _, _ in
                            if model.atEnd { proxy.scrollTo("end", anchor: .bottom) }
                        }
                        .onChange(of: model.book.current.lesson) { _, next in
                            if next != nil { proxy.scrollTo("end", anchor: .bottom) }
                        }
                        .overlay(alignment: .bottom) {
                            if model.unread > 0 && !model.atEnd {
                                Button("有新回复  ↓") {
                                    proxy.scrollTo("end", anchor: .bottom)
                                    model.unread = 0
                                }
                                .buttonStyle(ActionStyle()).padding(.bottom, 6)
                            }
                        }
                }
            }
            if !model.book.current.selected.isEmpty {
                HStack {
                    Text(verbatim: model.book.current.selected).lineLimit(1)
                    Spacer()
                    Button("看用法") { model.explain(model.book.current.selected, in: model.book.current.context) }
                        .buttonStyle(.link)
                    GlyphButton("xmark", "取消选词") { model.book.current.selected = "" }
                }.padding(.horizontal, 17)
            }
            VStack(spacing: 8) {
                WritingField(placeholder: "粘贴或输入英文…", text: input, height: 57) { value, _ in
                    model.book.current.input = value
                }
                HStack {
                    Button {
                        if let text = NSPasteboard.general.string(forType: .string) {
                            model.book.current.input = text
                        } else {
                            model.notice = "剪贴板里没有文字。"
                        }
                    } label: {
                        Label("粘贴", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.readInput()
                    } label: {
                        HStack(spacing: 8) {
                            Text(model.prefs.readMode == .onDemand ? "加入阅读" : "翻译")
                            Text("⌘↩").font(.caption).opacity(0.8)
                        }
                    }.buttonStyle(ActionStyle()).disabled(input.isEmpty).opacity(input.isEmpty ? 0.6 : 1)
                }
            }.paper(12).padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    func original(_ text: String) -> some View {
        TextSurface(
            text: text, size: 16,
            select: { selection in
                model.book.current.selected = selection
                model.book.current.context = text
            }, usage: { model.explain($0, in: text) })
    }
    func translation(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 14)).lineSpacing(6)
            .foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
    var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.active == nil {
                Button {
                    model.showSettings(.models)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 19))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("设置翻译模型").fontWeight(.semibold)
                            Text("测试连接后，即可翻译和写作。").font(.system(size: 12))
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.padding(13).foregroundStyle(Color.ink)
                        .background(Color.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 11) {
                Label("双语示例", systemImage: "text.quote").font(.system(size: 12, weight: .medium)).foregroundStyle(
                    Color.ink)
                original(example)
                if model.prefs.readMode == .both || lessonOpen { translation("我发现，重复请求是重试逻辑导致的。") }
                Divider()
                Button {
                    lessonOpen.toggle()
                } label: {
                    HStack {
                        Image(systemName: "lightbulb")
                        Text("traced … to …").fontWeight(.medium)
                        Spacer()
                        Text(lessonOpen ? "收起" : "看用法").font(.system(size: 12))
                        Image(systemName: lessonOpen ? "chevron.up" : "chevron.down").font(.caption)
                    }.foregroundStyle(Color.ink)
                }.buttonStyle(.plain)
                if lessonOpen {
                    Text("查明……是由……引起的").font(.callout)
                    Text("Can you trace the error to a specific change?").font(.system(size: 14)).textSelection(
                        .enabled)
                    translation("能查出是哪一次改动导致了这个错误吗？")
                }
            }.paper()
            if let reason = model.linkMessage {
                Text(reason).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct Lesson: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("这次学一句", systemImage: "lightbulb").foregroundStyle(Color.ink)
                Spacer()
                if model.learning {
                    ProgressView().controlSize(.small)
                } else {
                    GlyphButton("xmark", "收起") { model.book.current.lesson = nil }
                }
            }
            if let lesson = model.book.current.lesson {
                Text(verbatim: lesson).lineSpacing(5).textSelection(.enabled).fixedSize(
                    horizontal: false, vertical: true)
            }
        }.paper()
    }
}
