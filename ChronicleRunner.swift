// 编年史界面

import SwiftUI

// MARK: - 编年史运行器

@MainActor
final class ChronicleRunner: ObservableObject {

    struct LogLine: Identifiable {
        let id = UUID()
        let time: Date
        let level: Level
        let text: String
        enum Level { case info, ok, warn, error }
    }

    @Published private(set) var logs: [LogLine] = []
    @Published private(set) var running = false
    @Published private(set) var currentStep = ""
    @Published private(set) var topInfo: ChronicleClient.TopInfo?
    @Published private(set) var tasks: [ChronicleClient.Task] = []

    // 开关
    @Published var doTasks = true
    @Published var doTaskExp = true
    @Published var doSign = true
    @Published var doBasic = true
    @Published var doExchange = false
    @Published var doLottery = true

    private var task: Task<Void, Never>?

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    func log(_ s: String, _ lvl: LogLine.Level = .info) {
        logs.append(LogLine(time: Date(), level: lvl, text: s))
        if logs.count > 600 { logs.removeFirst(logs.count - 600) }
    }

    func clear() {
        logs.removeAll()
        topInfo = nil
        tasks = []
    }

    func cancel() {
        task?.cancel()
        task = nil
        running = false
        currentStep = ""
        log("已停止", .warn)
    }

    func run(cred: ChronicleAPI.Credentials) {
        guard !running else { return }
        guard cred.canQuery else {
            log("缺 userId 或 uin，无法运行", .error)
            return
        }

        running = true
        let client = ChronicleClient(credentials: cred)

        task = Task { [weak self] in
            guard let self else { return }

            // 1. 活动状态
            self.currentStep = "查询活动状态"
            do {
                let info = try await client.fetchTopInfo()
                self.topInfo = info
                self.log("等级 \(info.level)\(info.maxLevel > 0 ? "/\(info.maxLevel)" : "")，"
                         + "经验 \(info.exp)，年史碎片 \(info.point)", .ok)
            } catch {
                self.log("查询活动状态失败：\(error.localizedDescription)", .error)
                if case ChronicleClient.APIError.loginExpired = error {
                    self.log("token 已过期，请重新抓取", .error)
                }
                self.running = false
                self.currentStep = ""
                return
            }

            // 2. 任务列表
            self.currentStep = "查询任务"
            var h5Tasks: [ChronicleClient.Task] = []
            do {
                h5Tasks = try await client.fetchTasks(appView: false)
                self.tasks = h5Tasks
                self.log("H5 视图任务 \(h5Tasks.count) 个", .ok)
            } catch {
                self.log("查询任务失败：\(error.localizedDescription)", .error)
            }

            // 3. 做任务
            if self.doTasks {
                self.currentStep = "做任务"
                let todo = h5Tasks.filter { $0.status == 0 }
                self.log("待上报任务 \(todo.count) 个")
                for t in todo {
                    if Task.isCancelled { break }
                    do {
                        let ok = try await client.reportAction(actionId: t.actionId)
                        self.log("  \(ok ? "✓" : "✗") 上报 \(t.name)", ok ? .ok : .warn)
                    } catch {
                        self.log("  ✗ \(t.name)：\(error.localizedDescription)", .warn)
                    }
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                }
            }

            // 4. 领任务经验（H5 + app 视图各跑一遍，两边 actionId 不通用）
            if self.doTaskExp {
                self.currentStep = "领任务经验"
                await self.claimExp(client: client, appView: false)
                await self.claimExp(client: client, appView: true)
            }

            // 5. 连续签到
            if self.doSign {
                self.currentStep = "领连续签到奖励"
                do {
                    let gifts = try await client.fetchSignGifts()
                    let available = gifts.filter { $0.isUsed == "0" }
                    self.log("可领签到奖励 \(available.count) 个")
                    for g in available {
                        if Task.isCancelled { break }
                        let msg = try await client.claimSignGift(dayNum: g.dayNum)
                        self.log("  ✓ 第\(g.dayNum)天 \(g.giftName)：\(msg)", .ok)
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                    }
                } catch {
                    self.log("签到奖励失败：\(error.localizedDescription)", .warn)
                }
            }

            // 6. 基础奖励（等级奖励）
            if self.doBasic {
                self.currentStep = "领等级奖励"
                do {
                    let (mine, partner) = try await client.fetchBasicAwards()
                    let mineAvail = mine.filter { $0.isLock == "0" && $0.isUsed == "0" }
                    let partAvail = partner.filter { $0.isLock == "0" && $0.isUsed == "0" }
                    self.log("自己可领 \(mineAvail.count) 个，搭档可领 \(partAvail.count) 个")

                    for a in mineAvail {
                        if Task.isCancelled { break }
                        let msg = try await client.claimBasicAward(a, mine: true)
                        self.log("  ✓ 自己-\(a.giftName)：\(msg)", .ok)
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                    }
                    for a in partAvail {
                        if Task.isCancelled { break }
                        let msg = try await client.claimBasicAward(a, mine: false)
                        self.log("  ✓ 搭档-\(a.giftName)：\(msg)", .ok)
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                    }
                } catch {
                    self.log("等级奖励失败：\(error.localizedDescription)", .warn)
                }
            }

            // 7. 抽奖
            if self.doLottery {
                self.currentStep = "碎片抽奖"
                do {
                    let info = try await client.fetchTopInfo()
                    let times = info.point / 10
                    self.log("年史碎片 \(info.point)，可抽 \(times) 次")
                    if times <= 0 {
                        self.log("碎片不足 10，跳过抽奖")
                    } else {
                        for i in 1...times {
                            if Task.isCancelled { break }
                            let r = try await client.lottery()
                            self.log("  [\(i)/\(times)] \(r.gift)（\(r.before)→\(r.after)）", .ok)
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                        }
                    }
                } catch {
                    self.log("抽奖失败：\(error.localizedDescription)", .warn)
                }
            }

            // 收尾
            self.currentStep = "完成"
            if let info = try? await client.fetchTopInfo() {
                self.topInfo = info
                self.log("最终：等级 \(info.level)，经验 \(info.exp)，碎片 \(info.point)", .ok)
            }
            self.running = false
            self.currentStep = ""
        }
    }

