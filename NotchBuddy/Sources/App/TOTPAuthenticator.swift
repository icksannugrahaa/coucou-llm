import Foundation
import CryptoKit

enum TOTPAlgorithm: String, Codable, CaseIterable, Sendable, Identifiable {
    case sha1 = "SHA1"
    case sha256 = "SHA256"
    case sha512 = "SHA512"

    var id: String { rawValue }
}

struct TOTPAccount: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var issuer: String
    var account: String
    var secret: String
    var digits: Int = 6
    var period: Int = 30
    var algorithm: TOTPAlgorithm = .sha1
    var createdAt: Date = Date()

    var displayTitle: String {
        let trimmedIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIssuer.isEmpty { return trimmedIssuer }
        if !trimmedAccount.isEmpty { return trimmedAccount }
        return "2FA Account"
    }

    var displaySubtitle: String {
        let trimmedIssuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIssuer.isEmpty && !trimmedAccount.isEmpty { return trimmedAccount }
        return "\(digits) digits · \(period)s"
    }
}

struct ParsedTOTPInput: Equatable, Sendable {
    var issuer: String
    var account: String
    var secret: String
    var digits: Int
    var period: Int
    var algorithm: TOTPAlgorithm
}

enum TOTPGenerator {
    /// Decodes an RFC 4648 Base32 string (case-insensitive, ignores spaces, hyphens, and `=` padding).
    static func decodeBase32(_ input: String) -> Data? {
        let cleaned = input
            .uppercased()
            .filter { !$0.isWhitespace && $0 != "-" && $0 != "=" }
        guard !cleaned.isEmpty else { return nil }

        var bytes: [UInt8] = []
        bytes.reserveCapacity((cleaned.count * 5) / 8)
        var buffer: UInt32 = 0
        var bitsLeft = 0

        for scalar in cleaned.unicodeScalars {
            let val: UInt32
            switch scalar.value {
            case 65...90:  val = scalar.value - 65       // 'A'...'Z' -> 0...25
            case 50...55:  val = scalar.value - 50 + 26  // '2'...'7' -> 26...31
            default:       return nil
            }
            buffer = (buffer << 5) | val
            bitsLeft += 5
            if bitsLeft >= 8 {
                bitsLeft -= 8
                bytes.append(UInt8((buffer >> bitsLeft) & 0xFF))
            }
        }
        return bytes.isEmpty ? nil : Data(bytes)
    }

    /// Generates an RFC 6238 TOTP code from raw secret bytes.
    static func code(
        secretData: Data,
        at date: Date = Date(),
        digits: Int = 6,
        period: Int = 30,
        algorithm: TOTPAlgorithm = .sha1
    ) -> String? {
        guard !secretData.isEmpty, period > 0, (6...8).contains(digits) else { return nil }
        let counter = UInt64(max(0, Int64(floor(date.timeIntervalSince1970)))) / UInt64(period)
        var bigEndianCounter = counter.bigEndian
        let counterData = withUnsafeBytes(of: &bigEndianCounter) { Data($0) }
        let key = SymmetricKey(data: secretData)

        let digest: [UInt8]
        switch algorithm {
        case .sha1:
            digest = Array(HMAC<Insecure.SHA1>.authenticationCode(for: counterData, using: key))
        case .sha256:
            digest = Array(HMAC<SHA256>.authenticationCode(for: counterData, using: key))
        case .sha512:
            digest = Array(HMAC<SHA512>.authenticationCode(for: counterData, using: key))
        }

        guard let last = digest.last else { return nil }
        let offset = Int(last & 0x0F)
        guard offset + 3 < digest.count else { return nil }

        let binary =
            (UInt32(digest[offset] & 0x7F) << 24) |
            (UInt32(digest[offset + 1]) << 16) |
            (UInt32(digest[offset + 2]) << 8) |
            UInt32(digest[offset + 3])

        let modulo: UInt32 = digits == 8 ? 100_000_000 : digits == 7 ? 10_000_000 : 1_000_000
        let otp = binary % modulo
        return String(format: "%0\(digits)u", otp)
    }

    /// Generates an RFC 6238 TOTP code from a Base32-encoded secret.
    static func code(
        secretBase32: String,
        at date: Date = Date(),
        digits: Int = 6,
        period: Int = 30,
        algorithm: TOTPAlgorithm = .sha1
    ) -> String? {
        guard let data = decodeBase32(secretBase32) else { return nil }
        return code(secretData: data, at: date, digits: digits, period: period, algorithm: algorithm)
    }

    static func remainingSeconds(at date: Date = Date(), period: Int = 30) -> Int {
        let p = max(1, period)
        let elapsed = Int(floor(date.timeIntervalSince1970)) % p
        let positiveElapsed = elapsed < 0 ? elapsed + p : elapsed
        return p - positiveElapsed
    }

