import SwiftUI

@main
@MainActor
struct DnfHelperApp: App {
    @StateObject private var store = AccountStore.shared
    @StateObject private var runner = ActivityRunner()
    @StateObject private var settings = SettingsStore.shared
    @StateObject private var chronicle = ChronicleStore.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(runner)
                .environmentObject(settings)
                .environmentObject(chronicle)
                .preferredColorScheme(.dark)
        }
    }
}

@MainActor
struct ContentView: View {
    @EnvironmentObject var store: AccountStore
    @EnvironmentObject var runner: ActivityRunner
    @EnvironmentObject var settings: SettingsStore

    @State private var editing: Account?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    var body: some View {
        TabView {
            runTab.tabItem { Label("运行", systemImage: "play.circle.fill") }
            ChronicleView().tabItem { Label("编年史", systemImage: "book.closed.fill") }
            accountsTab.tabItem { Label("账号", systemImage: "person.2.fill") }
            settingsTab.tabItem { Label("设置", systemImage: "slider.horizontal.3") }
            toolsTab.tabItem { Label("工具", systemImage: "wrench.and.screwdriver.fill") }
            logTab.tabItem { Label("日志", systemImage: "text.alignleft") }
        }
        .sheet(item: $editing) { acc in
            AccountEditor(account: acc) { saved in
                store.save(saved)
            }
        }
    }

    // MARK: - 运行

