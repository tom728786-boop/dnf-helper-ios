// 编年史业务逻辑
//
// 流程对齐 djc_helper 的 dnf_helper_chronicle：
//   1. 查活动状态（等级/经验/年史碎片）
//   2. 做任务：actionreport 上报
//   3. 领任务经验：doactionincrexp
//   4. 领连续签到奖励：send/sign
//   5. 领基础奖励（等级奖励）：send/basic，区分自己/队友
//   6. 兑换：send/exchange
//   7. 抽奖：send/lottery

import Foundation

final class ChronicleClient {

    enum APIError: LocalizedError {
        case badResponse(String)
        case loginExpired
        case server(String)

        var errorDescription: String? {
            switch self {
            case .badResponse(let s): return "响应异常: \(s.prefix(120))"
            case .loginExpired: return "助手登录态失效，请重新抓取 token"
            case .server(let m): return m
            }
        }
    }

    private let cred: ChronicleAPI.Credentials
    private let session: URLSession

    init(credentials: ChronicleAPI.Credentials) {
        self.cred = credentials
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.httpShouldSetCookies = false
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - 底层

    private func request(method: String, api: String, extra: [String: String] = [:]) async throws -> [String: Any] {
        let params = ChronicleAPI.signedParams(cred, method: method, api: api, extra: extra)

        var req: URLRequest
        if method == "GET" {
            guard let u = URL(string: ChronicleAPI.urlString(params)) else {
                throw APIError.badResponse("URL 构造失败")
            }
            req = URLRequest(url: u)
            req.httpMethod = "GET"
        } else {
            guard let u = URL(string: "https://\(ChronicleAPI.baseHost)\(ChronicleAPI.basePath)\(api)") else {
                throw APIError.badResponse("URL 构造失败")
            }
            req = URLRequest(url: u)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(ChronicleAPI.bodyString(params).utf8)
        }

        req.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 16_1 like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 "
                + "GameHelper_1006/4.13.0.6.2104130006",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("https://dnf.qq.com/", forHTTPHeaderField: "Referer")

        let (data, _) = try await session.data(for: req)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw APIError.badResponse(text)
        }

        // 登录态失效
        if let code = json["returnCode"] as? Int, code == -30003 {
            throw APIError.loginExpired
        }
        return json
    }

    // MARK: - 查询

    struct TopInfo {
        var level: Int = 0
        var point: Int = 0        // 年史碎片
        var exp: Int = 0
        var maxLevel: Int = 0
    }

    func fetchTopInfo() async throws -> TopInfo {
        let res = try await request(method: "POST", api: "getUserActivityTopInfo")
        let d = res["data"] as? [String: Any] ?? [:]
        var info = TopInfo()
        info.level = Int("\(d["level"] ?? 0)") ?? 0
        info.point = Int("\(d["point"] ?? 0)") ?? 0
        info.exp = Int("\(d["exp"] ?? 0)") ?? 0
        info.maxLevel = Int("\(d["maxLevel"] ?? 0)") ?? 0
        return info
    }

    struct Task {
        var name: String
        var actionId: String
        var status: Int      // 0 未完成 / 1 已领取 / 2 已完成未领取
        var exp: Int
    }

    func fetchTasks(appView: Bool = false) async throws -> [Task] {
        var extra: [String: String] = [:]
        if appView {
            extra["cClientVersionCode"] = "2104130006"
            extra["getNavUaStr"] = "t GameHelper_1006/4.13.0.6.2104130006"
        }
        let res = try await request(method: "POST", api: "getUserTaskList", extra: extra)
        let d = res["data"] as? [String: Any] ?? [:]
        let list = d["taskList"] as? [[String: Any]] ?? []

        return list.compactMap { t in
            guard let name = t["name"] as? String else { return nil }
            let aid = "\(t["mActionId"] ?? t["actionId"] ?? "")"
            guard !aid.isEmpty else { return nil }
            return Task(
                name: name,
                actionId: aid,
                status: Int("\(t["mStatus"] ?? 0)") ?? 0,
                exp: Int("\(t["mExp"] ?? 0)") ?? 0
            )
        }
    }

    struct BasicAward {
        var sName: String
        var giftName: String
        var isLock: String
        var isUsed: String
        var sLbCode: String
        var iLbSel1: String
    }

