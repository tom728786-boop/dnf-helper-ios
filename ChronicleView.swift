// 编年史界面

import SwiftUI

struct ChronicleView: View {
    @EnvironmentObject var chronicleStore: ChronicleStore
    @StateObject private var runner = ChronicleRunner()
    @State private var showEditor = false
    @State private var showSelfTest = false
    @State private var editing = ChronicleAPI.Credentials()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    credCard
                    if let info = runner.topInfo { statusCard(info) }
                    controlsCard
                    actionButtons
                    if !runner.logs.isEmpty { logCard }
                }
                .padding(.vertical, 8)
            }
            .navigationTitle("编年史")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button {
                            showSelfTest = true
                        } label: {
                            Label("签名自检", systemImage: "checkmark.shield")
                        }
                        Button { runner.clear() } label: {
                            Label("清空日志", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showSelfTest) {
                ChronicleSelfTestView()
            }
            .sheet(isPresented: $showEditor) {
                ChronicleCredEditor(cred: editing) { saved in
                    chronicleStore.save(saved)
                    editing = saved
                }
            }
            .onAppear {
                editing = chronicleStore.cred
            }
        }
    }

    // MARK: - 凭据卡

    private var credCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "person.text.rectangle")
                    .foregroundColor(.accentColor)
                Text("助手凭据")
                    .font(.headline)
                Spacer()
                Button("编辑") { showEditor = true }
                    .font(.subheadline)
            }

            Divider()

            if chronicleStore.cred.canQuery {
                infoRow("userId", chronicleStore.cred.userId)
                infoRow("token", chronicleStore.cred.token.isEmpty ? "未填" : "已填 \(chronicleStore.cred.token.count) 位")
                infoRow("uniqueRoleId", chronicleStore.cred.uniqueRoleId.isEmpty ? "未填" : chronicleStore.cred.uniqueRoleId)
                infoRow("uin", chronicleStore.cred.uin)

                let missing = missingForAward
                if !missing.isEmpty {
                    Text("领等级奖励还缺：\(missing)")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("还没配凭据")
                        .font(.subheadline)
                        .foregroundColor(.orange)
                    Text("需要从 DNF 助手编年史页面抓一次参数。点右上「编辑」填进去。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding()
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    private var missingForAward: String {
        var m: [String] = []
        let c = chronicleStore.cred
        if c.token.isEmpty { m.append("token") }
        if c.uniqueRoleId.isEmpty { m.append("uniqueRoleId") }
        if c.appOpenid.isEmpty || c.accessToken.isEmpty { m.append("openid/access_token") }
        return m.joined(separator: "、")
    }

    private func infoRow(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.caption).foregroundColor(.secondary).frame(width: 92, alignment: .leading)
            Text(v.isEmpty ? "—" : v)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 状态

    private func statusCard(_ info: ChronicleClient.TopInfo) -> some View {
        HStack(spacing: 0) {
            statItem("等级", "\(info.level)", .green)
            Divider().frame(height: 30)
            statItem("经验", "\(info.exp)", .blue)
            Divider().frame(height: 30)
            statItem("年史碎片", "\(info.point)", .orange)
        }
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    private func statItem(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title3).fontWeight(.semibold).foregroundColor(color)
            Text(title).font(.caption2).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 开关

    private var controlsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("执行项").font(.headline)
            toggle("上报任务行为", $runner.doTasks)
            toggle("领取任务经验", $runner.doTaskExp)
            toggle("连续签到奖励", $runner.doSign)
            toggle("等级奖励（含搭档）", $runner.doBasic)
            toggle("碎片抽奖", $runner.doLottery)
        }
        .padding()
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    private func toggle(_ title: String, _ binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding)
            .font(.subheadline)
    }

    // MARK: - 按钮

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                if runner.running {
                    runner.cancel()
                } else {
                    runner.run(cred: chronicleStore.cred)
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: runner.running ? "stop.circle.fill" : "play.circle.fill")
                    Text(runner.running ? (runner.currentStep.isEmpty ? "运行中…" : runner.currentStep) : "开始")
                        .fontWeight(.bold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(runner.running ? Color.red.opacity(0.85) : Color.green.opacity(0.85))
                .foregroundColor(.white)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(!runner.running && !chronicleStore.cred.canQuery)

            if runner.running {
                ProgressView()
                    .progressViewStyle(.linear)
                    .padding(.horizontal)
            }
        }
        .padding(.horizontal)
    }

    // MARK: - 日志

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("日志").font(.headline)
            ForEach(runner.logs.suffix(40)) { line in
                HStack(alignment: .top, spacing: 6) {
                    Text(ChronicleRunner.timeString(line.time))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text(line.text)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(color(line.level))
                    Spacer(minLength: 0)
                }
            }
        }
        .padding()
        .background(Color.black.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    private func color(_ l: ChronicleRunner.LogLine.Level) -> Color {
        switch l {
        case .info: return .primary
        case .ok: return .green
        case .warn: return .yellow
        case .error: return .red
        }
    }
}

