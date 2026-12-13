import Foundation

/// 从粘贴的文本里解析凭据。
/// 支持多种格式，因为来源可能五花八门：
///   1. 完整 cookie 串：`uin=o123; skey=@abc; openid=xxx; access_token=yyy`
///   2. 一行一个：`uin=o123` 换行 `skey=@abc`
///   3. JSON：`{"uin":"o123","skey":"@abc"}`
///   4. 直接贴 skey 值（单值）
///   5. URL 查询串：`?uin=o123&skey=@abc`
enum CredentialParser {

    struct Result {
        var capture = LoginCapture()
        var recognizedKeys: [String] = []
        var raw: String = ""
    }

    /// 已知字段名 → 归一化后的键
    private static let aliasMap: [String: String] = [
        "uin": "uin",
        "skey": "skey",
        "openid": "openid",
        "access_token": "accessToken",
        "accesstoken": "accessToken",
        "access-token": "accessToken",
        "p_skey": "pSkey",
        "p_skey2": "pSkey",
        "pskey": "pSkey",
    ]

    static func parse(_ text: String) -> Result {
        var result = Result()
        result.raw = text

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return result }

        // 1) 先试 JSON
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in obj {
                apply(key: k, value: "\(v)", into: &result)
            }
            if !result.recognizedKeys.isEmpty { return result }
        }

        // 2) 统一分隔符：; & 换行 都当分隔
        var normalized = trimmed
        for sep in ["&", "\n", "\r", ";", ","] {
            normalized = normalized.replacingOccurrences(of: sep, with: ";")
        }

        var pairs: [(String, String)] = []
        for chunk in normalized.split(separator: ";") {
            let piece = chunk.trimmingCharacters(in: .whitespaces)
            guard !piece.isEmpty else { continue }
            // 去掉可能的前缀 "Cookie:" 之类
            let cleaned = piece.hasPrefix("Cookie:") ? String(piece.dropFirst(7)).trimmingCharacters(in: .whitespaces) : piece
            if let eq = cleaned.firstIndex(of: "=") {
                let key = String(cleaned[cleaned.startIndex..<eq]).trimmingCharacters(in: .whitespaces)
                var val = String(cleaned[cleaned.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                // 去掉包裹的引号
                val = val.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                pairs.append((key, val))
            }
        }

        for (k, v) in pairs {
            apply(key: k, value: v, into: &result)
        }

        // 3) 什么都没解析到，且整串看起来像 skey（@ 开头），就当 skey
        if result.recognizedKeys.isEmpty, trimmed.hasPrefix("@"), !trimmed.contains("=") {
            result.capture.skey = trimmed
            result.recognizedKeys = ["skey"]
        }

        return result
    }

    private static func apply(key: String, value: String, into result: inout Result) {
        let lower = key.lowercased().trimmingCharacters(in: .whitespaces)
        guard let canonical = aliasMap[lower] else { return }
        guard !value.isEmpty else { return }

        switch canonical {
        case "uin":
            // 归一化：确保带 o 前缀
            if value.hasPrefix("o") {
                result.capture.uin = value
            } else if value.allSatisfy({ $0.isNumber }) {
                result.capture.uin = "o\(value)"
            } else {
                result.capture.uin = value
            }
        case "skey":
            result.capture.skey = value
        case "openid":
            result.capture.openid = value
        case "accessToken":
            result.capture.accessToken = value
        default:
            return  // pSkey 等暂不落库
        }

        if !result.recognizedKeys.contains(canonical) {
            result.recognizedKeys.append(canonical)
        }
    }
}
