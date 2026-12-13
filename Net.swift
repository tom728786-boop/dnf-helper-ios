import Foundation
import CommonCrypto
import Security

// MARK: - sDjcSign 签名

enum DjcSign {

    /// 道聚城 APK 硬编码 AES key（v4.7.3.0 / appVersion=149）
    static let aesKey = "se35d32s63r7m23m"

    /// APK assets/djc_rsa_public_key_new.der 剥掉 SPKI 头后的 PKCS#1 RSAPublicKey（270 字节）
    /// SecKeyCreateWithData 对 RSA 公钥要求 PKCS#1；直接喂 294 字节 SPKI 会返回 nil
    static let rsaPublicKeyBase64 = "MIIBCgKCAQEAoYepGcQuSHKCJK3HMQCWiPVKJ2BGDILSFNWjD5k6Ass77+ZHmhy58zG96eD9jMwjnZwItA8jMGfGBlWTkPp6yaKWJq0Dxqik99xBaLKnZN+Sxcfk3L8W7Mk+HoZZjurqdIjr73jDQbEzDeS3IzZGXBm6AkuopduhMHfGAOaENJ3LjxcTN/KKNBfiIzg4CI/TX2RPTawlivlBsKXLKN8zzziA5PQZfomld+jZX+f7Nn7ki08kqqCVINLVNJnj9JMXQI/2E6s6OVRQP1YE6wF/qcLB0aEeDZWZyTA6h5a3h+CpCxOtmmTTX0wqH38XBwTMRHFxn9IhiIUTiTSJ053SEQIDAQAB"

    enum SignError: LocalizedError {
        case badPublicKey
        case aesFailed(Int32)
        case rsaFailed

        var errorDescription: String? {
            switch self {
            case .badPublicKey: return "RSA 公钥导入失败"
            case .aesFailed(let s): return "AES 加密失败 CCCrypt=\(s)"
            case .rsaFailed: return "RSA 加密失败"
            }
        }
    }

    /// hash33 变体，等价 getACSRFTokenForAMS，用于 g_tk / p_tk
    static func gtk(from skey: String) -> Int {
        var token: UInt64 = 5381
        for byte in Array(skey.utf8) {
            token = (token &+ UInt64(byte) &+ ((token << 5) & 0x7FFFFFFF)) & 0x7FFFFFFF
        }
        return Int(token & 0x7FFFFFFF)
    }

    /// sDjcSign = hex(RSA_PKCS1v15(AES128_ECB_PKCS7("openid+deviceID+毫秒+appVersion")))
    static func sDjcSign(openid: String, deviceID: String, appVersion: Int, nowMs: Int64? = nil) throws -> String {
        let ms = nowMs ?? Int64(Date().timeIntervalSince1970 * 1000)
        let plain = "\(openid)+\(deviceID)+\(ms)+\(appVersion)"
        let aesOut = try aesECBEncrypt(Data(plain.utf8), key: Data(aesKey.utf8))
        let rsaOut = try rsaEncrypt(aesOut)
        return rsaOut.map { String(format: "%02x", $0) }.joined()
    }

    /// AES-128-ECB + 手动 PKCS7
    /// 坑：CCCrypt options 传 0 是 CBC（零 IV），必须显式给 kCCOptionECBMode
    static func aesECBEncrypt(_ input: Data, key: Data) throws -> Data {
        let blockSize = kCCBlockSizeAES128
        let pad = blockSize - (input.count % blockSize)
        var padded = input
        padded.append(contentsOf: [UInt8](repeating: UInt8(pad), count: pad))

        // 提前取出长度，避免在 withUnsafeMutableBytes 闭包里读 out.count（独占访问冲突）
        let outCapacity = padded.count + blockSize
        var out = Data(count: outCapacity)
        var moved = 0

        let status: Int32 = out.withUnsafeMutableBytes { outBuf -> Int32 in
            guard let outPtr = outBuf.baseAddress else { return -1 }
            return padded.withUnsafeBytes { inBuf -> Int32 in
                guard let inPtr = inBuf.baseAddress else { return -1 }
                return key.withUnsafeBytes { keyBuf -> Int32 in
                    guard let keyPtr = keyBuf.baseAddress else { return -1 }
                    return CCCrypt(
                        CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr, key.count,
                        nil,
                        inPtr, padded.count,
                        outPtr, outCapacity,
                        &moved
                    )
                }
            }
        }

        guard status == 0 else { throw SignError.aesFailed(status) }
        return out.prefix(moved)
    }

