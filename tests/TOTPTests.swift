import Foundation

@main
struct TOTPTests {
    static func main() {
        // RFC 6238 Appendix B test vectors (secret = "12345678901234567890" = GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ)
        let sha1Secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        precondition(TOTPGenerator.code(secretBase32: sha1Secret, at: Date(timeIntervalSince1970: 59), digits: 8, period: 30, algorithm: .sha1) == "94287082")
        precondition(TOTPGenerator.code(secretBase32: sha1Secret, at: Date(timeIntervalSince1970: 1_111_111_109), digits: 8, period: 30, algorithm: .sha1) == "07081804")
        precondition(TOTPGenerator.code(secretBase32: sha1Secret, at: Date(timeIntervalSince1970: 1_234_567_890), digits: 8, period: 30, algorithm: .sha1) == "89005924")
        precondition(TOTPGenerator.code(secretBase32: sha1Secret, at: Date(timeIntervalSince1970: 2_000_000_000), digits: 8, period: 30, algorithm: .sha1) == "69279037")

        // 6-digit formatting & whitespace/hyphen tolerance
        let spaced = "gezd gnbv-gy3t qojq gezd gnbv gy3t qojq"
        let code6 = TOTPGenerator.code(secretBase32: spaced, at: Date(timeIntervalSince1970: 59), digits: 6, period: 30, algorithm: .sha1)
        precondition(code6 == "287082")
        precondition(TOTPGenerator.formatted(code6!) == "287 082")

        // SHA-256 & SHA-512 RFC 6238 vectors
        let sha256Data = Data("12345678901234567890123456789012".utf8)
        let sha512Data = Data("1234567890123456789012345678901234567890123456789012345678901234".utf8)
        precondition(TOTPGenerator.code(secretData: sha256Data, at: Date(timeIntervalSince1970: 59), digits: 8, period: 30, algorithm: .sha256) == "46119246")
        precondition(TOTPGenerator.code(secretData: sha512Data, at: Date(timeIntervalSince1970: 59), digits: 8, period: 30, algorithm: .sha512) == "90693936")

        // Invalid Base32 rejected
        precondition(TOTPGenerator.decodeBase32("INVALID!189") == nil)
        precondition(TOTPGenerator.parseInput("not-a-valid-secret-1890") == nil)

        // otpauth:// URI parsing
        let uri = "otpauth://totp/GitHub:icksan%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub&digits=6&period=30&algorithm=SHA1"
        let parsed = TOTPGenerator.parseInput(uri)
        precondition(parsed?.issuer == "GitHub")
        precondition(parsed?.account == "icksan@example.com")
        precondition(parsed?.secret == "JBSWY3DPEHPK3PXP")
        precondition(parsed?.digits == 6 && parsed?.period == 30 && parsed?.algorithm == .sha1)

        // Wrapped, delimited, query-fragment, and multi-line 2FA formats
        let quoted = TOTPGenerator.parseInput("`JBSWY3DPEHPK3PXP`")
        precondition(quoted?.secret == "JBSWY3DPEHPK3PXP")

        let piped = TOTPGenerator.parseInput("user@example.com|hunter2|JBSWY3DPEHPK3PXP")
        precondition(piped?.account == "user@example.com" && piped?.secret == "JBSWY3DPEHPK3PXP")

        let labeled = TOTPGenerator.parseInput("GitHub: JBSW Y3DP EHPK 3PXP")
        precondition(labeled?.issuer == "GitHub" && labeled?.secret == "JBSWY3DPEHPK3PXP")

        let queryOnly = TOTPGenerator.parseInput("secret=JBSWY3DPEHPK3PXP&issuer=Cloudflare&digits=8")
        precondition(queryOnly?.issuer == "Cloudflare" && queryOnly?.secret == "JBSWY3DPEHPK3PXP" && queryOnly?.digits == 8)

        let multi = TOTPGenerator.parseLines("GitHub: JBSWY3DPEHPK3PXP\nuser@mail.com|pass|GEZDGNBVGY3TQOJQ")
        precondition(multi.count == 2)
        precondition(multi[0].secret == "JBSWY3DPEHPK3PXP" && multi[1].secret == "GEZDGNBVGY3TQOJQ")

        // Remaining seconds bounds
        precondition(TOTPGenerator.remainingSeconds(at: Date(timeIntervalSince1970: 0), period: 30) == 30)
        precondition(TOTPGenerator.remainingSeconds(at: Date(timeIntervalSince1970: 29), period: 30) == 1)
        precondition(TOTPGenerator.remainingSeconds(at: Date(timeIntervalSince1970: 30), period: 30) == 30)

        print("TOTP tests passed: RFC 6238 SHA1/SHA256/SHA512 vectors, Base32, otpauth URI, countdown")
    }
}
