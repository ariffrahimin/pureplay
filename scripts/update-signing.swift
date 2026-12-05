// Ed25519 signing for Sparkle updates, compatible with Sparkle's own sign_update tool.
// The private key lives in your login Keychain (service "app.pureplay.sparkle"), or in the
// SPARKLE_PRIVATE_KEY environment variable on CI (base64 of the 32-byte key).
//
//   swift scripts/update-signing.swift generate      # create the key once; prints the public key
//   swift scripts/update-signing.swift public-key    # print the public key for Info.plist
//   swift scripts/update-signing.swift sign <file>   # print the file's signature (base64)
//
// To copy the private key for the GitHub secret:
//   security find-generic-password -s app.pureplay.sparkle -a ed25519 -w | pbcopy

import CryptoKit
import Foundation
import Security

let service = "app.pureplay.sparkle"
let account = "ed25519"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func keychainKey() -> String? {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
    ]
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
          let data = item as? Data
    else { return nil }
    return String(decoding: data, as: UTF8.self)
}

func privateKey() -> Curve25519.Signing.PrivateKey {
    let env = ProcessInfo.processInfo.environment["SPARKLE_PRIVATE_KEY"]
    guard let encoded = (env?.isEmpty == false ? env : nil) ?? keychainKey() else {
        fail("no signing key: set SPARKLE_PRIVATE_KEY or run `generate` first")
    }
    guard let raw = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw.prefix(32))
    else { fail("the signing key isn't a valid base64 Ed25519 key") }
    return key
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "generate":
    if keychainKey() != nil { fail("a key already exists in the Keychain (\(service)); not replacing it") }
    let key = Curve25519.Signing.PrivateKey()
    let add: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecAttrLabel as String: "PurePlay update signing key",
        kSecValueData as String: Data(key.rawRepresentation.base64EncodedString().utf8),
    ]
    let status = SecItemAdd(add as CFDictionary, nil)
    guard status == errSecSuccess else { fail("couldn't save the key to the Keychain (OSStatus \(status))") }
    print(key.publicKey.rawRepresentation.base64EncodedString())

case "public-key":
    print(privateKey().publicKey.rawRepresentation.base64EncodedString())

case "sign":
    guard args.count == 2 else { fail("usage: sign <file>") }
    guard let data = FileManager.default.contents(atPath: args[1]) else { fail("can't read \(args[1])") }
    let key = privateKey()
    let signature = try key.signature(for: data)
    guard key.publicKey.isValidSignature(signature, for: data) else { fail("signature didn't verify") }
    print(signature.base64EncodedString())

default:
    fail("usage: update-signing.swift generate | public-key | sign <file>")
}
