import Foundation
import Combine
import Security

// MARK: - 单账号结果（引用类型，避免 async 函数里用 inout）

final class ResultBox {
    var beansGained: Int = 0
    var successCount: Int = 0
    var failCount: Int = 0
    var note: String = ""
}

// MARK: - 运行器

@MainActor
final class ActivityRunner: ObservableObject {

    struct LogLine: Identifiable {
        let id = UUID()
        let time: Date
        let level: Level
        let text: String

        enum Level { case info, ok, warn, error }
    }

    struct AccountResult: Identifiable {
        let id = UUID()
        let accountName: String
        let beansGained: Int
        let successCount: Int
        let failCount: Int
        let note: String
    }

    @Published private(set) var logs: [LogLine] = []
    @Published private(set) var isRunning = false
    @Published private(set) var currentTask = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var results: [AccountResult] = []

    private var task: Task<Void, Never>?

    func log(_ text: String, level: LogLine.Level = .info) {
        logs.append(LogLine(time: Date(), level: level, text: text))
        if logs.count > 1000 {
            logs.removeFirst(logs.count - 1000)
        }
    }

    func clear() {
        logs.removeAll()
        results.removeAll()
        progress = 0
    }

    func cancel() {
        task?.cancel()
        task = nil
        isRunning = false
        currentTask = ""
        log("已取消", level: .warn)
    }

    func run(accounts: [Account], settings: SettingsStore) {
        guard !isRunning else { return }
        guard !accounts.isEmpty else {
            log("没有可用账号，先在「账号」页填 uin 和 skey", level: .error)
            return
        }

        isRunning = true
        progress = 0
        results = []

        let intervalNs = UInt64(max(settings.requestIntervalSec, 0.3) * 1_000_000_000)
        let enabled = settings.enabledActivities
        let doSign = settings.signInEnabled
        let doTasks = settings.tasksEnabled

        task = Task { [weak self] in
            guard let self else { return }

            for (idx, account) in accounts.enumerated() {
                if Task.isCancelled { break }

                self.log("===== [\(idx + 1)/\(accounts.count)] \(account.name) (\(account.qq)) =====", level: .ok)
                let box = ResultBox()

                await self.runOne(
                    account,
                    doSign: doSign,
                    doTasks: doTasks,
                    enabled: enabled,
                    intervalNs: intervalNs,
                    box: box
                )

                self.results.append(AccountResult(
                    accountName: account.name,
                    beansGained: box.beansGained,
                    successCount: box.successCount,
                    failCount: box.failCount,
                    note: box.note
                ))
                self.progress = Double(idx + 1) / Double(accounts.count)
            }

            self.isRunning = false
            self.currentTask = ""

            if !Task.isCancelled {
                let ok = self.results.reduce(0) { $0 + $1.successCount }
                let fail = self.results.reduce(0) { $0 + $1.failCount }
                let beans = self.results.reduce(0) { $0 + $1.beansGained }
                self.log("全部完成：成功 \(ok) 项，失败 \(fail) 项，共获得 \(beans) 聚豆", level: .ok)
            }
        }
    }

    private func runOne(
        _ account: Account,
        doSign: Bool,
        doTasks: Bool,
        enabled: Set<String>,
        intervalNs: UInt64,
        box: ResultBox
    ) async {
        guard account.isValid else {
            log("账号信息不完整（缺 uin 或 skey），跳过", level: .error)
            box.failCount += 1
            box.note = "信息不完整"
            return
        }

        let client = DjcClient(account: account)

        // ---------- 道聚城 ----------
        if doSign || doTasks {
            currentTask = "道聚城"
            log("--- 道聚城 ---", level: .ok)

            if !account.hasQC {
                log("缺少 openid / access_token，道聚城接口无法调用", level: .error)
                log("  这两个值从道聚城 App 的 QC 登录态抓包获取", level: .warn)
                box.failCount += 1
                box.note = "缺 QC 登录态"
            } else {
                try? await client.reportLoginEvent()

                var beforeAllin = 0
                var gotBalance = false

                do {
                    let before = try await client.queryBalance()
                    beforeAllin = before.allin
                    gotBalance = true
                    log("操作前聚豆：累计 \(before.allin)，余额 \(before.balance)")
                } catch {
                    log("查询聚豆余额失败：\(error.localizedDescription)", level: .warn)
                }

                if doSign {
                    do {
                        let lines = try await client.signIn { [weak self] step in
                            Task { @MainActor in self?.currentTask = "道聚城 · \(step)" }
                        }
                        for line in lines {
                            log("  \(line)")
                        }
                        box.successCount += 1
                    } catch {
                        log("签到失败：\(error.localizedDescription)", level: .error)
                        box.failCount += 1
                    }
                    try? await Task.sleep(nanoseconds: intervalNs)
                }

                if doTasks {
                    let okCount = await claimTaskRewards(client: client, intervalNs: intervalNs)
                    box.successCount += okCount
                }

                if gotBalance {
                    do {
                        let after = try await client.queryBalance()
                        let delta = after.allin - beforeAllin
                        log("操作后聚豆：累计 \(after.allin)，余额 \(after.balance)")
                        log("本次获得 \(delta) 聚豆", level: delta > 0 ? .ok : .warn)
                        box.beansGained += delta
                    } catch {
                        log("复查余额失败：\(error.localizedDescription)", level: .warn)
                    }
                }
            }
        }

        // ---------- 短期活动 ----------
        for act in Endpoint.activities {
            if Task.isCancelled { return }
            guard enabled.contains(act.name) else { continue }

            currentTask = act.name
            log("--- \(act.name)（至 \(act.endTime)）---", level: .ok)
            await runIDEActivity(act, client: client, intervalNs: intervalNs, box: box)
            try? await Task.sleep(nanoseconds: intervalNs * 2)
        }
    }