    static func rsaEncrypt(_ input: Data) throws -> Data {
        guard let der = Data(base64Encoded: rsaPublicKeyBase64, options: .ignoreUnknownCharacters) else {
            throw SignError.badPublicKey
        }

        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 2048,
        ]

        var error: Unmanaged<CFError>?
        var secKey = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &error)

        if secKey == nil, let pkcs1 = Self.stripSPKI(der) {
            secKey = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &error)
        }
        guard let key = secKey else { throw SignError.badPublicKey }

        // .rsaEncryptionPKCS1 即 PKCS#1 v1.5，与 pycryptodome 的 PKCS1_v1_5 一致
        guard let out = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, input as CFData, &error) else {
            throw SignError.rsaFailed
        }
        return out as Data
    }

    /// X.509 SPKI → PKCS#1 RSAPublicKey
    static func stripSPKI(_ der: Data) -> Data? {
        let b = [UInt8](der)

        func readTLV(_ buf: [UInt8], _ pos: Int) -> (tag: UInt8, body: [UInt8], next: Int)? {
            guard pos + 1 < buf.count else { return nil }
            let tag = buf[pos]
            var p = pos + 1
            var len = Int(buf[p]); p += 1
            if len & 0x80 != 0 {
                let n = len & 0x7F
                guard n > 0, p + n <= buf.count else { return nil }
                len = 0
                for i in 0..<n { len = (len << 8) | Int(buf[p + i]) }
                p += n
            }
            guard len >= 0, p + len <= buf.count else { return nil }
            return (tag, Array(buf[p..<(p + len)]), p + len)
        }

        guard let outer = readTLV(b, 0), outer.tag == 0x30 else { return nil }
        let spki = outer.body

        guard let first = readTLV(spki, 0) else { return nil }
        if first.tag == 0x02 { return Data(spki) }

        guard let bitStr = readTLV(spki, first.next), bitStr.tag == 0x03 else { return nil }
        guard bitStr.body.first == 0x00 else { return nil }
        return Data(bitStr.body.dropFirst())
    }
}

// MARK: - 接口常量与活动表

enum Endpoint {

    static let appVersion = 149
    static let sVersionName = "v4.7.3.0"
    static let djcAppVersion = "149"

    static let djcIGW = "https://djcapp.game.qq.com/daoju/igw/main/"
    static let amsGateway = "https://comm.ams.game.qq.com/ams/ame/amesvr"

    static func ideGateway(host: String) -> String { "https://\(host)/ide/" }
    static func ideActPage(_ actId: String) -> String { "https://comm.ams.game.qq.com/ide/page/\(actId)" }

    enum DjcService: String {
        case beanBalance = "app.bean.balance"
        case beanWater = "app.bean.water"
        case loginFirst = "app.login.user.first"
        case signQuery = "app.sign.query"
        case signCheckin = "app.sign.checkin"
        case signReceive = "app.sign.receive"
        case signRecord = "app.sign.record"
        case signRule = "app.reward.sign.rule"
        case taskReport = "app.task.report"
        case bindRoleList = "app.role.bind_list"
    }

    struct Flow {
        let desc: String
        let flowId: String
        var extra: [String: String] = [:]
    }

    enum RepeatKind {
        case none
        case byLottery(probeFlow: String, probeField: String, flow: String)
    }

    struct Activity {
        let name: String
        let actId: String
        let isIDE: Bool
        let endTime: String
        let easURL: String
        let flows: [Flow]
        var bindQueryFlowId: String = ""
        var repeatBy: RepeatKind = .none
    }

