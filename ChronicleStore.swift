// 编年史 URL / 参数解析 + 凭据持久化

import Foundation

enum ChronicleURLParser {

    struct Result {
        var cred = ChronicleAPI.Credentials()
        var found: [String] = []
    }

    /// 已知参数名 → 字段
    private static let keyMap: [String: String] = [
        "userid": "userId",
        "token": "token",
        "uniqueroleid": "uniqueRoleId",
        "uin": "uin",
        "spartition": "sPartition",
        "sroleid": "sRoleId",
        "appopenid": "appOpenid",
        "accesstoken": "accessToken",
        "openid": "appOpenid",       // 编年史里的 openid 就是 appOpenid 用途
        "partition": "sPartition",
        "roleid": "sRoleId",
    ]

    static func parse(_ text: String) -> Result {
        var r = Result()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return r }

        // 统一分隔：& ; 换行 都算
        var norm = trimmed
        for sep in ["\n", "\r", ";", ","] {
            norm = norm.replacingOccurrences(of: sep, with: "&")
        }

        // 去掉 URL 前缀
        if let qIdx = norm.firstIndex(of: "?") {
            norm = String(norm[norm.index(after: qIdx)...])
        }

        for chunk in norm.split(separator: "&") {
            let piece = chunk.trimmingCharacters(in: .whitespaces)
            guard let eq = piece.firstIndex(of: "=") else { continue }
            let rawKey = String(piece[piece.startIndex..<eq])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            var val = String(piece[piece.index(after: eq)...])
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))

            // URL 解码
            val = val.removingPercentEncoding ?? val
            guard !val.isEmpty else { continue }

            guard let field = keyMap[rawKey] else { continue }
            apply(field: field, value: val, into: &r)
        }

        return r
    }

    private static func apply(field: String, value: String, into r: inout Result) {
        switch field {
        case "userId": r.cred.userId = value
        case "token": r.cred.token = value
        case "uniqueRoleId": r.cred.uniqueRoleId = value
        case "uin":
            // 编年史的 uin 是纯数字，去掉可能的 o 前缀
            r.cred.uin = value.hasPrefix("o") ? String(value.dropFirst()) : value
        case "sPartition": r.cred.sPartition = value
        case "sRoleId": r.cred.sRoleId = value
        case "appOpenid": r.cred.appOpenid = value
        case "accessToken": r.cred.accessToken = value
        default: return
        }
        if !r.found.contains(field) { r.found.append(field) }
    }
}

// MARK: - 持久化

final class ChronicleStore: ObservableObject {

    static let shared = ChronicleStore()

    @Published private(set) var cred = ChronicleAPI.Credentials()

    private let key = "dnfhelper.chronicle.cred"

    private init() { load() }

    func load() {
        guard let d = UserDefaults.standard.dictionary(forKey: key) else { return }
        var c = ChronicleAPI.Credentials()
        c.userId = d["userId"] as? String ?? ""
        c.token = d["token"] as? String ?? ""
        c.uniqueRoleId = d["uniqueRoleId"] as? String ?? ""
        c.uin = d["uin"] as? String ?? ""
        c.sPartition = d["sPartition"] as? String ?? ""
        c.sRoleId = d["sRoleId"] as? String ?? ""
        c.appOpenid = d["appOpenid"] as? String ?? ""
        c.accessToken = d["accessToken"] as? String ?? ""
        cred = c
    }

    func save(_ c: ChronicleAPI.Credentials) {
        cred = c
        let d: [String: String] = [
            "userId": c.userId,
            "token": c.token,
            "uniqueRoleId": c.uniqueRoleId,
            "uin": c.uin,
            "sPartition": c.sPartition,
            "sRoleId": c.sRoleId,
            "appOpenid": c.appOpenid,
            "accessToken": c.accessToken,
        ]
        UserDefaults.standard.set(d, forKey: key)
    }
}