    // MARK: - 道聚城任务领奖

    private func claimTaskRewards(client: DjcClient, intervalNs: UInt64) async -> Int {
        var ok = 0
        for task in Endpoint.djcTaskRewards {
            if Task.isCancelled { return ok }
            do {
                let res = try await client.claimTaskReward(ruleId: task.ruleId)
                let ret = res.iRet ?? -1
                if ret == 0 {
                    log("  ✓ 领奖 \(task.name)", level: .ok)
                    ok += 1
                } else {
                    log("  · \(task.name) 未达成或已领（ret=\(ret)）")
                }
            } catch {
                log("  ✗ \(task.name)：\(error.localizedDescription)", level: .warn)
            }
            try? await Task.sleep(nanoseconds: intervalNs)
        }
        return ok
    }

    // MARK: - IDE 活动

    private func runIDEActivity(
        _ act: Endpoint.Activity,
        client: DjcClient,
        intervalNs: UInt64,
        box: ResultBox
    ) async {
        let meta: DjcClient.IdeMeta
        do {
            meta = try await client.fetchIdeMeta(actId: act.actId)
            log("  网关 \(meta.host)，可用 flow \(meta.flowToToken.count) 个")
        } catch {
            log("  拉取活动信息失败：\(error.localizedDescription)", level: .error)
            box.failCount += 1
            return
        }

        let bindFlow = act.bindQueryFlowId.isEmpty ? meta.bindQueryFlowId : act.bindQueryFlowId
        if !bindFlow.isEmpty, let tok = meta.flowToToken[bindFlow] {
            if let r = try? await client.runIdeFlow(
                host: meta.host, flowId: bindFlow, ideToken: tok, easURL: act.easURL
            ) {
                let jData = r.json?["jData"] as? [String: Any]
                let bindarea = jData?["bindarea"]
                if bindarea == nil || bindarea is NSNull {
                    log("  未绑定大区角色，请先去活动页手动绑定一次", level: .warn)
                } else {
                    log("  已绑定角色")
                }
            }
            try? await Task.sleep(nanoseconds: intervalNs)
        }

        for flow in act.flows {
            if Task.isCancelled { return }
            guard let token = meta.flowToToken[flow.flowId] else {
                log("  \(flow.desc)(\(flow.flowId)) 该 flow 已失效，跳过", level: .warn)
                continue
            }
            await runFlow(flow, host: meta.host, token: token, easURL: act.easURL,
                          client: client, intervalNs: intervalNs, box: box)
        }

        if case let .byLottery(probeFlow, probeField, flowId) = act.repeatBy {
            guard let probeToken = meta.flowToToken[probeFlow],
                  let drawToken = meta.flowToToken[flowId] else {
                log("  抽奖 flow 缺失，跳过", level: .warn)
                return
            }

            let probe = try? await client.runIdeFlow(
                host: meta.host, flowId: probeFlow, ideToken: probeToken, easURL: act.easURL
            )
            let jData = probe?.json?["jData"] as? [String: Any]
            let inner = jData?["result"] as? [String: Any]
            let count = Int("\(inner?[probeField] ?? 0)") ?? 0

            log("  剩余抽奖次数 \(count)")
            guard count > 0 else { return }

            for i in 1...count {
                if Task.isCancelled { return }
                let r = try? await client.runIdeFlow(
                    host: meta.host, flowId: flowId, ideToken: drawToken, easURL: act.easURL
                )
                let ret = r?.iRet ?? -1
                if ret == 0 {
                    log("  \(i)/\(count) 抽奖成功", level: .ok)
                    box.successCount += 1
                } else {
                    log("  \(i)/\(count) 抽奖 ret=\(ret)", level: .warn)
                    box.failCount += 1
                }
                try? await Task.sleep(nanoseconds: intervalNs * 2)
            }
        }
    }

