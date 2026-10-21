import Foundation
import LocalAuthentication
import Security

/// iOS twin of the Android bio_vault contract: the password is kept in the Keychain behind
/// biometryCurrentSet (a new face / finger enrolled → the item is gone → KEY_INVALIDATED).
/// encrypt() returns a marker "blob" (the secret stays in the Keychain); decrypt() needs it.
enum WfBioVault {
  private static let service = "com.metaxperts.gwm.bio_vault"
  private static let account = "password"
  private static let blob = "ios-keychain:v1"

  static func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "available":
      var err: NSError?
      let ok = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
      result(ok ? "ok" : "NOT_AVAILABLE")
    case "encrypt":
      let text = args["text"] as? String ?? ""
      let title = args["title"] as? String ?? "Sign in"
      let ctx = LAContext()
      ctx.localizedCancelTitle = args["cancel"] as? String
      ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: title) { ok, e in
        DispatchQueue.main.async {
          if !ok { result(flutterError(e)); return }
          delete()
          guard let ac = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil) else {
            result(FlutterError(code: "FAILED", message: nil, details: nil)); return
          }
          let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: account,
            kSecAttrAccessControl as String: ac,
            kSecUseAuthenticationContext as String: ctx,
            kSecValueData as String: Data(text.utf8),
          ]
          let s = SecItemAdd(q as CFDictionary, nil)
          result(s == errSecSuccess ? blob : FlutterError(code: "FAILED", message: "\(s)", details: nil))
        }
      }
    case "decrypt":
      guard (args["blob"] as? String) == blob else { result(FlutterError(code: "BAD_BLOB", message: nil, details: nil)); return }
      let ctx = LAContext()
      ctx.localizedCancelTitle = args["cancel"] as? String
      ctx.localizedReason = args["title"] as? String ?? "Sign in"
      DispatchQueue.global(qos: .userInitiated).async {
        let q: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: service, kSecAttrAccount as String: account,
          kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
          kSecUseAuthenticationContext as String: ctx,
        ]
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        DispatchQueue.main.async {
          switch s {
          case errSecSuccess:
            if let d = out as? Data, let t = String(data: d, encoding: .utf8) { result(t) }
            else { result(FlutterError(code: "FAILED", message: nil, details: nil)) }
          case errSecUserCanceled: result(FlutterError(code: "CANCELLED", message: nil, details: nil))
          case errSecItemNotFound: result(FlutterError(code: "KEY_INVALIDATED", message: nil, details: nil))
          default: result(FlutterError(code: "FAILED", message: "\(s)", details: nil))
          }
        }
      }
    case "delete":
      delete(); result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func delete() {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: service, kSecAttrAccount as String: account]
    SecItemDelete(q as CFDictionary)
  }

  private static func flutterError(_ e: Error?) -> FlutterError {
    let code: String
    switch (e as? LAError)?.code {
    case .userCancel?, .appCancel?, .systemCancel?, .userFallback?: code = "CANCELLED"
    case .biometryLockout?: code = "LOCKOUT"
    case .biometryNotAvailable?, .biometryNotEnrolled?, .passcodeNotSet?: code = "NOT_AVAILABLE"
    default: code = "FAILED"
    }
    return FlutterError(code: code, message: e?.localizedDescription, details: nil)
  }
}
