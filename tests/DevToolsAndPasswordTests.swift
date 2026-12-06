import Foundation

@main
struct DevToolsAndPasswordTests {
    static func main() {
        // 1. JSON Prettify / Minify / Validation
        let messy = #"{"b":true,"a":[1,2,"hi"],"c":null}"#
        if case .valid(let pretty, let summary) = DevToolsJSON.format(messy, pretty: true) {
            precondition(pretty.contains("\"a\": ["))
            precondition(pretty.contains("\"b\": true"))
            precondition(pretty.contains("\"c\": null"))
            precondition(summary == "Object · 3 keys")
        } else {
            preconditionFailure("Expected valid pretty JSON")
        }

        if case .valid(let mini, _) = DevToolsJSON.format("{\n  \"z\": 1,\n  \"a\": false\n}", pretty: false) {
            precondition(mini == #"{"a":false,"z":1}"#)
        } else {
            preconditionFailure("Expected valid minified JSON")
        }

        if case .invalid(let err) = DevToolsJSON.format("{bad json}", pretty: true) {
            precondition(!err.isEmpty)
        } else {
            preconditionFailure("Expected invalid JSON error")
        }

        // 2. Timestamp Convert (WIB / UTC) + Days Between Timestamps
        let t1 = DevToolsTimestamp.parse("1700000000")!
        precondition(DevToolsTimestamp.unixSeconds(t1) == 1_700_000_000)
        precondition(DevToolsTimestamp.formatUTC(t1) == "2023-11-14 22:13:20 UTC")
        precondition(DevToolsTimestamp.formatWIB(t1) == "2023-11-15 05:13:20 WIB")

        let t1ms = DevToolsTimestamp.parse("1700000000000")!
        precondition(DevToolsTimestamp.unixSeconds(t1ms) == 1_700_000_000)

        let dStart = DevToolsTimestamp.parse("2026-01-01 00:00:00 UTC")!
        let dEnd = DevToolsTimestamp.parse("2026-01-15 06:30:00 UTC")!
        let diff = DevToolsTimestamp.diff(from: dStart, to: dEnd)
        precondition(diff.days == 14 && diff.hours == 6 && diff.minutes == 30 && diff.seconds == 0)
        precondition(abs(diff.exactDays - 14.2708333) < 0.001)
        precondition(diff.breakdown == "14d 6h 30m 0s")

        // 3. Color Hex / RGB / HSL / SwiftUI
        let col = DevToolsColor.parseHex("#60A5FA")!
        precondition(col.hexString == "#60A5FA")
        precondition(col.rgbString == "rgb(96, 165, 250)")
        precondition(col.swiftUIString == "Color(hex: \"#60A5FA\")")
        precondition(DevToolsColor.parseHex("fff")?.hexString == "#FFFFFF")
        precondition(DevToolsColor.parseHex("not-a-color") == nil)

        // 4. Password Generator (length, classes, excludeAmbiguous, entropy)
        var opts = PasswordGeneratorOptions(length: 24, uppercase: true, lowercase: true, numbers: true, symbols: true, excludeAmbiguous: true)
        let pw = PasswordGenerator.generate(options: opts)
        precondition(pw.count == 24)
        precondition(!pw.contains(where: { Set("0Oo1lI|").contains($0) }))
        let bits = PasswordGenerator.entropyBits(for: pw, options: opts)
        precondition(bits > 100 && PasswordGenerator.strength(entropyBits: bits) == .veryStrong)

        opts = PasswordGeneratorOptions(length: 8, uppercase: false, lowercase: true, numbers: false, symbols: false, excludeAmbiguous: false)
        let weak = PasswordGenerator.generate(options: opts)
        precondition(weak.count == 8 && weak.allSatisfy { $0.isLowercase })
        precondition(PasswordGenerator.strength(entropyBits: PasswordGenerator.entropyBits(for: weak, options: opts)) == .weak)

        print("DevTools & Password tests passed: JSON, Timestamp/WIB/UTC/Diff, Color, CSPRNG Password Generator")
    }
}
