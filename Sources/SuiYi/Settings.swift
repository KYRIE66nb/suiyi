import DesktopBridge
import RegionKit
import ServiceManagement
import SwiftUI
import Translation

struct SettingsView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.settingsTab) {
                ForEach(SettingsTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).frame(width: 345).padding(.vertical, 15)
            Divider()
            ScrollView {
                Group {
                    switch model.settingsTab {
                    case .models: ProfileSettings(model: model)
                    case .windows: WindowSettings(model: model)
                    case .general: PreferencesView(model: model)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        }.tint(.ink).frame(minWidth: 480, idealWidth: 510, minHeight: 370, idealHeight: 615)
            .background(Color.canvas)
    }
}

private struct ProfileSettings: View {
    @ObservedObject var model: AppModel
    @State private var draft = ProfileEdit()
    @State private var status = ""
    @State private var testing = false
    @State private var confirming = false
    @State private var savingTrial = false
    @State private var deleting: ModelProfile?
    @State private var task: Task<Void, Never>?
    private var address: String { (try? draft.profile.endpoint().absoluteString) ?? "请输入有效的 HTTPS 地址或本机回环地址。" }
    private var domain: String { (try? draft.profile.endpoint().host) ?? "" }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("翻译服务").font(.headline)
                Spacer()
                Button("新建配置", systemImage: "plus") {
                    draft = ProfileEdit()
                    status = ""
                }
            }
            ForEach(model.prefs.profiles) { profile in
                HStack {
                    Image(systemName: profile == model.active ? "checkmark.circle.fill" : "circle").foregroundStyle(
                        Color.ink)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: profile.displayName).fontWeight(.medium).lineLimit(1)
                        Text(verbatim: profile.model).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("编辑") { load(profile, copy: false) }
                    Button("复制配置") { load(profile, copy: true) }
                    GlyphButton("trash", "删除") { deleting = profile }
                }.paper(10)
            }
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text("Chat Completions").fontWeight(.semibold)
                    Spacer()
                    Menu("智谱预设") {
                        Button("标准 API") {
                            draft = ProfileEdit()
                            status = ""
                        }
                        Button("Coding Plan") {
                            draft = ProfileEdit(profile: .codingPlan)
                            status = ""
                        }
                    }.fixedSize()
                }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        Text("名称")
                        TextField("服务名称", text: $draft.profile.name)
                    }
                    GridRow {
                        Text("Base URL")
                        TextField(
                            "https://…", text: Binding(get: { draft.profile.baseURL }, set: { draft.updateURL($0) }))
                    }
                    GridRow {
                        Text("Model ID")
                        TextField("模型编号", text: $draft.profile.model)
                    }
                    GridRow {
                        Text("API Key")
                        SecureField("保存在系统钥匙串，本机服务可留空", text: $draft.secret)
                    }
                }.textFieldStyle(.roundedBorder)
                Text(verbatim: "请求地址  " + address).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Divider()
                if address == "https://open.bigmodel.cn/api/paas/v4/chat/completions" {
                    HStack {
                        Text("智谱标准 API · Bearer 认证").foregroundStyle(.secondary)
                        Spacer()
                        Link(
                            "密钥类型说明",
                            destination: URL(
                                string: "https://docs.bigmodel.cn/cn/coding-plan/notice/api-key-management")!)
                    }.font(.callout)
                }
                if address == "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions" {
                    Text("Coding Plan 专用接口。套餐受支持工具范围限制，服务可能拒绝请求。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text("测试只向上方地址发送 “I need a hint.”。更改地址会清空密钥栏。")
                    .font(.callout).foregroundStyle(.secondary)
                if !status.isEmpty {
                    Text(verbatim: status).foregroundStyle(draft.verified ? Color.ink : .secondary).textSelection(
                        .enabled)
                }
                HStack {
                    Button("测试连接") { test() }.disabled(domain.isEmpty || draft.profile.model.isEmpty)
                    if testing { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("保存为测试") {
                        savingTrial = true
                        confirming = true
                    }.disabled(domain.isEmpty || draft.profile.name.isEmpty || draft.profile.model.isEmpty)
                    Button("保存并启用") {
                        savingTrial = false
                        confirming = true
                    }.buttonStyle(.borderedProminent)
                        .disabled(
                            !draft.verified
                                || draft.profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.paper()
            Text("自动翻译会把识别出的回复正文和你在随译中输入的待译草稿发给当前翻译服务。可分别在「跟随应用」和「偏好设置」关闭。已发出的请求即使取消也可能产生费用。")
                .foregroundStyle(.secondary).lineSpacing(4)
            Text("本次运行用量  \(model.tokens) tokens").font(.callout).foregroundStyle(.secondary)
        }.disabled(testing)
            .onAppear {
                if let active = model.active, active.isTestOnly { load(active, copy: false) }
            }
            .onChange(of: draft.verified) { _, valid in
                if !valid && !draft.secret.isEmpty { status = "" }
            }
            .onDisappear {
                task?.cancel()
                draft.secret = ""
            }
            .alert(savingTrial ? "保存并选择手动测试配置？" : "启用翻译服务", isPresented: $confirming) {
                Button(savingTrial ? "保存为测试" : "启用") {
                    do {
                        try model.save(draft, testOnly: savingTrial)
                        if let profile = model.active { draft.profile = profile }
                        if !savingTrial { draft.secret = "" }
                        status = savingTrial ? "已保存，连接未验证。现在可以手动翻译或重新测试连接。" : "已启用。切回随译开始翻译。"
                    } catch { status = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: {
                if savingTrial {
                    Text("密钥保存在系统钥匙串。只有手动操作才会向 \(domain) 发起请求。测试通过并正式启用前，自动跟随和草稿自动翻译均停用。")
                } else {
                    Text("之后的翻译将发送到 \(domain)。已显示的段落不会自动重发。")
                }
            }
            .alert(
                "删除此配置和密钥？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { profile in
                Button("删除", role: .destructive) {
                    do {
                        try model.delete(profile)
                        draft = ProfileEdit()
                        status = ""
                    } catch { status = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            }
    }

    func load(_ profile: ModelProfile, copy: Bool) {
        do {
            var fresh = profile
            if copy {
                fresh.id = UUID()
                fresh.name += " 副本"
                fresh.revision = 0
            }
            draft = ProfileEdit(profile: fresh, secret: try KeyVault.read(for: profile) ?? "")
            status = ""
        } catch { status = error.localizedDescription }
    }

    func test() {
        testing = true
        status = ""
        draft.verified = false
        let submitted = draft
        task = Task {
            defer { testing = false }
            do {
                let result = try await model.engine.test(profile: submitted.profile, key: submitted.secret)
                guard !Task.isCancelled, submitted.profile == draft.profile, submitted.secret == draft.secret else {
                    return
                }
                model.record(result)
                draft.verified = result.valid
                status = "\(domain) · \(result.milliseconds) ms\n\(result.text)"
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
}

private struct WindowSettings: View {
    @ObservedObject var model: AppModel
    @State private var trusted = DesktopAccess.trusted
    @State private var recording = RegionReader.hasPermission
    @State private var continuous = false
    @State private var previewText = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            inlineSection
            Text("选择聊天窗口").font(.headline)
            Text("先在本机预览，仅在内容确属助手回复时启用跟随。无法确认角色时，请用手动模式。")
                .foregroundStyle(.secondary).lineSpacing(4)
            HStack {
                Text(trusted ? "辅助功能已授权" : "辅助功能未授权")
                Spacer()
                if !trusted {
                    Button("请求辅助功能权限") {
                        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
                    }
                }
                Button("刷新窗口", systemImage: "arrow.clockwise") { refresh() }
            }
            Picker("跟随方式", selection: Binding(get: { model.prefs.pinned }, set: { model.pin($0) })) {
                Text("跟随前台").tag(DesktopClient?.none)
                ForEach(DesktopClient.allCases.filter { model.selected[$0] != nil }, id: \.self) { client in
                    Text("固定 \(client.name) 当前窗口").tag(Optional(client))
                }
            }
            ForEach(DesktopClient.allCases, id: \.self) { client in
                clientRow(client)
            }
            if model.inspecting { ProgressView("正在本地检查…").controlSize(.small) }
            if let message = model.linkMessage { Text(verbatim: message).foregroundStyle(.secondary) }
            if let preview = model.preview { previewView(preview) }
            if model.region != nil {
                Button("停止区域跟随") {
                    model.stopRegion()
                    model.invalidate()
                }
            }
            Divider()
            HStack {
                Label("区域识别", systemImage: "viewfinder")
                Spacer()
                if recording {
                    Text("已允许屏幕录制").foregroundStyle(.secondary)
                } else {
                    Button("请求屏幕录制权限") { recording = RegionReader.requestPermission() }
                }
            }
            Text("仅在点击框选后，处理所选单个窗口内的可见范围。图像只在本机识字，不保存。框选时避开自己的消息、代码和敏感文字。若想持续跟随，请包含单独一行的助手名称。")
                .font(.callout).foregroundStyle(.secondary).lineSpacing(4)
        }.onAppear { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
    }

    func refresh() {
        trusted = DesktopAccess.trusted
        recording = RegionReader.hasPermission
        Task { for client in model.prefs.clients { await model.refreshWindows(client) } }
    }

    private var inlineSection: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("在聊天窗口内翻译").font(.headline)
            ForEach(DesktopClient.allCases, id: \.self) { client in
                Toggle(
                    client.name,
                    isOn: Binding(
                        get: { model.inlineClients.contains(client) }, set: { model.setInline(client, $0) }))
            }
            Picker("显示方式", selection: $model.inlineStyle) {
                ForEach(InlineStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).disabled(model.inlineClients.isEmpty)
            if !model.inlineClients.isEmpty,
                let blocker = recording ? model.inlineBlocker : InlineMode.permissionHint
            {
                Text(verbatim: blocker).foregroundStyle(.orange)
            }
            Text(
                "双语对照：中文在上，英文在下。全部中文、全部英文：译文直接换到原文的位置，格式不变。聊天窗口顶部的小开关也能随时切换。窗口在前台时，画面在本机识字，可见的双方消息会发送到\(destination)翻译。代码、侧栏、输入框和疑似密钥不发送。"
            ).font(.callout).foregroundStyle(.secondary).lineSpacing(4)
        }.paper()
    }

    private var destination: String {
        model.active.flatMap { try? $0.endpoint().host }.map { " \($0) " } ?? "当前翻译服务"
    }

    func clientRow(_ client: DesktopClient) -> some View {
        let linked = model.prefs.clients.contains(client)
        let choices = model.windows[client] ?? []
        let picked = model.selected[client]
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Toggle(
                    client.name,
                    isOn: Binding(
                        get: { linked },
                        set: { on in
                            if on {
                                model.prefs.clients.insert(client)
                                Task { await model.refreshWindows(client) }
                            } else {
                                model.resetConnection(client)
                                model.prefs.clients.remove(client)
                                model.windows[client] = nil
                                if model.prefs.pinned == client { model.pin(nil) }
                            }
                        })
                ).fontWeight(.medium)
                Spacer()
                if model.prefs.approved.contains(client) {
                    Button("关闭自动跟随") { model.resetConnection(client) }
                } else {
                    Text("手动模式").foregroundStyle(.secondary).font(.callout)
                }
            }
            if linked {
                if choices.isEmpty {
                    Text("未找到窗口，请先打开 \(client.name) 的对话并刷新。").foregroundStyle(.secondary)
                } else {
                    Picker(
                        "窗口",
                        selection: Binding(
                            get: { choices.first { $0.id == picked?.id }?.id ?? "" },
                            set: { id in
                                if let window = choices.first(where: { $0.id == id }) { model.select(window) }
                            })
                    ) {
                        Text("请选择聊天窗口").tag("")
                        ForEach(Array(choices.enumerated()), id: \.element.id) { index, window in
                            Text(verbatim: "\(index + 1) · \(window.title.prefix(48))").tag(window.id)
                        }
                    }.lineLimit(1)
                    if let window = choices.first(where: { $0.id == picked?.id }) {
                        HStack {
                            Button("预览回复") { model.inspect(window) }.disabled(!trusted)
                            Button("读取选区") { model.inspect(window, selection: true) }.disabled(!trusted)
                            Button("框选回复区") { model.beginArea(window) }.disabled(!recording)
                        }.disabled(model.inspecting || window.isMinimized)
                        if window.windowID == nil || window.isMinimized {
                            Text("请先恢复目标窗口，确保完整可见后刷新。").font(.caption).foregroundStyle(.secondary)
                        }
                        if client == .claude && trusted {
                            Button("启用 Claude 文字辅助") {
                                do {
                                    try DesktopAccess.enableTextAccess(window)
                                    model.linkMessage = "已请求客户端公开文字，请稍后重新预览。"
                                } catch { model.linkMessage = error.localizedDescription }
                            }.buttonStyle(.link)
                        }
                    }
                }
            }
        }.paper()
    }

    func previewView(_ preview: Preview) -> some View {
        let sensitive = TextSafety.isSensitive(previewText)
        let eligible =
            !model.testingOnly && (preview.snapshot != nil || preview.area != nil) && previewText == preview.text
            && !sensitive
        return VStack(alignment: .leading, spacing: 10) {
            Text("本地预览 · \(preview.window.client.name) · \(preview.source)").fontWeight(.semibold)
            TextEditor(text: $previewText).font(.body).frame(height: 105)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.rule))
            Text(preview.snapshot?.canFill == true ? "检测到空输入框，填入前将再次核对。" : "未确认安全写入条件，仅提供复制。")
                .font(.callout).foregroundStyle(.secondary)
            if let warning = preview.warning { Text(warning).foregroundStyle(.orange) }
            if sensitive { Text("检测到疑似凭据，请先删减。").foregroundStyle(.orange) }
            if eligible && model.active != nil {
                Toggle(preview.area == nil ? "仅含助手回复，允许自动跟随" : "仅含助手回复，持续跟随此区域", isOn: $continuous)
            }
            if let active = model.active {
                Text("确认后，译文请求将发往 \((try? active.endpoint().host) ?? "")。持续识别可能包含区域内新出现的文字。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("请先配置翻译模型。").foregroundStyle(.secondary)
            }
            HStack {
                Button("取消") {
                    model.preview = nil
                    model.reader.cancel()
                }
                Spacer()
                Button(continuous && eligible ? "确认并跟随" : "确认这一次") {
                    if previewText != preview.text { model.preview?.text = previewText }
                    model.usePreview(follow: continuous && eligible)
                }.buttonStyle(.borderedProminent)
                    .disabled(
                        sensitive || previewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || model.active == nil)
            }
        }.paper().onAppear {
            previewText = preview.text
            continuous = false
        }
        .onChange(of: preview.text) { _, next in
            previewText = next
            continuous = false
        }
    }
}

private struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var loginMessage = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("阅读与写作").font(.headline)
            Picker("阅读模式", selection: $model.prefs.readMode) {
                ForEach(ReadMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if model.testingOnly { Text("未验证的测试配置仅允许手动翻译。").foregroundStyle(.secondary) }
            Toggle("停笔 0.8 秒后自动翻译中文或混合草稿", isOn: $model.prefs.autoDraft)
                .disabled(model.testingOnly)
                .onChange(of: model.prefs.autoDraft) { _, on in if !on { model.stopWriting() } }
            Text("开启后，待译草稿会发送到当前翻译服务。纯英文只在你点「帮我改」时修订，手改后的结果会保留。")
                .foregroundStyle(.secondary).lineSpacing(4)
            Divider()
            Text("窗口与启动").font(.headline)
            HStack {
                Text("唤出写作")
                Spacer()
                Text("⌥  ⇧").font(.headline)
                Picker("", selection: $model.prefs.shortcut) {
                    ForEach("ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init), id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 65)
                    .onChange(of: model.prefs.shortcut) { _, _ in model.refreshHotkey() }
            }
            if let reason = model.shortcutError { Text(reason).foregroundStyle(.orange) }
            Text("⌘ Enter 执行面板主操作，Enter 换行，Esc 收起。").foregroundStyle(.secondary)
            Toggle("启动时收进菜单栏", isOn: $model.prefs.startHidden)
            Toggle(
                "登录时打开随译",
                isOn: Binding(
                    get: { login },
                    set: { value in
                        do {
                            if value {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                            login = SMAppService.mainApp.status == .enabled
                            loginMessage = value && !login ? "请在系统设置的登录项中允许随译。" : ""
                        } catch { loginMessage = error.localizedDescription }
                    }))
            if !loginMessage.isEmpty { Text(loginMessage).foregroundStyle(.secondary) }
            Divider()
            Text("聊天正文、草稿和翻译缓存仅保留在内存中。退出后清空。随译不监听剪贴板，也不会替你发送消息。")
                .foregroundStyle(.secondary).lineSpacing(5)
        }
    }
}