    static let activities: [Activity] = [

        Activity(
            name: "DNF落地页",
            actId: "59_25Jkod",
            isIDE: true,
            endTime: "2027-01-06 18:00",
            easURL: "https://dnf.qq.com/cp/celebration/",
            flows: [
                Flow(desc: "见面礼", flowId: "646566"),
                Flow(desc: "每日活跃好礼", flowId: "646567"),
                Flow(desc: "记录浏览指定页面", flowId: "647482"),
                Flow(desc: "补签-浏览助手文章", flowId: "646569", extra: ["sTaskKey": "recovery1"]),
                Flow(desc: "补签-浏览指定页面", flowId: "646570", extra: ["sTaskKey": "recovery2"]),
            ],
            repeatBy: .byLottery(probeFlow: "646565", probeField: "iLotteryChance", flow: "646568")
        ),

        Activity(
            name: "WeGame活动",
            actId: "31_9oVm7r",
            isIDE: true,
            endTime: "2026-12-23 23:59",
            easURL: "https://dnf.qq.com/cp/a20261102wegame/",
            flows: [
                Flow(desc: "见面礼", flowId: "643238"),
                Flow(desc: "任务1-每日WeGame登录", flowId: "643440"),
                Flow(desc: "任务2-每日通关太初誓约", flowId: "643441"),
                Flow(desc: "任务3-每日通关深渊", flowId: "643442"),
                Flow(desc: "任务4-每周通关末世录", flowId: "643443"),
                Flow(desc: "任务5-每周通关米歇尔", flowId: "643444"),
                Flow(desc: "任务6-每日分享", flowId: "643445"),
                Flow(desc: "兑换-远古的黄金增幅书", flowId: "643244", extra: ["iTier": "9"]),
                Flow(desc: "嘉年华幸运抽奖", flowId: "643245"),
                Flow(desc: "奖励加倍-装备品级调整箱", flowId: "643246", extra: ["iTier": "0"]),
                Flow(desc: "奖励加倍-深渊入场礼盒", flowId: "643246", extra: ["iTier": "1"]),
                Flow(desc: "奖励加倍-黑钻15天", flowId: "643246", extra: ["iTier": "2"]),
                Flow(desc: "奖励加倍-神器星蕴石", flowId: "643246", extra: ["iTier": "3"]),
            ]
        ),

        Activity(
            name: "DNF井盖杯决斗场",
            actId: "17_N2NtZ9",
            isIDE: true,
            endTime: "2026-12-27 23:59",
            easURL: "https://dnf.qq.com/cp/a20261126covers/",
            flows: [
                Flow(desc: "见面礼-1", flowId: "641383", extra: ["rewardId": "1"]),
                Flow(desc: "见面礼-2", flowId: "641383", extra: ["rewardId": "2"]),
                Flow(desc: "见面礼-3", flowId: "641383", extra: ["rewardId": "3"]),
                Flow(desc: "见面礼-4", flowId: "641383", extra: ["rewardId": "4"]),
                Flow(desc: "每日-登录游戏", flowId: "641388"),
                Flow(desc: "每日-累积在线", flowId: "641389"),
                Flow(desc: "每日-消耗疲劳", flowId: "641390"),
                Flow(desc: "每日-参与决斗场", flowId: "641391"),
                Flow(desc: "每周-公平决斗场10次", flowId: "641400"),
                Flow(desc: "每周-斗神决斗场10次", flowId: "641404"),
                Flow(desc: "每周重复-公平获胜5次", flowId: "641407"),
                Flow(desc: "每周重复-斗神获胜5次", flowId: "641445"),
            ]
        ),

        Activity(
            name: "回流引导秘籍",
            actId: "80_yv5rVZ",
            isIDE: true,
            endTime: "2027-04-23 23:59",
            easURL: "https://dnf.qq.com/cp/a20260107guide/",
            flows: [
                Flow(desc: "记录浏览", flowId: "553425"),
                Flow(desc: "领取奖励", flowId: "553424"),
            ],
            bindQueryFlowId: "553421"
        ),

        Activity(
            name: "绑定手机活动",
            actId: "3_Rsi2sk",
            isIDE: true,
            endTime: "2029-03-31",
            easURL: "https://dnf.qq.com/cp/a20230817info/",
            flows: [
                Flow(desc: "首次绑定奖励", flowId: "415395"),
                Flow(desc: "领取本月积分", flowId: "415262"),
            ],
            bindQueryFlowId: "414379"
        ),
    ]

    /// IDE 请求体。eas_url / eas_refer 必须双重 percent-encode
    static func ideBody(flowId: String, ideToken: String, easURL: String, extra: [String: String] = [:]) -> String {
        func qp(_ s: String) -> String {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "_.-~")
            return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }
        let easRefer = "\(easURL)?reqid=\(UUID().uuidString)&version=24"

        var pairs: [(String, String)] = [
            ("e_code", "0"),
            ("g_code", "0"),
            ("iChartId", flowId),
            ("iSubChartId", flowId),
            ("sIdeToken", ideToken),
            ("eas_url", qp(qp(easURL))),
            ("eas_refer", qp(qp(easRefer))),
        ]
        for (k, v) in extra { pairs.append((k, v)) }
        return pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    // MARK: - 道聚城每日任务领奖（对应 djc_helper 的 take_task_award）
    struct TaskReward {
        let name: String
        let ruleId: String
    }