    private func claimExp(client: ChronicleClient, appView: Bool) async {
        let label = appView ? "app视图" : "H5视图"
        do {
            let list = try await client.fetchTasks(appView: appView)
            let claimable = list.filter { $0.status == 0 || $0.status == 2 }
            log("\(label) 可领 \(claimable.count) 个")
            for t in claimable {
                if Task.isCancelled { return }
                do {
                    let exp = try await client.claimTaskExp(actionId: t.actionId, appView: appView)
                    if exp > 0 {
                        log("  ✓ [\(label)] \(t.name) +\(exp) 经验", .ok)
                    } else {
                        log("  · [\(label)] \(t.name) 未完成", .warn)
                    }
                } catch {
                    log("  ✗ [\(label)] \(t.name)：\(error.localizedDescription)", .warn)
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
        } catch {
            log("\(label) 查询失败：\(error.localizedDescription)", .warn)
        }
    }

    static func timeString(_ d: Date) -> String { fmt.string(from: d) }
}

// MARK: - 编年史签名自检

enum ChronicleSelfTest {

    struct Item {
        let name: String
        let passed: Bool
        let detail: String
    }

    /// 固定测试向量，与 Python 参考实现一致
    private static let testParams: [(String, String)] = [
        ("userId", "504051073"),
        ("uin", "1054073896"),
        ("gameId", "1006"),
        ("tghappid", "1000045"),
        ("cRand", "1766000000000"),
    ]

    static func run() -> [Item] {
        var items: [Item] = []

        // 1. encodeURIComponent 对齐
        let encCases: [(String, String)] = [
            ("/yoyo/dnf/getUserActivityTopInfo", "%2Fyoyo%2Fdnf%2FgetUserActivityTopInfo"),
            ("a~b!c*d(e)f", "a%7Eb%21c%2Ad%28e%29f"),
        ]
        var encOK = true
        var encDetail = ""
        for (input, expect) in encCases {
            let got = ChronicleAPI.encodeURIComponent(input)
            if got != expect {
                encOK = false
                encDetail = "「\(input)」得到 \(got)，应为 \(expect)"
                break
            }
        }
        items.append(Item(
            name: "encodeURIComponent 对齐（~ 也编码）",
            passed: encOK,
            detail: encOK ? "2 组用例通过" : encDetail
        ))

        // 2. 参数排序拼接
        let data = ChronicleAPI.signatureData(testParams)
        let expectData = "cRand=1766000000000&gameId=1006&tghappid=1000045&uin=1054073896&userId=504051073"
        items.append(Item(
            name: "签名参数升序拼接",
            passed: data == expectData,
            detail: data == expectData ? "通过" : "得到 \(data)"
        ))

        // 3. POST 签名
        let postSig = ChronicleAPI.sign(
            method: "POST",
            path: "/yoyo/dnf/getUserActivityTopInfo",
            postData: expectData
        )
        let expectPost = "YOgyUFHq11Xa7UA+w4Mx4PGSDOY="
        items.append(Item(
            name: "HMAC-SHA1 POST 签名",
            passed: postSig == expectPost,
            detail: postSig == expectPost ? "通过" : "得到 \(postSig)"
        ))

        // 4. GET 签名（额外 url 编码）
        let getSig = ChronicleAPI.sign(
            method: "GET",
            path: "/yoyo/dnf/list/basic",
            postData: expectData
        )
        let expectGet = "S2hHK2q8cThTpgqap4UrhsjumIo%3D"
        items.append(Item(
            name: "HMAC-SHA1 GET 签名（url 编码）",
            passed: getSig == expectGet,
            detail: getSig == expectGet ? "通过" : "得到 \(getSig)"
        ))

        return items
    }
}