    func fetchBasicAwards() async throws -> (mine: [BasicAward], partner: [BasicAward]) {
        let res = try await request(method: "GET", api: "list/basic")
        let d = res["data"] as? [String: Any] ?? [:]

        func parse(_ key: String) -> [BasicAward] {
            let arr = d[key] as? [[String: Any]] ?? []
            return arr.compactMap { a in
                BasicAward(
                    sName: "\(a["sName"] ?? "")",
                    giftName: "\(a["giftName"] ?? "")",
                    isLock: "\(a["isLock"] ?? "0")",
                    isUsed: "\(a["isUsed"] ?? "0")",
                    sLbCode: "\(a["sLbCode"] ?? "")",
                    iLbSel1: "\(a["iLbSel1"] ?? "")"
                )
            }
        }
        return (parse("basic1List"), parse("basic2List"))
    }

    struct SignGift {
        var dayNum: String
        var isUsed: String
        var giftName: String
    }

    func fetchSignGifts() async throws -> [SignGift] {
        let res = try await request(method: "GET", api: "list/sign")
        let d = res["data"] as? [String: Any] ?? [:]
        let arr = d["gifts"] as? [[String: Any]] ?? []
        return arr.compactMap { g in
            let day = "\(g["dayNum"] ?? "")"
            guard !day.isEmpty else { return nil }
            return SignGift(dayNum: day, isUsed: "\(g["isUsed"] ?? "0")", giftName: "\(g["giftName"] ?? "")")
        }
    }

    struct ExchangeGift {
        var sName: String
        var sLbcode: String
        var iLevel: String
        var iNum: String
        var iCard: String
        var isLock: String
        var usedNum: String
    }

    func fetchExchangeList() async throws -> [ExchangeGift] {
        let res = try await request(method: "GET", api: "list/exchange")
        let d = res["data"] as? [String: Any] ?? [:]
        let arr = d["gifts"] as? [[String: Any]] ?? []
        return arr.compactMap { g in
            let code = "\(g["sLbcode"] ?? "")"
            guard !code.isEmpty else { return nil }
            return ExchangeGift(
                sName: "\(g["sName"] ?? "")",
                sLbcode: code,
                iLevel: "\(g["iLevel"] ?? "0")",
                iNum: "\(g["iNum"] ?? "0")",
                iCard: "\(g["iCard"] ?? "0")",
                isLock: "\(g["isLock"] ?? "0")",
                usedNum: "\(g["usedNum"] ?? "0")"
            )
        }
    }

    // MARK: - 做任务

    /// 上报任务行为（做任务）
    func reportAction(actionId: String) async throws -> Bool {
        let res = try await request(method: "POST", api: "actionreport", extra: ["actionId": actionId])
        return (res["result"] as? Int) == 0 && (res["returnCode"] as? Int) == 0
    }

    /// 领取任务经验
    func claimTaskExp(actionId: String, appView: Bool = false) async throws -> Int {
        var extra: [String: String] = ["actionId": actionId]
        if appView {
            extra["cClientVersionCode"] = "2104130006"
            extra["getNavUaStr"] = "t GameHelper_1006/4.13.0.6.2104130006"
        }
        let res = try await request(method: "POST", api: "doactionincrexp", extra: extra)
        return Int("\(res["data"] ?? 0)") ?? 0
    }

    // MARK: - 领奖

    func claimBasicAward(_ a: BasicAward, mine: Bool) async throws -> String {
        let res = try await request(method: "GET", api: "send/basic", extra: [
            "isLock": a.isLock,
            "amsid": a.sLbCode,
            "iLbSel1": a.iLbSel1,
            "num": "1",
            "mold": mine ? "1" : "2",
        ])
        return "\(res["msg"] ?? res["giftName"] ?? "ok")"
    }

    func claimSignGift(dayNum: String) async throws -> String {
        let res = try await request(method: "GET", api: "send/sign", extra: ["dayNum": dayNum])
        return "\(res["msg"] ?? res["giftName"] ?? "ok")"
    }

    func exchange(_ g: ExchangeGift) async throws -> String {
        let res = try await request(method: "GET", api: "send/exchange", extra: [
            "exNum": "1",
            "iCard": g.iCard,
            "amsid": g.sLbcode,
            "iNum": g.iNum,
            "isLock": g.isLock,
        ])
        return "\(res["msg"] ?? res["giftName"] ?? "ok")"
    }

    func lottery() async throws -> (gift: String, before: Int, after: Int) {
        let res = try await request(method: "GET", api: "send/lottery", extra: [
            "amsid": "lottery_0007",
            "iCard": "10",
        ])
        return (
            "\(res["giftName"] ?? res["msg"] ?? "?")",
            Int("\(res["money"] ?? 0)") ?? 0,
            Int("\(res["value"] ?? 0)") ?? 0
        )
    }
}