    /// ruleId 取自 djc_helper 的 take_task_awards_and_exchange_items
    static let djcTaskRewards: [TaskReward] = [
        TaskReward(name: "礼包达人", ruleId: "100066"),
        TaskReward(name: "绝不错亿", ruleId: "100040"),
        TaskReward(name: "有理想", ruleId: "302124"),
        TaskReward(name: "活跃度银宝箱", ruleId: "100001"),
        TaskReward(name: "活跃度金宝箱", ruleId: "100002"),
        TaskReward(name: "兑换有礼", ruleId: "327091"),
    ]

    static func taskRewardURL(ruleId: String) -> String {
        "https://djcapp.game.qq.com/daoju/v3/api/we/usertaskv2/Usertask.php"
            + "?iAppId=1001&appVersion=\(appVersion)&iruleId=\(ruleId)"
            + "&_app_id=1001&output_format=json&_output_fmt=json&appid=1001"
            + "&optype=receive_usertask&osVersion=Android-28&ch=10000"
            + "&sVersionName=\(sVersionName)&appSource=android"
    }

    static func amsBody(
        iActivityId: String,
        iFlowId: String,
        sServiceType: String,
        sServiceDepartment: String,
        easURL: String,
        extra: [String: String] = [:]
    ) -> String {
        func qp(_ s: String) -> String {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "_.-~")
            return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }
        var pairs: [(String, String)] = [
            ("xhrPostKey", "xhr_\(Int(Date().timeIntervalSince1970 * 1000))"),
            ("eas_refer", qp("http://noreferrer/?reqid=\(UUID().uuidString)&version=23")),
            ("e_code", "0"),
            ("g_code", "0"),
            ("xhr", "1"),
            ("iActivityId", iActivityId),
            ("iFlowId", iFlowId),
            ("sServiceType", sServiceType),
            ("sServiceDepartment", sServiceDepartment),
        ]
        if !easURL.isEmpty { pairs.append(("eas_url", qp(qp(easURL)))) }
        for (k, v) in extra { pairs.append((k, v)) }
        return pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }
}

// MARK: - 请求层

final class DjcClient {

    struct Response {
        let statusCode: Int
        let text: String
        let json: [String: Any]?

        var iRet: Int? {
            if let v = json?["iRet"] as? Int { return v }
            if let v = json?["ret"] as? Int { return v }
            if let v = json?["iRet"] as? String { return Int(v) }
            return nil
        }

        var sMsg: String {
            if let m = json?["sMsg"] as? String { return m }
            if let m = json?["msg"] as? String { return m }
            return String(text.prefix(120))
        }
    }

    enum ClientError: LocalizedError {
        case badURL
        case http(Int, String)
        case decode(String)
        case server(String)

        var errorDescription: String? {
            switch self {
            case .badURL: return "URL 构造失败"
            case .http(let c, let b): return "HTTP \(c): \(b.prefix(160))"
            case .decode(let s): return "解析失败: \(s)"
            case .server(let m): return m
            }
        }
    }

    struct IdeMeta {
        let host: String
        let flowToToken: [String: String]
        let bindQueryFlowId: String
    }

    let account: Account
    private let session: URLSession