    private func runFlow(
        _ flow: Endpoint.Flow,
        host: String,
        token: String,
        easURL: String,
        client: DjcClient,
        intervalNs: UInt64,
        box: ResultBox
    ) async {
        do {
            let res = try await client.runIdeFlow(
                host: host, flowId: flow.flowId, ideToken: token, easURL: easURL, extra: flow.extra
            )
            let ret = res.iRet ?? -1
            if ret == 0 {
                log("  ✓ \(flow.desc)", level: .ok)
                box.successCount += 1
            } else {
                log("  ✗ \(flow.desc) ret=\(ret) \(res.sMsg)", level: .warn)
                box.failCount += 1
            }
        } catch {
            log("  ✗ \(flow.desc)：\(error.localizedDescription)", level: .error)
            box.failCount += 1
        }
        try? await Task.sleep(nanoseconds: intervalNs)
    }
}

// MARK: - 离线自检

enum SelfTest {

    struct Item {
        let name: String
        let passed: Bool
        let detail: String
    }

    static func runLocal() -> [Item] {
        var items: [Item] = []

        // 1. AES-128 已知向量 FIPS-197 C.1
        let key = Data(hexString: "000102030405060708090a0b0c0d0e0f")
        let plain = Data(hexString: "00112233445566778899aabbccddeeff")
        if let k = key, let p = plain, let ct = try? DjcSign.aesECBEncrypt(p, key: k) {
            let head = ct.prefix(16).map { String(format: "%02x", $0) }.joined()
            let expect = "69c4e0d86a7b0430d8cdb78070b4c55a"
            items.append(Item(
                name: "AES-128 已知向量（FIPS-197 C.1）",
                passed: head == expect,
                detail: head == expect ? "通过" : "得到 \(head)"
            ))
        } else {
            items.append(Item(name: "AES-128 已知向量（FIPS-197 C.1）", passed: false, detail: "加密抛异常"))
        }

        // 2. RSA 公钥可导入
        if let der = Data(base64Encoded: DjcSign.rsaPublicKeyBase64) {
            let attrs: [CFString: Any] = [
                kSecAttrKeyType: kSecAttrKeyTypeRSA,
                kSecAttrKeyClass: kSecAttrKeyClassPublic,
                kSecAttrKeySizeInBits: 2048,
            ]
            var err: Unmanaged<CFError>?
            let secKey = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &err)
            let ok = secKey != nil && der.count == 270
            items.append(Item(
                name: "RSA 公钥导入（2048bit PKCS#1）",
                passed: ok,
                detail: ok ? "\(der.count) 字节，导入成功" : "导入失败（\(der.count) 字节）"
            ))
        } else {
            items.append(Item(name: "RSA 公钥导入（2048bit PKCS#1）", passed: false, detail: "base64 解码失败"))
        }

        // 3. sDjcSign 链路完整性
        //
        // 注意：PKCS#1 v1.5 的填充字节是**随机**的，所以每次 RSA 输出都不同，
        // 不能拿固定密文比对。这里验证的是真正的不变量：
        //   a) AES 环节是确定性的（同输入同输出）
        //   b) AES 输出长度正确（115 字节明文 → 128 字节密文）
        //   c) RSA 输出 256 字节（2048bit）
        //   d) 签名是 512 位十六进制
        //   e) 两次签名不同，说明随机填充真的生效了
        let probeOpenid = "F1A2B3C4D5E6F7A8B9C0D1E2F3A4B5C6"
        let probeDevice = String(repeating: "a", count: 64)
        let probeMs: Int64 = 1766000000000

        let aes1 = try? DjcSign.aesECBEncrypt(
            Data("\(probeOpenid)+\(probeDevice)+\(probeMs)+149".utf8),
            key: Data(DjcSign.aesKey.utf8)
        )
        let aes2 = try? DjcSign.aesECBEncrypt(
            Data("\(probeOpenid)+\(probeDevice)+\(probeMs)+149".utf8),
            key: Data(DjcSign.aesKey.utf8)
        )
        let aesDeterministic = (aes1 != nil && aes1 == aes2)
        let aesLengthOK = (aes1?.count == 128)
        items.append(Item(
            name: "AES-ECB 确定性 + 长度",
            passed: aesDeterministic && aesLengthOK,
            detail: aesDeterministic && aesLengthOK
                ? "同输入同输出，密文 128 字节"
                : "确定性=\(aesDeterministic)，长度=\(aes1?.count ?? -1)"
        ))