    private var runTab: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statusCard
                    mainButton
                    if !runner.results.isEmpty { resultCard }
                    if !runner.logs.isEmpty { recentLog }
                }
                .padding(.vertical, 8)
            }
            .navigationTitle("蚊子腿")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        runner.clear()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(runner.logs.isEmpty && runner.results.isEmpty)
                }
            }
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(runner.isRunning ? Color.green : Color.gray)
                    .frame(width: 10, height: 10)
                Text(runner.isRunning ? (runner.currentTask.isEmpty ? "运行中…" : runner.currentTask) : "空闲")
                    .font(.headline)
                Spacer()
                if runner.isRunning {
                    Text("\(Int(runner.progress * 100))%")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            if runner.isRunning {
                ProgressView(value: runner.progress)
                    .progressViewStyle(.linear)
            }

            Divider()

            HStack {
                Text("可用账号")
                    .font(.subheadline)
                Spacer()
                Text("\(store.accounts.filter { $0.isValid }.count) / \(store.accounts.count)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            if store.accounts.filter({ $0.isValid }).isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text("还没有可用的账号。切到「账号」页添加，需要 uin 和 skey；道聚城功能还要 openid 和 access_token。")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }
        }
        .padding()
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    private var mainButton: some View {
        Button {
            if runner.isRunning {
                runner.cancel()
            } else {
                runner.run(accounts: store.accounts.filter { $0.isValid }, settings: settings)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: runner.isRunning ? "stop.circle.fill" : "play.circle.fill")
                Text(runner.isRunning ? "停止" : "开始运行")
                    .fontWeight(.bold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(runner.isRunning ? Color.red.opacity(0.85) : Color.green.opacity(0.85))
            .foregroundColor(.white)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .padding(.horizontal)
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本次结果")
                .font(.headline)
            ForEach(runner.results) { r in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.accountName).font(.subheadline)
                        if !r.note.isEmpty {
                            Text(r.note).font(.caption2).foregroundColor(.orange)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("+\(r.beansGained) 聚豆").font(.caption).foregroundColor(.green)
                        Text("成功 \(r.successCount) / 失败 \(r.failCount)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)
                if r.id != runner.results.last?.id { Divider() }
            }
        }
        .padding()
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    private var recentLog: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("最近日志").font(.headline)
            ForEach(runner.logs.suffix(25)) { line in
                HStack(alignment: .top, spacing: 6) {
                    Text(Self.timeFormatter.string(from: line.time))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                    Text(line.text)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(color(for: line.level))
                    Spacer(minLength: 0)
                }
            }
        }
        .padding()
        .background(Color.black.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal)
    }

    private func color(for level: ActivityRunner.LogLine.Level) -> Color {
        switch level {
        case .info: return .primary
        case .ok: return .green
        case .warn: return .yellow
        case .error: return .red
        }
    }

    // MARK: - 账号

    private var accountsTab: some View {
        NavigationStack {
            List {
                if store.accounts.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "person.badge.plus")
                                .font(.system(size: 36))
                                .foregroundColor(.secondary)
                            Text("还没有账号")
                                .font(.headline)
                            Text("点右上角 + 添加账号，进去后点「用 QQ 登录」\n一次登录就能自动填好全部四项凭据。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    }
                } else {
                    Section {
                        ForEach(store.accounts) { acc in
                            Button {
                                editing = acc
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(acc.name)
                                            .font(.headline)
                                            .foregroundColor(.primary)
                                        Text(acc.qq)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        HStack(spacing: 6) {
                                            badge(acc.isValid ? "基本信息" : "缺 uin/skey",
                                                  ok: acc.isValid)
                                            badge(acc.hasQC ? "QC 登录态" : "缺 openid",
                                                  ok: acc.hasQC)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .onDelete { idx in
                            for i in idx { store.delete(store.accounts[i]) }
                        }
                    } footer: {
                        Text("左滑删除。凭据只存在本机 Keychain，不会上传到任何地方。")
                    }
                }
            }
            .navigationTitle("账号")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        var a = Account()
                        a.name = "账号 \(store.accounts.count + 1)"
                        a.ensureDeviceID()
                        editing = a
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
    }

    private func badge(_ text: String, ok: Bool) -> some View {
        Text(text)
            .font(.system(size: 9))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(ok ? Color.green.opacity(0.2) : Color.orange.opacity(0.2))
            .foregroundColor(ok ? .green : .orange)
            .clipShape(Capsule())
    }

    // MARK: - 设置

    private var settingsTab: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("请求间隔")
                            Spacer()
                            Text(String(format: "%.1f 秒", settings.requestIntervalSec))
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $settings.requestIntervalSec, in: 0.5...5.0, step: 0.1)
                    }
                } header: {
                    Text("请求节奏")
                } footer: {
                    Text("腾讯接口有频率限制，间隔太短会漏奖。默认 1.5 秒，追求稳妥可以调到 2–3 秒。")
                }

                Section {
                    Toggle("道聚城签到", isOn: $settings.signInEnabled)
                    Toggle("道聚城每日任务领奖", isOn: $settings.tasksEnabled)
                } header: {
                    Text("道聚城功能")
                } footer: {
                    Text("两个都关掉后就不碰道聚城接口，只跑下面的短期活动。任务领奖需要 openid / access_token。")
                }

                Section {
                    ForEach(Endpoint.activities, id: \.name) { act in
                        Toggle(isOn: Binding(
                            get: { settings.isOn(act.name) },
                            set: { settings.setOn(act.name, $0) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(act.name)
                                Text("至 \(act.endTime) · \(act.flows.count) 项")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("短期活动")
                } footer: {
                    Text("活动到期后对应 flow 会失效，日志里会提示「该 flow 已失效，跳过」。")
                }

                Section {
                    Button("全选所有活动") {
                        settings.enabledActivities = Set(Endpoint.activities.map { $0.name })
                    }
                    Button("全部取消") {
                        settings.enabledActivities = []
                    }
                }
            }
            .navigationTitle("设置")
        }
    }

    // MARK: - 工具

    private var toolsTab: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        SelfTestView()
                    } label: {
                        Label("运行自检", systemImage: "checkmark.shield")
                    }
                    NavigationLink {
                        AboutView()
                    } label: {
                        Label("活动清单与说明", systemImage: "list.bullet.rectangle")
                    }
                } header: {
                    Text("诊断")
                } footer: {
                    Text("自检完全离线，验证签名算法、公钥、活动表是否正常。装完先跑一遍。")
                }

                Section("当前构建") {
                    row("版本", "1.0.0")
                    row("客户端标识", "appVersion \(Endpoint.appVersion)")
                    row("sVersionName", Endpoint.sVersionName)
                    row("安装方式", "TrollStore")
                }
            }
            .navigationTitle("工具")
        }
    }

    private func row(_ t: String, _ v: String) -> some View {
        HStack {
            Text(t)
            Spacer()
            Text(v).foregroundColor(.secondary).font(.subheadline)
        }
    }

    // MARK: - 日志

    private var logTab: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(runner.logs) { line in
                        HStack(alignment: .top, spacing: 6) {
                            Text(Self.timeFormatter.string(from: line.time))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                            Text(line.text)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(color(for: line.level))
                            Spacer(minLength: 0)
                        }
                    }
                    if runner.logs.isEmpty {
                        Text("暂无日志")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                    }
                }
                .padding()
            }
            .background(Color.black.opacity(0.4))
            .navigationTitle("完整日志")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { runner.clear() } label: { Image(systemName: "trash") }
                }
            }
        }
    }
}

// MARK: - 自检页

struct SelfTestView: View {
    @State private var items: [SelfTest.Item] = []
    @State private var ran = false