// MARK: - 签名自检页

struct ChronicleSelfTestView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ChronicleSelfTest.Item] = []
    @State private var ran = false

    var body: some View {
        NavigationStack {
            List {
                if !ran {
                    Section {
                        Button {
                            items = ChronicleSelfTest.run()
                            ran = true
                        } label: {
                            Label("开始自检", systemImage: "play.fill")
                        }
                    } footer: {
                        Text("离线验证编年史签名：编码规则、参数排序、HMAC-SHA1 输出。全绿说明签名链路正确。")
                    }
                } else {
                    Section {
                        let pass = items.filter { $0.passed }.count
                        HStack {
                            Text(pass == items.count ? "全部通过" : "有失败项")
                                .font(.headline)
                                .foregroundColor(pass == items.count ? .green : .orange)
                            Spacer()
                            Text("\(pass) / \(items.count)").foregroundColor(.secondary)
                        }
                    }

                    Section("明细") {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundColor(item.passed ? .green : .red)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name).font(.subheadline)
                                    Text(item.detail)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }

                    Section {
                        Button("重新运行") {
                            items = ChronicleSelfTest.run()
                        }
                    }
                }
            }
            .navigationTitle("签名自检")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 凭据编辑

struct ChronicleCredEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ChronicleAPI.Credentials
    @State private var pasteText = ""
    @State private var parsedMsg: String?

    let onSave: (ChronicleAPI.Credentials) -> Void

    init(cred: ChronicleAPI.Credentials, onSave: @escaping (ChronicleAPI.Credentials) -> Void) {
        _draft = State(initialValue: cred)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $pasteText)
                        .frame(minHeight: 90)
                        .font(.system(size: 11, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        if let s = UIPasteboard.general.string {
                            pasteText = s
                            parse()
                        }
                    } label: {
                        Label("从剪贴板读取", systemImage: "doc.on.clipboard")
                    }
                    Button("解析填入") { parse() }
                        .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let m = parsedMsg {
                        Text(m).font(.caption).foregroundColor(m.contains("失败") ? .orange : .green)
                    }
                } header: {
                    Text("粘贴编年史 URL 或参数")
                } footer: {
                    Text("把 DNF 助手编年史页面的请求 URL 整段粘进来（含 userId / token / uniqueRoleId / uin 等），自动解析。")
                }

                Section("必填") {
                    field("userId（助手社区 ID）", $draft.userId)
                    field("token", $draft.token)
                    field("uin（QQ 号，不带 o）", $draft.uin)
                }

                Section {
                    field("uniqueRoleId", $draft.uniqueRoleId)
                    field("sPartition（区服 ID）", $draft.sPartition)
                    field("sRoleId（角色 ID）", $draft.sRoleId)
                } header: {
                    Text("领等级奖励需要")
                } footer: {
                    Text("sPartition / sRoleId 是道聚城绑定的 DNF 角色，从编年史请求里也能拿到。")
                }

                Section {
                    field("appOpenid", $draft.appOpenid)
                    field("accessToken", $draft.accessToken)
                } header: {
                    Text("兑换/签到需要（心悦登录态）")
                } footer: {
                    Text("不填的话，签到和兑换会跳过，任务经验和等级奖励仍能领。")
                }
            }
            .navigationTitle("编年史凭据")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(draft.userId.isEmpty || draft.uin.isEmpty)
                }
            }
        }
    }

    private func field(_ title: String, _ binding: Binding<String>) -> some View {
        TextField(title, text: binding)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.system(size: 12, design: .monospaced))
    }

    private func parse() {
        let r = ChronicleURLParser.parse(pasteText)
        if r.found.isEmpty {
            parsedMsg = "解析失败：没识别到已知参数"
            return
        }
        if !r.cred.userId.isEmpty { draft.userId = r.cred.userId }
        if !r.cred.token.isEmpty { draft.token = r.cred.token }
        if !r.cred.uniqueRoleId.isEmpty { draft.uniqueRoleId = r.cred.uniqueRoleId }
        if !r.cred.uin.isEmpty { draft.uin = r.cred.uin }
        if !r.cred.sPartition.isEmpty { draft.sPartition = r.cred.sPartition }
        if !r.cred.sRoleId.isEmpty { draft.sRoleId = r.cred.sRoleId }
        if !r.cred.appOpenid.isEmpty { draft.appOpenid = r.cred.appOpenid }
        if !r.cred.accessToken.isEmpty { draft.accessToken = r.cred.accessToken }
        parsedMsg = "已识别：\(r.found.joined(separator: "、"))"
    }
}