    init(account: Account) {
        self.account = account
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    private var baseHeaders: [String: String] {
        let ua = "TencentDaojucheng=\(Endpoint.sVersionName)&appSource=android&appVersion=\(Endpoint.appVersion)"
            + "&ch=10000&sDeviceID=\(account.deviceID)"
            + "&firmwareVersion=9&phoneBrand=Xiaomi&phoneVersion=MIX+2"
            + "&displayMetrics=1080 * 2030&cpu=AArch64 Processor rev 1 (aarch64)&net=wifi"
            + "&sVersionName=\(Endpoint.sVersionName) Mobile GameHelper_1006/2103050005"
        return [
            "User-Agent": ua,
            "Charset": "UTF-8",
            "Referer": "https://daoju.qq.com/index.shtml",
            "Connection": "Keep-Alive",
        ]
    }

    /// AMS / IDE 活动用普通 skey cookie
    private var skeyCookies: String {
        "djc_appSource=android; djc_appVersion=\(Endpoint.djcAppVersion); acctype=; uin=\(account.uin); skey=\(account.skey);"
    }

    /// IGW 用 QC 登录态 cookie
    private var qcCookies: String {
        "djc_appSource=android; djc_appVersion=\(Endpoint.djcAppVersion); acctype=qc; appid=1101958653; openid=\(account.openid); access_token=\(account.accessToken)"
    }

    func get(_ url: String, cookies: String, extraHeaders: [String: String] = [:]) async throws -> Response {
        guard let u = URL(string: url) else { throw ClientError.badURL }
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        for (k, v) in baseHeaders { req.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue(cookies, forHTTPHeaderField: "Cookie")
        return try await perform(req)
    }

    func post(_ url: String, body: String, cookies: String, extraHeaders: [String: String] = [:]) async throws -> Response {
        guard let u = URL(string: url) else { throw ClientError.badURL }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        for (k, v) in baseHeaders { req.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in extraHeaders { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue(cookies, forHTTPHeaderField: "Cookie")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        return try await perform(req)
    }

    private func perform(_ req: URLRequest) async throws -> Response {
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1

        var text = String(data: data, encoding: .utf8) ?? ""
        if text.isEmpty {
            let gb = String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                )
            )
            text = String(data: data, encoding: gb) ?? ""
        }

        var json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]

        if json == nil, let lp = text.firstIndex(of: "("), let rp = text.lastIndex(of: ")"), lp < rp {
            let inner = String(text[text.index(after: lp)..<rp])
            json = (try? JSONSerialization.jsonObject(with: Data(inner.utf8))) as? [String: Any]
        }

        return Response(statusCode: code, text: text, json: json)
    }

    private func igwURL(_ service: String, extra: [String: String] = [:]) throws -> String {
        let sign = try DjcSign.sDjcSign(
            openid: account.openid,
            deviceID: account.deviceID,
            appVersion: Endpoint.appVersion
        )
        // djcRequestId 用微秒，签名用毫秒
        let micros = Int64(Date().timeIntervalSince1970 * 1_000_000)
        let reqId = "\(account.deviceID)-\(micros)-\(Int.random(in: 0...999))"

        var comps = URLComponents(string: Endpoint.djcIGW)
        guard comps != nil else { throw ClientError.badURL }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "_service", value: service),
            URLQueryItem(name: "iAppId", value: "1001"),
            URLQueryItem(name: "_app_id", value: "1001"),
            URLQueryItem(name: "appSource", value: "android"),
            URLQueryItem(name: "appVersion", value: "\(Endpoint.appVersion)"),
            URLQueryItem(name: "ch", value: "10000"),
            URLQueryItem(name: "sDeviceID", value: account.deviceID),
            URLQueryItem(name: "osVersion", value: "Android-34"),
            URLQueryItem(name: "sVersionName", value: Endpoint.sVersionName),
            URLQueryItem(name: "djcFrom", value: "kuikly"),
            URLQueryItem(name: "pageName", value: "home"),
            URLQueryItem(name: "djcRequestId", value: reqId),
            URLQueryItem(name: "p_tk", value: "\(DjcSign.gtk(from: account.skey))"),
            URLQueryItem(name: "sDjcSign", value: sign),
        ]
        for (k, v) in extra { items.append(URLQueryItem(name: k, value: v)) }
        comps!.queryItems = items
        guard let final = comps!.url else { throw ClientError.badURL }
        return final.absoluteString
    }

    func queryBalance() async throws -> (allin: Int, balance: Int) {
        let url = try igwURL(Endpoint.DjcService.beanBalance.rawValue)
        let res = try await get(url, cookies: qcCookies)
        guard let json = res.json else { throw ClientError.decode(String(res.text.prefix(120))) }

        if let ret = json["ret"] as? Int, ret != 0 {
            throw ClientError.server("查询余额失败 ret=\(ret) \(res.sMsg)")
        }
        let data = json["data"] as? [String: Any] ?? [:]
        let allin = Int("\(data["allin"] ?? 0)") ?? 0
        let balance = Int("\(data["balance"] ?? 0)") ?? 0
        return (allin, balance)
    }

    func reportLoginEvent() async throws {
        _ = try await get(try igwURL(Endpoint.DjcService.loginFirst.rawValue), cookies: qcCookies)
    }

    /// 签到：query → checkin → receive
    func signIn(progress: @escaping (String) -> Void) async throws -> [String] {
        var log: [String] = []

        progress("查询签到状态")
        let q = try await get(try igwURL(Endpoint.DjcService.signQuery.rawValue), cookies: qcCookies)
        log.append("query ret=\(q.iRet.map { String($0) } ?? "?") \(q.sMsg)")

        let already = q.text.contains("\"isSign\":1") || q.text.contains("\"status\":1")

        if already {
            log.append("今日已签到，跳过 checkin")
        } else {
            progress("执行签到")
            let c = try await post(try igwURL(Endpoint.DjcService.signCheckin.rawValue), body: "", cookies: qcCookies)
            log.append("checkin ret=\(c.iRet.map { String($0) } ?? "?") \(c.sMsg)")
            try? await Task.sleep(nanoseconds: 900_000_000)
        }

        progress("领取签到聚豆")
        let r = try await post(
            try igwURL(Endpoint.DjcService.signReceive.rawValue, extra: ["pageName": "home"]),
            body: "",
            cookies: qcCookies
        )
        log.append("receive ret=\(r.iRet.map { String($0) } ?? "?") \(r.sMsg)")

        return log
    }

    /// 道聚城每日任务领奖
    func claimTaskReward(ruleId: String) async throws -> Response {
        try await get(Endpoint.taskRewardURL(ruleId: ruleId), cookies: qcCookies)
    }

    func fetchIdeMeta(actId: String) async throws -> IdeMeta {        let res = try await get(Endpoint.ideActPage(actId), cookies: skeyCookies)
        guard let json = res.json else { throw ClientError.decode("ide page 非 JSON") }

        let sIdeUrl = json["sIdeUrl"] as? String ?? ""
        let host = sIdeUrl.components(separatedBy: "/").first ?? "comm.ams.game.qq.com"

        var flowToToken: [String: String] = [:]
        if let flows = json["flows"] as? [String: Any] {
            for (flowId, value) in flows {
                if let f = value as? [String: Any], let tok = f["sIdeToken"] as? String {
                    flowToToken[flowId] = tok
                }
            }
        }

        var bindFlow = ""
        if let tpls = json["default_tpls"] as? [[String: Any]] {
            for t in tpls where (t["tpl"] as? String) == "bind_area" {
                bindFlow = (t["query_map_id"] as? String) ?? ""
            }
        }

        return IdeMeta(host: host, flowToToken: flowToToken, bindQueryFlowId: bindFlow)
    }

    func runIdeFlow(
        host: String,
        flowId: String,
        ideToken: String,
        easURL: String,
        extra: [String: String] = [:]
    ) async throws -> Response {
        let body = Endpoint.ideBody(flowId: flowId, ideToken: ideToken, easURL: easURL, extra: extra)
        return try await post(Endpoint.ideGateway(host: host), body: body, cookies: skeyCookies)
    }

    func runAmsFlow(
        iActivityId: String,
        iFlowId: String,
        sServiceType: String,
        sServiceDepartment: String,
        easURL: String,
        extra: [String: String] = [:]
    ) async throws -> Response {
        let miloTag = "AMS-MILO-\(iActivityId)-\(iFlowId)-\(account.uin)-\(Int(Date().timeIntervalSince1970 * 1000))-\(Self.rand6())"

        var comps = URLComponents(string: Endpoint.amsGateway)
        guard comps != nil else { throw ClientError.badURL }
        comps!.queryItems = [
            URLQueryItem(name: "ameVersion", value: "0.3"),
            URLQueryItem(name: "sSDID", value: UUID().uuidString.replacingOccurrences(of: "-", with: "")),
            URLQueryItem(name: "sMiloTag", value: miloTag),
            URLQueryItem(name: "sServiceType", value: sServiceType),
            URLQueryItem(name: "iActivityId", value: iActivityId),
            URLQueryItem(name: "sServiceDepartment", value: sServiceDepartment),
            URLQueryItem(name: "isXhrPost", value: "true"),
        ]

        let body = Endpoint.amsBody(
            iActivityId: iActivityId,
            iFlowId: iFlowId,
            sServiceType: sServiceType,
            sServiceDepartment: sServiceDepartment,
            easURL: easURL,
            extra: extra
        )
        guard let final = comps!.url else { throw ClientError.badURL }
        return try await post(final.absoluteString, body: body, cookies: skeyCookies)
    }

    static func rand6() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var s = ""
        for _ in 0..<6 {
            let i = Int.random(in: 0..<chars.count)
            s.append(chars[i])
        }
        return s
    }
}