    var body: some View {
        List {
            if !ran {
                Section {
                    Button {
                        items = SelfTest.runLocal()
                        ran = true
                    } label: {
                        Label("开始自检", systemImage: "play.fill")
                    }
                } footer: {
                    Text("离线校验：AES 已知向量、RSA 公钥、签名一致性、g_tk、deviceID、活动表、编码规则。")
                }
            } else {
                Section {
                    let pass = items.filter { $0.passed }.count
                    HStack {
                        Text(pass == items.count ? "全部通过" : "有失败项")
                            .font(.headline)
                            .foregroundColor(pass == items.count ? .green : .orange)
                        Spacer()
                        Text("\(pass) / \(items.count)")
                            .foregroundColor(.secondary)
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
                        items = SelfTest.runLocal()
                    }
                }
            }
        }
        .navigationTitle("自检")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 关于

struct AboutView: View {
    var body: some View {
        List {
            Section("活动清单") {
                ForEach(Endpoint.activities, id: \.name) { act in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(act.name).font(.subheadline).fontWeight(.bold)
                        Text("actId \(act.actId) · 至 \(act.endTime)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(act.flows.map { $0.desc }.joined(separator: "、"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("凭据怎么拿") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("uin").font(.caption).fontWeight(.bold)
                    Text("QQ 号前面加 o，如 o123456789")
                        .font(.caption2).foregroundColor(.secondary)

                    Text("skey").font(.caption).fontWeight(.bold).padding(.top, 4)
                    Text("浏览器登录 daoju.qq.com，F12 → Application → Cookies 找 skey")
                        .font(.caption2).foregroundColor(.secondary)

                    Text("openid / access_token").font(.caption).fontWeight(.bold).padding(.top, 4)
                    Text("道聚城 App 的 QC 登录态，抓包获取。用于聚豆查询和签到接口")
                        .font(.caption2).foregroundColor(.secondary)
                }
            }

            Section("过期了怎么办") {
                Text("skey 和 access_token 大约 1 天过期。日志出现 ret=-990301（登录态无效）或 -9908（手Q互联校验失败）就是过期了，重新抓一次填进来即可，不用重装 App。")
                    .font(.caption)
            }

            Section("说明") {
                Text("本 App 只处理你自己账号的签到与领奖请求，等价于手动点页面。凭据仅存本机 Keychain，无任何上报。")
                    .font(.caption)
            }
        }
        .navigationTitle("说明")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 账号编辑

struct AccountEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Account
    @State private var showSkey = false
    @State private var showLogin = false
    @State private var showPaste = false
    private let onSave: (Account) -> Void

    init(account: Account, onSave: @escaping (Account) -> Void) {
        _draft = State(initialValue: account)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showLogin = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("网页登录")
                                    .fontWeight(.semibold)
                                    .foregroundColor(.primary)
                                Text("App 内打开道聚城登录页，登录后自动抓取凭据")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    }

                    Button {
                        showPaste = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.title3)
                                .foregroundColor(.accentColor)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("粘贴 cookie")
                                    .fontWeight(.semibold)
                                    .foregroundColor(.primary)
                                Text("最稳。把手机上抓到的 cookie 整段粘进来，自动识别四项")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("快速填入")
                } footer: {
                    Text("凭据只留在本机 Keychain，不会上传到任何地方。")
                }

                Section {
                    TextField("账号名", text: $draft.name)
                    TextField("uin（形如 o123456789）", text: $draft.uin)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("基本信息")
                } footer: {
                    Text("QQ 号前面加一个字母 o。这是腾讯 cookie 里的 uin 格式。")
                }

                Section {
                    HStack {
                        if showSkey {
                            TextField("skey", text: $draft.skey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("skey", text: $draft.skey)
                        }
                        Button {
                            showSkey.toggle()
                        } label: {
                            Image(systemName: showSkey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text("skey（必填）")
                } footer: {
                    Text("用上面的 QQ 登录会自动填好。手动填的话：浏览器登录 daoju.qq.com 后，F12 → Application → Cookies 里的 skey。约 1 天过期。")
                }

                Section {
                    TextField("openid", text: $draft.openid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("access_token", text: $draft.accessToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("QC 登录态（道聚城功能需要）")
                } footer: {
                    Text("用上面的 QQ 登录会自动填好，不需要抓包。不填的话，聚豆查询和签到会跳过，但短期活动仍能正常跑。")
                }

                Section {
                    TextField("deviceID", text: $draft.deviceID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 11, design: .monospaced))
                    Button("重新生成 deviceID") {
                        draft.deviceID = Account.newDeviceID()
                    }
                } header: {
                    Text("设备标识")
                } footer: {
                    Text("留空会自动生成。生成后不要改——服务端按它记账，改了历史数据对不上。")
                }

                Section {
                    Button {
                        draft.uin = ""
                        draft.skey = ""
                        draft.openid = ""
                        draft.accessToken = ""
                    } label: {
                        Text("清空所有凭据").foregroundColor(.red)
                    }
                }
            }
            .navigationTitle(draft.name.isEmpty ? "编辑账号" : draft.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var out = draft
                        out.ensureDeviceID()
                        onSave(out)
                        dismiss()
                    }
                    .disabled(draft.uin.isEmpty || draft.skey.isEmpty)
                }
            }
            .sheet(isPresented: $showLogin) {
                LoginSheet { cap in
                    // 只覆盖非空项，保留用户已手填的内容
                    if !cap.uin.isEmpty { draft.uin = cap.uin }
                    if !cap.skey.isEmpty { draft.skey = cap.skey }
                    if !cap.openid.isEmpty { draft.openid = cap.openid }
                    if !cap.accessToken.isEmpty { draft.accessToken = cap.accessToken }
                }
            }
            .sheet(isPresented: $showPaste) {
                PasteImportSheet { cap in
                    if !cap.uin.isEmpty { draft.uin = cap.uin }
                    if !cap.skey.isEmpty { draft.skey = cap.skey }
                    if !cap.openid.isEmpty { draft.openid = cap.openid }
                    if !cap.accessToken.isEmpty { draft.accessToken = cap.accessToken }
                }
            }
        }
    }
}
