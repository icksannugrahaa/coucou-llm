import Foundation
import Security

struct PasswordGeneratorOptions: Equatable, Sendable {
    var length: Int = 20
    var uppercase: Bool = true
    var lowercase: Bool = true
    var numbers: Bool = true
    var symbols: Bool = true
    var excludeAmbiguous: Bool = false
}

enum PasswordStrength: String, Equatable, Sendable {
    case weak = "Weak"
    case fair = "Fair"
    case strong = "Strong"
    case veryStrong = "Very Strong"
}

struct PasswordEntry: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var title: String
    var username: String
    var password: String
    var url: String = ""
    var notes: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty { return u }
        let acct = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !acct.isEmpty { return acct }
        return "Password"
    }

    var displaySubtitle: String {
        let acct = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !acct.isEmpty { return acct }
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty { return u }
        return "\(password.count) chars"
    }
}

enum PasswordGenerator {
    private static let upperChars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let lowerChars = Array("abcdefghijklmnopqrstuvwxyz")
    private static let numberChars = Array("0123456789")
    private static let symbolChars = Array("!@#$%^&*()-_=+[]{}|;:,.<>?")
    private static let ambiguousSet: Set<Character> = Set("0Oo1lI|")

    static func characterPools(for options: PasswordGeneratorOptions) -> [[Character]] {
        var pools: [[Character]] = []
        if options.uppercase { pools.append(filter(upperChars, excludeAmbiguous: options.excludeAmbiguous)) }
        if options.lowercase { pools.append(filter(lowerChars, excludeAmbiguous: options.excludeAmbiguous)) }
        if options.numbers { pools.append(filter(numberChars, excludeAmbiguous: options.excludeAmbiguous)) }
        if options.symbols { pools.append(filter(symbolChars, excludeAmbiguous: options.excludeAmbiguous)) }
        pools = pools.filter { !$0.isEmpty }
        if pools.isEmpty {
            pools = [filter(lowerChars, excludeAmbiguous: options.excludeAmbiguous)]
        }
        return pools
    }

    static func generate(options: PasswordGeneratorOptions = PasswordGeneratorOptions()) -> String {
        let len = min(128, max(4, options.length))
        let pools = characterPools(for: options)
        let combined = pools.flatMap { $0 }
        guard !combined.isEmpty else { return "" }

        var chars: [Character] = []
        chars.reserveCapacity(len)

        // Ensure at least one character from each selected character class
        if len >= pools.count {
            for pool in pools {
                chars.append(pool[secureRandomIndex(upperBound: pool.count)])
            }
        }
        while chars.count < len {
            chars.append(combined[secureRandomIndex(upperBound: combined.count)])
        }

        // Cryptographically secure Fisher-Yates shuffle
        if chars.count > 1 {
            for i in stride(from: chars.count - 1, through: 1, by: -1) {
                let j = secureRandomIndex(upperBound: i + 1)
                if i != j { chars.swapAt(i, j) }
            }
        }
        return String(chars)
    }

    static func entropyBits(for password: String, options: PasswordGeneratorOptions) -> Double {
        guard !password.isEmpty else { return 0 }
        let poolSize = Set(characterPools(for: options).flatMap { $0 }).count
        guard poolSize > 1 else { return 0 }
        return Double(password.count) * log2(Double(poolSize))
    }

    static func strength(entropyBits: Double) -> PasswordStrength {
        if entropyBits < 45 { return .weak }
        if entropyBits < 65 { return .fair }
        if entropyBits < 90 { return .strong }
        return .veryStrong
    }

    private static func filter(_ chars: [Character], excludeAmbiguous: Bool) -> [Character] {
        guard excludeAmbiguous else { return chars }
        return chars.filter { !ambiguousSet.contains($0) }
    }

    private static func secureRandomIndex(upperBound: Int) -> Int {
        guard upperBound > 1 else { return 0 }
        let bound = UInt32(upperBound)
        let limit = UInt32.max - (UInt32.max % bound)
        var value: UInt32 = 0
        while true {
            let status = withUnsafeMutableBytes(of: &value) { buf in
                SecRandomCopyBytes(kSecRandomDefault, buf.count, buf.baseAddress!)
            }
            if status != errSecSuccess {
                return Int.random(in: 0..<upperBound)
            }
            if value < limit {
                return Int(value % bound)
            }
        }
    }
}
