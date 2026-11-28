import Foundation
import Security

/// 把連線設定（含密碼）以 JSON 存進 macOS Keychain 的「一般密碼」項目。
/// account 用主機的 favoriteKey（有 MAC 用 MAC），換 IP 也找得到。
public struct CredentialStore: Sendable {
    public let service: String

    public init(service: String = "local.netscanner.snmp") { self.service = service }

    public func save<T: Encodable>(_ value: T, account: String) throws {
        let data = try JSONEncoder().encode(value)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "NetScanner SNMP (\(account))"
            try check(SecItemAdd(add as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    public func load<T: Decodable>(_ type: T.Type, account: String) -> T? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public func delete(account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? "Keychain \(status)"])
        }
    }
}

/// 可跨執行緒設定的取消旗標
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.withLock { value } }
    func cancel() { lock.withLock { value = true } }
}

extension SNMPClient {
    /// 在背景執行緒走訪，結果以串流回傳；取消迭代即停止
    public static func walkStream(host: UInt32, credentials: SNMPCredentials, root: OID, limit: Int = 10_000)
        -> AsyncThrowingStream<SNMPVarBind, Error> {
        AsyncThrowingStream { cont in
            let flag = CancelFlag()
            cont.onTermination = { _ in flag.cancel() }
            Thread.detachNewThread {
                do {
                    let client = try SNMPClient(host: host, credentials: credentials)
                    try client.walk(root, limit: limit) { vb in
                        cont.yield(vb)
                        return !flag.isCancelled
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
        }
    }
}
