// 编年史接口层
//
// 走 https://dzhu.qq.com/yoyo/dnf/{api}
// 签名：HMAC-SHA1(secret, "METHOD&encodeURIComponent(path)&encodeURIComponent(sortedParams)")
// 额外固定参数：tghappid=1000045, cRand=毫秒时间戳

import Foundation
import CommonCrypto

enum ChronicleAPI {

    static let baseHost = "dzhu.qq.com"
    static let basePath = "/yoyo/dnf/"
    static let signSecret = "nKJH89hh@8yoHJ98y&IOhIUt9hbOh98ht"
    static let tghAppid = "1000045"

    // MARK: - 凭据

    struct Credentials {
        var userId: String = ""
        var token: String = ""
        var uniqueRoleId: String = ""
        var uin: String = ""
        var sPartition: String = ""
        var sRoleId: String = ""
        // 领等级奖励/签到/兑换需要的心悦登录态
        var appid: String = "101484782"
        var appOpenid: String = ""
        var accessToken: String = ""

        var canQuery: Bool { !userId.isEmpty && !uin.isEmpty }
        var canTakeAward: Bool { canQuery && !token.isEmpty && !uniqueRoleId.isEmpty }
        var canExchange: Bool { canTakeAward && !appOpenid.isEmpty && !accessToken.isEmpty }
    }

    // MARK: - 公共参数

    static func commonParams(_ c: Credentials) -> [(String, String)] {
        [
            ("userId", c.userId),
            ("sPartition", c.sPartition),
            ("sRoleId", c.sRoleId),
            ("uin", c.uin),
            ("toUin", c.uin),
            ("token", c.token),
            ("uniqueRoleId", c.uniqueRoleId),
            ("gameId", "1006"),
            ("game_code", "dnf"),
            ("cGameId", "1006"),
            ("appid", c.appid),
            ("appOpenid", c.appOpenid),
            ("accessToken", c.accessToken),
        ]
    }

    // MARK: - 签名

    /// 等价 js 的 encodeURIComponent，且与 djc_helper 的 encrypt.py 逐字符对齐
    ///
    /// 关键差异：Python 版是 `quote(raw, safe="").replace("~", "%7E")`，
    /// 也就是 **`~` 也要编码成 %7E**。js 的 encodeURIComponent 本身不编码 ~，
    /// 但 djc_helper 明确做了替换，服务端按这个校验，所以必须跟。
    static func encodeURIComponent(_ s: String) -> String {
        // 只保留字母数字和 -_. 三个符号，其余全编码
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// 参数按 key 升序拼 "k=v&k=v"
    static func signatureData(_ params: [(String, String)]) -> String {
        params
            .sorted { $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
    }

    /// HMAC-SHA1 后 base64；GET 需要再 url 编码
    static func sign(method: String, path: String, postData: String) -> String {
        let raw = "\(method)&\(encodeURIComponent(path))&\(encodeURIComponent(postData))"
        guard let keyData = signSecret.data(using: .utf8),
              let msgData = raw.data(using: .utf8) else { return "" }

        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        keyData.withUnsafeBytes { keyPtr in
            msgData.withUnsafeBytes { msgPtr in
                CCHmac(
                    CCHmacAlgorithm(kCCHmacAlgSHA1),
                    keyPtr.baseAddress, keyData.count,
                    msgPtr.baseAddress, msgData.count,
                    &digest
                )
            }
        }
        let b64 = Data(digest).base64EncodedString()

        if method == "GET" {
            // 放 query string，需要 url 编码
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-_.~")
            return b64.addingPercentEncoding(withAllowedCharacters: allowed) ?? b64
        }
        return b64
    }

    // MARK: - 请求构造

    /// 组装带签名的完整参数列表
    static func signedParams(
        _ c: Credentials,
        method: String,
        api: String,
        extra: [String: String] = [:]
    ) -> [(String, String)] {
        var all = commonParams(c)
        for (k, v) in extra { all.append((k, v)) }
        all.append(("tghappid", tghAppid))
        all.append(("cRand", "\(Int(Date().timeIntervalSince1970 * 1000))"))

        let data = signatureData(all)
        let sig = sign(method: method, path: "\(basePath)\(api)", postData: data)
        all.append(("sig", sig))
        return all
    }

    static func urlString(_ params: [(String, String)]) -> String {
        let q = params
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.1)" }
            .joined(separator: "&")
        return "https://\(baseHost)\(basePath)\(q.isEmpty ? "" : "?" + q)"
    }

    /// POST 用 form-urlencoded body（参数保持签名时的原始值，不额外编码）
    static func bodyString(_ params: [(String, String)]) -> String {
        params
            .map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.1)" }
            .joined(separator: "&")
    }
}