    static func remainingFraction(at date: Date = Date(), period: Int = 30) -> Double {
        let p = Double(max(1, period))
        let rem = p - date.timeIntervalSince1970.truncatingRemainder(dividingBy: p)
        let normalized = rem > p ? rem - p : (rem <= 0 ? p : rem)
        return min(1, max(0, normalized / p))
    }

    static func formatted(_ code: String) -> String {
        if code.count == 6 {
            return "\(code.prefix(3)) \(code.suffix(3))"
        }
        if code.count == 8 {
            return "\(code.prefix(4)) \(code.suffix(4))"
        }
        return code
    }

    /// Parses an `otpauth://totp/...` URI, `secret=...` query, `label|secret` / `label: secret` line, or raw Base32 secret.
    static func parseInput(_ raw: String) -> ParsedTOTPInput? {
        let wrappers = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`"))
        let trimmed = raw.trimmingCharacters(in: wrappers)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("otpauth://") {
            return parseOTPAuthURI(trimmed)
        }

        if trimmed.lowercased().contains("secret="),
           let parsed = parseOTPAuthURI("otpauth://totp/?\(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "?&")))") {
            return parsed
        }

        if decodeBase32(trimmed) != nil {
            let normalized = normalizeSecret(trimmed)
            return ParsedTOTPInput(issuer: "", account: "", secret: normalized, digits: 6, period: 30, algorithm: .sha1)
        }

        // Common 2FA export / 2fa.live formats: `email|pass|SECRET`, `label\tSECRET`, or `Label: SECRET`
        for sep in ["|", "\t"] {
            if trimmed.contains(sep) {
                let parts = trimmed.components(separatedBy: sep)
                    .map { $0.trimmingCharacters(in: wrappers) }
                    .filter { !$0.isEmpty }
                if let match = parts.reversed().first(where: { isLikelyBase32Token($0) }) {
                    let label = parts.first(where: { $0 != match }) ?? ""
                    return ParsedTOTPInput(
                        issuer: label.contains("@") ? "" : label,
                        account: label.contains("@") ? label : "",
                        secret: normalizeSecret(match),
                        digits: 6,
                        period: 30,
                        algorithm: .sha1
                    )
                }
            }
        }

        if let colon = trimmed.firstIndex(of: ":") {
            let label = String(trimmed[..<colon]).trimmingCharacters(in: wrappers)
            let rest = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: wrappers)
            if rest.lowercased().hasPrefix("otpauth://"), let parsed = parseOTPAuthURI(rest) {
                return parsed
            }
            if isLikelyBase32Token(rest) {
                return ParsedTOTPInput(
                    issuer: label.contains("@") ? "" : label,
                    account: label.contains("@") ? label : "",
                    secret: normalizeSecret(rest),
                    digits: 6,
                    period: 30,
                    algorithm: .sha1
                )
            }
        }

        return nil
    }

    /// Parses one or more newline-separated TOTP inputs.
    static func parseLines(_ raw: String) -> [ParsedTOTPInput] {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.compactMap { parseInput($0) }
    }

    private static func normalizeSecret(_ raw: String) -> String {
        raw.uppercased().filter { !$0.isWhitespace && $0 != "-" }
    }

    private static func isLikelyBase32Token(_ raw: String) -> Bool {
        let cleaned = raw.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "=" }
        return cleaned.count >= 8 && decodeBase32(raw) != nil
    }

    private static func parseOTPAuthURI(_ uri: String) -> ParsedTOTPInput? {
        guard let comps = URLComponents(string: uri),
              comps.host?.lowercased() == "totp",
              let items = comps.queryItems,
              let secret = items.first(where: { $0.name.lowercased() == "secret" })?.value,
              decodeBase32(secret) != nil else { return nil }

        let rawLabel = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .removingPercentEncoding ?? ""
        var issuer = items.first(where: { $0.name.lowercased() == "issuer" })?.value ?? ""
        var account = rawLabel
        if let colon = rawLabel.firstIndex(of: ":") {
            let prefix = String(rawLabel[..<colon]).trimmingCharacters(in: .whitespaces)
            let suffix = String(rawLabel[rawLabel.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if issuer.isEmpty { issuer = prefix }
            account = suffix
        }
        let digitsRaw = items.first(where: { $0.name.lowercased() == "digits" })?.value.flatMap(Int.init) ?? 6
        let digits = (6...8).contains(digitsRaw) ? digitsRaw : 6
        let periodRaw = items.first(where: { $0.name.lowercased() == "period" })?.value.flatMap(Int.init) ?? 30
        let period = (10...120).contains(periodRaw) ? periodRaw : 30
        let algRaw = items.first(where: { $0.name.lowercased() == "algorithm" })?.value?.uppercased() ?? "SHA1"
        let alg = TOTPAlgorithm(rawValue: algRaw) ?? .sha1
        return ParsedTOTPInput(
            issuer: issuer,
            account: account,
            secret: normalizeSecret(secret),
            digits: digits,
            period: period,
            algorithm: alg
        )
    }
}
