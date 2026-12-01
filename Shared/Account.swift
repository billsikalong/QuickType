import Foundation
import Security

struct Account: Codable {
    var workspace = ""
    var key = ""
    var endpoint: URL? {
        guard workspace.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil, !key.isEmpty else { return nil }
        return URL(string: "wss://\(workspace).cn-beijing.maas.aliyuncs.com/api-ws/v1/inference")
    }
    private static var query: [String: Any] {
        [kSecAttrAccessGroup as String: Bundle.main.object(forInfoDictionaryKey: "SharedKeychainGroup") as? String ?? "",
         kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "QuickType.Qwen.cn-beijing",
         kSecAttrAccount as String: "personal"]
    }
    static func read() -> Account {
        var query = self.query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = try? JSONDecoder().decode(Self.self, from: data) else { return Account() }
        return value
    }
    func save() throws {
        let attrs: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(self),
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(Self.query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(Self.query.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
