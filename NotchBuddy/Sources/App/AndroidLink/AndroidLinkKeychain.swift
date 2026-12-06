import CommonCrypto
import CryptoKit
import Foundation
import Security

// MARK: Keychain

/// The Mac's Keychain, through the app's own `Keychain` helper (generic passwords, this device only,
/// never synced).
final class AndroidLinkKeychainStore: AndroidLinkSecretStore {
    func get(_ key: String) -> String? { Keychain.load(key: key) }

    func set(_ key: String, _ value: String) -> Bool {
        Keychain.save(key: key, value: value)
        return Keychain.load(key: key) == value
    }
}

/// The `SecIdentity` TLS needs, made from the stored certificate and key.
/// On macOS 15+, imports an ephemeral in-memory PKCS#12 bundle (`kSecImportToMemoryOnly`) so no
/// Keychain database file is ever created and macOS never prompts for a keychain password or
/// auto-locks after 5 minutes / sleep. Falls back to the default Keychain on older macOS versions.
enum AndroidLinkSecIdentity {
    private static let label = "Coucou Android link"

    static func make(for identity: AndroidLinkIdentity) -> SecIdentity? {
        remove()
        if #available(macOS 15.0, *), let inMemory = makeInMemoryPKCS12(for: identity) {
            return inMemory
        }
        return makeViaDefaultKeychain(for: identity)
    }

    @available(macOS 15.0, *)
    private static func makeInMemoryPKCS12(for identity: AndroidLinkIdentity) -> SecIdentity? {
        let pass = AndroidLinkProtocol.randomToken()
        guard let pfx = buildPKCS12(for: identity, password: pass) else { return nil }
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: pass,
            kSecImportToMemoryOnly as String: kCFBooleanTrue!,
        ]
        var rawItems: CFArray?
        let status = SecPKCS12Import(pfx as CFData, options as CFDictionary, &rawItems)
        guard status == errSecSuccess,
              let items = rawItems as? [[String: Any]] else {
            return nil
        }
        for item in items {
            if let ref = item[kSecImportItemIdentity as String],
               CFGetTypeID(ref as CFTypeRef) == SecIdentityGetTypeID() {
                return (ref as! SecIdentity)
            }
        }
        return nil
    }

    /// Pure-Swift PKCS#12 (RFC 7292) builder using PBES2 (PBKDF2-HMAC-SHA256 + AES-256-CBC) and
    /// HMAC-SHA256 MAC. Kept strictly in memory and consumed immediately by `SecPKCS12Import`.
    private static func buildPKCS12(for identity: AndroidLinkIdentity, password: String) -> Data? {
        func oct(_ bytes: [UInt8]) -> [UInt8] { AndroidLinkDER.tlv(0x04, bytes) }
        func oid(_ bytes: [UInt8]) -> [UInt8] { AndroidLinkDER.tlv(0x06, bytes) }
        func ctx(_ n: UInt8, _ bytes: [UInt8]) -> [UInt8] { AndroidLinkDER.tlv(0xA0 | n, bytes) }

        let certDer = Array(identity.certificateDER)
        let sec1 = AndroidLinkDER.sequence([
            AndroidLinkDER.integer([0x01]),
            oct(Array(identity.privateKey.rawRepresentation)),
            ctx(1, AndroidLinkDER.bitString(Array(identity.privateKey.publicKey.x963Representation))),
        ])
        let pkcs8 = AndroidLinkDER.sequence([
            AndroidLinkDER.integer([0x00]),
            AndroidLinkDER.sequence([AndroidLinkDER.oidEcPublicKey, AndroidLinkDER.oidPrime256v1]),
            oct(sec1),
        ])

        let oidData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
        let oidShroudedKeyBag: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x02]
        let oidCertBag: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x03]
        let oidX509Cert: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x16, 0x01]
        let oidLocalKeyID: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x15]
        let oidSHA256: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]
        let oidPBES2: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0D]
        let oidPBKDF2: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x05, 0x0C]
        let oidHmacSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x02, 0x09]
        let oidAES256CBC: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2A]

        let iterations: UInt32 = 100
        let encSalt = randomBytes(16)
        let iv = randomBytes(16)
        guard let encKey = encryptPBES2(plaintext: pkcs8, password: password, salt: encSalt, iv: iv, iterations: iterations) else {
            return nil
        }

        let kdfParams = AndroidLinkDER.sequence([
            oct(encSalt),
            AndroidLinkDER.integer([UInt8(iterations)]),
            AndroidLinkDER.sequence([oid(oidHmacSHA256), [0x05, 0x00]]),
        ])
        let pbes2Alg = AndroidLinkDER.sequence([
            oid(oidPBES2),
            AndroidLinkDER.sequence([
                AndroidLinkDER.sequence([oid(oidPBKDF2), kdfParams]),
                AndroidLinkDER.sequence([oid(oidAES256CBC), oct(iv)]),
            ]),
        ])
        let encPKI = AndroidLinkDER.sequence([pbes2Alg, oct(encKey)])

        let keyID = Array(SHA256.hash(data: Data(certDer)).prefix(20))
        let localKeyAttr = AndroidLinkDER.set([
            AndroidLinkDER.sequence([oid(oidLocalKeyID), AndroidLinkDER.set([oct(keyID)])]),
        ])

        let keyBag = AndroidLinkDER.sequence([oid(oidShroudedKeyBag), ctx(0, encPKI), localKeyAttr])
        let certBagVal = AndroidLinkDER.sequence([oid(oidX509Cert), ctx(0, oct(certDer))])
        let certBag = AndroidLinkDER.sequence([oid(oidCertBag), ctx(0, certBagVal), localKeyAttr])

        let keySafe = AndroidLinkDER.sequence([oid(oidData), ctx(0, oct(AndroidLinkDER.sequence([keyBag])))])
        let certSafe = AndroidLinkDER.sequence([oid(oidData), ctx(0, oct(AndroidLinkDER.sequence([certBag])))])
        let authSafe = AndroidLinkDER.sequence([certSafe, keySafe])
        let pfxAuthSafe = AndroidLinkDER.sequence([oid(oidData), ctx(0, oct(authSafe))])

        let macSalt = randomBytes(16)
        let macKey = pkcs12MacKeySHA256(password: password, salt: macSalt, iterations: Int(iterations))
        let macBytes = Array(HMAC<SHA256>.authenticationCode(for: Data(authSafe), using: SymmetricKey(data: macKey)))
        let digestAlg = AndroidLinkDER.sequence([oid(oidSHA256), [0x05, 0x00]])
        let digestInfo = AndroidLinkDER.sequence([digestAlg, oct(macBytes)])
        let macData = AndroidLinkDER.sequence([digestInfo, oct(macSalt), AndroidLinkDER.integer([UInt8(iterations)])])

        return Data(AndroidLinkDER.sequence([AndroidLinkDER.integer([0x03]), pfxAuthSafe, macData]))
    }

    private static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let st = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if st != errSecSuccess {
            for i in 0..<count { bytes[i] = UInt8.random(in: 0...255) }
        }
        return bytes
    }

    private static func pkcs12MacKeySHA256(password: String, salt: [UInt8], iterations: Int) -> [UInt8] {
        let u = 32
        let v = 64
        let dBlock = [UInt8](repeating: 3, count: v)
        var pwBytes: [UInt8] = []
        for cu in password.utf16 {
            pwBytes.append(UInt8(cu >> 8))
            pwBytes.append(UInt8(cu & 0xFF))
        }
        pwBytes.append(contentsOf: [0, 0])
        var pBlock: [UInt8] = []
        let pLen = v * ((pwBytes.count + v - 1) / v)
        for i in 0..<pLen { pBlock.append(pwBytes[i % pwBytes.count]) }
        var sBlock: [UInt8] = []
        let sLen = v * ((salt.count + v - 1) / v)
        for i in 0..<sLen { sBlock.append(salt[i % salt.count]) }
        let combined = sBlock + pBlock
        var aBlock = Array(SHA256.hash(data: Data(dBlock + combined)))
        for _ in 1..<iterations {
            aBlock = Array(SHA256.hash(data: Data(aBlock)))
        }
        return Array(aBlock.prefix(u))
    }

    private static func encryptPBES2(
        plaintext: [UInt8],
        password: String,
        salt: [UInt8],
        iv: [UInt8],
        iterations: UInt32
    ) -> [UInt8]? {
        var dk = [UInt8](repeating: 0, count: 32)
        let pw = Array(password.utf8)
        let kdfStatus = pw.withUnsafeBytes { pwPtr in
            salt.withUnsafeBytes { saltPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwPtr.bindMemory(to: Int8.self).baseAddress, pw.count,
                    saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &dk, dk.count
                )
            }
        }
        guard kdfStatus == kCCSuccess else { return nil }
        var out = [UInt8](repeating: 0, count: plaintext.count + kCCBlockSizeAES128)
        var outLen = 0
        let cryptStatus = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding),
            dk, dk.count,
            iv,
            plaintext, plaintext.count,
            &out, out.count,
            &outLen
        )
        guard cryptStatus == kCCSuccess else { return nil }
        return Array(out.prefix(outLen))
    }

    private static func makeViaDefaultKeychain(for identity: AndroidLinkIdentity) -> SecIdentity? {
        guard let cert = SecCertificateCreateWithData(nil, identity.certificateDER as CFData) else { return nil }
        let keyAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        guard let key = SecKeyCreateWithData(identity.privateKey.x963Representation as CFData, keyAttributes as CFDictionary, nil) else {
            return nil
        }
        let addKey: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: key,
            kSecAttrLabel as String: label,
        ]
        let addCert: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: cert,
            kSecAttrLabel as String: label,
        ]
        let keyStatus = SecItemAdd(addKey as CFDictionary, nil)
        let certStatus = SecItemAdd(addCert as CFDictionary, nil)
        guard keyStatus == errSecSuccess || keyStatus == errSecDuplicateItem,
              certStatus == errSecSuccess || certStatus == errSecDuplicateItem else {
            removeDefaultItems()
            return nil
        }
        var found: SecIdentity?
        let status = SecIdentityCreateWithCertificate(nil, cert, &found)
        if status == errSecSuccess, let found { return found }
        removeDefaultItems()
        return nil
    }

    private static func removeDefaultItems() {
        for cls in [kSecClassKey, kSecClassCertificate] {
            let query: [String: Any] = [kSecClass as String: cls, kSecAttrLabel as String: label]
            SecItemDelete(query as CFDictionary)
        }
    }

    /// Cleans up any legacy keychain entries or old temporary `.keychain-db` files.
    static func remove() {
        removeDefaultItems()
        let tmp = NSTemporaryDirectory()
        if let files = try? FileManager.default.contentsOfDirectory(atPath: tmp) {
            for name in files where name.hasPrefix("coucou-android-link-") && name.hasSuffix(".keychain-db") {
                try? FileManager.default.removeItem(atPath: (tmp as NSString).appendingPathComponent(name))
            }
        }
    }
}
