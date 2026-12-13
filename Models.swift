import Foundation
import Combine
import Security

// MARK: - 账号

struct Account: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String = "默认账号"
    var uin: String = ""
    var skey: String = ""
    var openid: String = ""
    var accessToken: String = ""
    var deviceID: String = ""

    var qq: String {
        guard uin.hasPrefix("o") else { return uin }
        return String(uin.dropFirst().drop(while: { $0 == "0" }))
    }

    var isValid: Bool {
        !uin.isEmpty && !skey.isEmpty && !deviceID.isEmpty
    }

    var hasQC: Bool {
        !openid.isEmpty && !accessToken.isEmpty
    }

    mutating func ensureDeviceID() {
        if deviceID.isEmpty { deviceID = Account.newDeviceID() }
    }

    static func newDeviceID() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buf -> Int32 in
            guard let base = buf.baseAddress else { return -1 }
            return SecRandomCopyBytes(kSecRandomDefault, 32, base)
        }
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        var rng = SystemRandomNumberGenerator()
        var out = ""
        for _ in 0..<32 {
            out += String(format: "%02x", UInt8.random(in: 0...255, using: &rng))
        }
        return out
    }
}

// MARK: - 账号持久化（Keychain）

final class AccountStore: ObservableObject {

    static let shared = AccountStore()

    @Published private(set) var accounts: [Account] = []

    private let service = "com.local.dnfhelper.app"
    private let listKey = "dnfhelper.account.list"

    private init() { load() }

    func load() {
        guard let raw = UserDefaults.standard.array(forKey: listKey) as? [[String: String]] else {
            accounts = []
            return
        }
        var loaded: [Account] = []
        for dict in raw {
            guard let idStr = dict["id"], let id = UUID(uuidString: idStr) else { continue }
            var acc = Account(id: id, name: dict["name"] ?? "账号")
            acc.uin = readKeychain(id: id, field: "uin") ?? ""
            acc.skey = readKeychain(id: id, field: "skey") ?? ""
            acc.openid = readKeychain(id: id, field: "openid") ?? ""
            acc.accessToken = readKeychain(id: id, field: "accessToken") ?? ""
            acc.deviceID = readKeychain(id: id, field: "deviceID") ?? ""
            acc.ensureDeviceID()
            loaded.append(acc)
        }
        accounts = loaded
    }

    func save(_ account: Account) {
        var acc = account
        acc.ensureDeviceID()

        writeKeychain(id: acc.id, field: "uin", value: acc.uin)
        writeKeychain(id: acc.id, field: "skey", value: acc.skey)
        writeKeychain(id: acc.id, field: "openid", value: acc.openid)
        writeKeychain(id: acc.id, field: "accessToken", value: acc.accessToken)
        writeKeychain(id: acc.id, field: "deviceID", value: acc.deviceID)

        if let idx = accounts.firstIndex(where: { $0.id == acc.id }) {
            accounts[idx] = acc
        } else {
            accounts.append(acc)
        }
        persistList()
    }

    func delete(_ account: Account) {
        for field in ["uin", "skey", "openid", "accessToken", "deviceID"] {
            deleteKeychain(id: account.id, field: field)
        }
        accounts.removeAll { $0.id == account.id }
        persistList()
    }

    private func persistList() {
        let raw: [[String: String]] = accounts.map { ["id": $0.id.uuidString, "name": $0.name] }
        UserDefaults.standard.set(raw, forKey: listKey)
    }

    private func baseQuery(id: UUID, field: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "\(id.uuidString).\(field)",
        ]
    }

    private func readKeychain(id: UUID, field: String) -> String? {
        var q = baseQuery(id: id, field: field)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8) else { return nil }
        return str
    }

    private func writeKeychain(id: UUID, field: String, value: String) {
        guard !value.isEmpty else {
            deleteKeychain(id: id, field: field)
            return
        }
        let q = baseQuery(id: id, field: field)
        let data = Data(value.utf8)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private func deleteKeychain(id: UUID, field: String) {
        SecItemDelete(baseQuery(id: id, field: field) as CFDictionary)
    }
}

// MARK: - 设置

final class SettingsStore: ObservableObject {

    static let shared = SettingsStore()

    @Published var requestIntervalSec: Double { didSet { save() } }
    @Published var signInEnabled: Bool { didSet { save() } }
    @Published var tasksEnabled: Bool { didSet { save() } }
    @Published var enabledActivities: Set<String> { didSet { save() } }

    private let key = "dnfhelper.settings"

    private init() {
        let d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        requestIntervalSec = d["interval"] as? Double ?? 1.5
        signInEnabled = d["signIn"] as? Bool ?? true
        tasksEnabled = d["tasks"] as? Bool ?? true
        if let arr = d["acts"] as? [String] {
            enabledActivities = Set(arr)
        } else {
            enabledActivities = Set(Endpoint.activities.map { $0.name })
        }
    }

    private func save() {
        let dict: [String: Any] = [
            "interval": requestIntervalSec,
            "signIn": signInEnabled,
            "tasks": tasksEnabled,
            "acts": Array(enabledActivities),
        ]
        UserDefaults.standard.set(dict, forKey: key)
    }

    func isOn(_ name: String) -> Bool { enabledActivities.contains(name) }

    func setOn(_ name: String, _ on: Bool) {
        if on { enabledActivities.insert(name) } else { enabledActivities.remove(name) }
    }
}
