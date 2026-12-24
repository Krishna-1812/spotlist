import Foundation
import Security

/// The share sheet's key, in the one spot of the iPhone's keychain that Spotlist and its share extension both open.
/// (A free Apple ID allows this, unlike App Groups.) The app gives the key to the server whenever someone is signed
/// in, so the share sheet can save straight away, the very first time included. The key can only add links to the
/// account: see POST /api/share in backend/app/main.py. It never leaves this phone in a backup.
enum ShareKey {
  /// "<team>.app.spotlist.shared", from Info.plist: Xcode fills in the team. The same name is in both entitlements.
  private static var place: [CFString: Any]? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "SharedKeychainGroup") as? String, !group.isEmpty
    else { return nil }
    return [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: "app.spotlist.share-key",
      kSecAttrAccount: "share",
      kSecAttrAccessGroup: group,
    ]
  }

  /// The key both use, made the first time either of them asks. `seed` is a key from before they shared one, kept
  /// so that a share sheet the server already knows goes on working. Nil if the keychain can't be used.
  static func readOrMake(seed: String?) -> String? {
    guard let place = place else { return nil }
    let (status, found) = read(place)
    if let found = found { return found }
    guard status == errSecItemNotFound else { return nil }
    let key = usable(seed) ?? random()
    var item = place
    item[kSecValueData] = Data(key.utf8)
    item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    switch SecItemAdd(item as CFDictionary, nil) {
    case errSecSuccess: return key
    case errSecDuplicateItem: return read(place).1  // the other one made it a moment ago
    default: return nil
    }
  }

  static func random() -> String {
    (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
  }

  private static func read(_ place: [CFString: Any]) -> (OSStatus, String?) {
    var ask = place
    ask[kSecReturnData] = true
    var out: CFTypeRef?
    let status = SecItemCopyMatching(ask as CFDictionary, &out)
    return (status, usable((out as? Data).flatMap { String(data: $0, encoding: .utf8) }))
  }

  private static func usable(_ key: String?) -> String? {
    guard let key = key, (16...100).contains(key.count) else { return nil }
    return key
  }
}