        let sign1 = try? DjcSign.sDjcSign(
            openid: probeOpenid, deviceID: probeDevice, appVersion: 149, nowMs: probeMs
        )
        let sign2 = try? DjcSign.sDjcSign(
            openid: probeOpenid, deviceID: probeDevice, appVersion: 149, nowMs: probeMs
        )

        if let s1 = sign1, let s2 = sign2 {
            let lengthOK = (s1.count == 512)
            let hexOK = s1.allSatisfy { $0.isHexDigit }
            // 随机填充 → 两次签名必然不同
            let randomized = (s1 != s2)
            let ok = lengthOK && hexOK && randomized
            var detail = "\(s1.count) 字符，十六进制=\(hexOK)，随机填充=\(randomized)"
            if !ok {
                detail += "；期望 512 字符且两次不同"
            }
            items.append(Item(name: "sDjcSign 输出（长度/编码/随机性）", passed: ok, detail: detail))
        } else {
            items.append(Item(name: "sDjcSign 输出（长度/编码/随机性）", passed: false, detail: "签名抛异常"))
        }

        // 3b. RSA 单步输出长度
        if let aesOut = aes1, let rsaOut = try? DjcSign.rsaEncrypt(aesOut) {
            let ok = rsaOut.count == 256
            items.append(Item(
                name: "RSA-2048 加密输出",
                passed: ok,
                detail: ok ? "256 字节" : "\(rsaOut.count) 字节，应为 256"
            ))
        } else {
            items.append(Item(name: "RSA-2048 加密输出", passed: false, detail: "RSA 加密抛异常"))
        }

        // 4. g_tk
        let gtk = DjcSign.gtk(from: "@abcdefg")
        items.append(Item(
            name: "g_tk / p_tk 计算",
            passed: gtk == 583737345,
            detail: "gtk=\(gtk)"
        ))

        // 5. deviceID
        let d1 = Account.newDeviceID()
        let d2 = Account.newDeviceID()
        let dOk = d1.count == 64 && d1 != d2 && d1.allSatisfy { $0.isHexDigit }
        items.append(Item(
            name: "deviceID 生成（64 位 hex）",
            passed: dOk,
            detail: "长度 \(d1.count)，两次不同：\(d1 != d2)"
        ))

        // 6. 活动表
        var flowCount = 0
        for a in Endpoint.activities {
            flowCount += a.flows.count
        }
        items.append(Item(
            name: "活动表加载",
            passed: Endpoint.activities.count >= 5 && flowCount >= 30,
            detail: "\(Endpoint.activities.count) 个活动，\(flowCount) 个 flow"
        ))

        // 7. eas_url 双重编码
        let body = Endpoint.ideBody(flowId: "123456", ideToken: "abc", easURL: "https://dnf.qq.com/cp/x/")
        let encOk = body.contains("eas_url=https%253A%252F%252Fdnf.qq.com")
        items.append(Item(
            name: "eas_url 双重 percent-encode",
            passed: encOk,
            detail: encOk ? "已双重编码" : "编码不正确"
        ))

        // 8. Keychain 可写
        let probeKey = "selftest.probe"
        let probeVal = UUID().uuidString
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.local.dnfhelper.selftest",
            kSecAttrAccount as String: probeKey,
        ]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(probeVal.utf8)
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        var readQ = q
        readQ[kSecReturnData as String] = true
        readQ[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let readStatus = SecItemCopyMatching(readQ as CFDictionary, &item)
        let readBack = (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
        SecItemDelete(q as CFDictionary)
        let kcOk = addStatus == errSecSuccess && readStatus == errSecSuccess && readBack == probeVal
        items.append(Item(
            name: "Keychain 读写",
            passed: kcOk,
            detail: kcOk ? "写入并读回成功" : "add=\(addStatus) read=\(readStatus)"
        ))

        // 9. UserDefaults 可写
        let udKey = "dnfhelper.selftest"
        UserDefaults.standard.set(probeVal, forKey: udKey)
        let udOk = UserDefaults.standard.string(forKey: udKey) == probeVal
        UserDefaults.standard.removeObject(forKey: udKey)
        items.append(Item(
            name: "UserDefaults 读写",
            passed: udOk,
            detail: udOk ? "正常" : "读写失败"
        ))

        return items
    }
}

extension Data {
    init?(hexString: String) {
        let len = hexString.count / 2
        var data = Data(capacity: len)
        var idx = hexString.startIndex
        for _ in 0..<len {
            guard let next = hexString.index(idx, offsetBy: 2, limitedBy: hexString.endIndex) else { return nil }
            guard let b = UInt8(hexString[idx..<next], radix: 16) else { return nil }
            data.append(b)
            idx = next
        }
        self = data
    }
}
