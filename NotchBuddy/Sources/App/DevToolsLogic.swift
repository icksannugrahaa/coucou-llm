import Foundation

// MARK: - JSON Formatter / Minifier / Validator

enum DevToolsJSON {
    enum FormatResult: Equatable, Sendable {
        case valid(output: String, summary: String)
        case invalid(message: String)
    }

    static func format(_ raw: String, pretty: Bool) -> FormatResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid(message: "Input is empty.")
        }
        guard let data = trimmed.data(using: .utf8) else {
            return .invalid(message: "Unable to decode UTF-8 text.")
        }
        do {
            let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            let summary = describe(obj)
            if pretty {
                let rendered = renderPretty(obj, indent: 0)
                return .valid(output: rendered, summary: summary)
            } else {
                let minData = try JSONSerialization.data(
                    withJSONObject: obj,
                    options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys]
                )
                guard let out = String(data: minData, encoding: .utf8) else {
                    return .invalid(message: "Failed to encode minified JSON.")
                }
                return .valid(output: out, summary: summary)
            }
        } catch {
            let nsErr = error as NSError
            let detail = (nsErr.userInfo["NSDebugDescription"] as? String) ?? error.localizedDescription
            return .invalid(message: detail)
        }
    }

    private static func describe(_ obj: Any) -> String {
        if let dict = obj as? [String: Any] {
            return "Object · \(dict.count) \(dict.count == 1 ? "key" : "keys")"
        }
        if let arr = obj as? [Any] {
            return "Array · \(arr.count) \(arr.count == 1 ? "item" : "items")"
        }
        return "Valid JSON value"
    }

    private static func renderPretty(_ value: Any, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        let childPad = String(repeating: "  ", count: indent + 1)

        if value is NSNull {
            return "null"
        }
        if let dict = value as? [String: Any] {
            if dict.isEmpty { return "{}" }
            let keys = dict.keys.sorted()
            let lines = keys.map { key -> String in
                let encodedKey = encodeString(key)
                let encodedVal = renderPretty(dict[key] ?? NSNull(), indent: indent + 1)
                return "\(childPad)\(encodedKey): \(encodedVal)"
            }
            return "{\n\(lines.joined(separator: ",\n"))\n\(pad)}"
        }
        if let arr = value as? [Any] {
            if arr.isEmpty { return "[]" }
            let lines = arr.map { "\(childPad)\(renderPretty($0, indent: indent + 1))" }
            return "[\n\(lines.joined(separator: ",\n"))\n\(pad)]"
        }
        if let str = value as? String {
            return encodeString(str)
        }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return "\(value)"
    }

    private static func encodeString(_ str: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: str, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
           let encoded = String(data: data, encoding: .utf8) {
            return encoded
        }
        return "\"\(str)\""
    }
}

// MARK: - Unix Timestamp Converter & Difference Calculator

enum DevToolsTimestamp {
    struct Diff: Equatable, Sendable {
        let signedSeconds: Int64
        let totalSeconds: Int64
        let days: Int64
        let hours: Int64
        let minutes: Int64
        let seconds: Int64
        let exactDays: Double
        let totalHours: Double

        var headline: String {
            if totalSeconds == 0 { return "0 days (same time)" }
            let dayUnit = days == 1 ? "day" : "days"
            if hours == 0 && minutes == 0 && seconds == 0 {
                return "\(days) \(dayUnit)"
            }
            return String(format: "%.2f days (%lldd %lldh %lldm)", exactDays, days, hours, minutes)
        }

        var breakdown: String {
            let sign = signedSeconds < 0 ? "-" : ""
            return "\(sign)\(days)d \(hours)h \(minutes)m \(seconds)s"
        }
    }

    static let wibTimeZone = TimeZone(identifier: "Asia/Jakarta") ?? TimeZone(secondsFromGMT: 7 * 3600)!
    static let utcTimeZone = TimeZone(secondsFromGMT: 0)!

    /// Parses a Unix timestamp (seconds or milliseconds), ISO-8601 string, common date string (WIB default), or "now".
    static func parse(_ raw: String, now: Date = Date()) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased() == "now" { return now }

        // Pure numeric Unix timestamp (seconds vs milliseconds)
        let compact = trimmed.replacingOccurrences(of: "_", with: "")
        if let num = Double(compact), num.isFinite {
            let seconds = abs(num) >= 100_000_000_000 ? (num / 1000.0) : num
            return Date(timeIntervalSince1970: seconds)
        }

        // ISO-8601 (with or without fractional seconds)
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: trimmed) { return d }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }

        // Common human-entered formats (interpret in WIB unless string includes UTC/Z)
        let upper = trimmed.uppercased()
        let tz: TimeZone = (upper.hasSuffix("UTC") || upper.hasSuffix("GMT") || upper.hasSuffix("Z")) ? utcTimeZone : wibTimeZone
        let cleaned = trimmed
            .replacingOccurrences(of: " WIB", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " UTC", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " GMT", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)

        let formats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd",
            "dd/MM/yyyy HH:mm:ss",
            "dd/MM/yyyy HH:mm",
            "dd/MM/yyyy",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy/MM/dd",
        ]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = tz
        for fmt in formats {
            df.dateFormat = fmt
            if let d = df.date(from: cleaned) { return d }
        }
        return nil
    }

    static func formatWIB(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = wibTimeZone
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(df.string(from: date)) WIB"
    }

    static func formatUTC(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = utcTimeZone
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return "\(df.string(from: date)) UTC"
    }

    static func formatISO(_ date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso.string(from: date)
    }

    static func unixSeconds(_ date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970))
    }

    static func unixMillis(_ date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 * 1000.0))
    }

    static func diff(from start: Date, to end: Date) -> Diff {
        let signed = Int64((end.timeIntervalSince1970 - start.timeIntervalSince1970).rounded())
        let total = abs(signed)
        let days = total / 86_400
        let remAfterDays = total % 86_400
        let hours = remAfterDays / 3600
        let remAfterHours = remAfterDays % 3600
        let minutes = remAfterHours / 60
        let seconds = remAfterHours % 60
        return Diff(
            signedSeconds: signed,
            totalSeconds: total,
            days: days,
            hours: hours,
            minutes: minutes,
            seconds: seconds,
            exactDays: Double(total) / 86_400.0,
            totalHours: Double(total) / 3600.0
        )
    }
}

// MARK: - Color Conversions

struct DevToolsColor: Codable, Equatable, Hashable, Sendable {
    let r: Double // 0...1
    let g: Double // 0...1
    let b: Double // 0...1

    init(r: Double, g: Double, b: Double) {
        self.r = min(1, max(0, r))
        self.g = min(1, max(0, g))
        self.b = min(1, max(0, b))
    }

    static func parseHex(_ raw: String) -> DevToolsColor? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 {
            s = s.map { "\($0)\($0)" }.joined()
        }
        guard s.count == 6, let val = UInt32(s, radix: 16) else { return nil }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return DevToolsColor(r: r, g: g, b: b)
    }

    var rByte: Int { Int((r * 255.0).rounded()) }
    var gByte: Int { Int((g * 255.0).rounded()) }
    var bByte: Int { Int((b * 255.0).rounded()) }

    var hexString: String {
        String(format: "#%02X%02X%02X", rByte, gByte, bByte)
    }

    var rgbString: String {
        "rgb(\(rByte), \(gByte), \(bByte))"
    }

    var hslString: String {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        let l = (maxC + minC) / 2.0
        let s: Double
        let h: Double
        if delta == 0 {
            s = 0
            h = 0
        } else {
            s = delta / (1.0 - abs(2.0 * l - 1.0))
            if maxC == r {
                h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                h = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                h = 60.0 * (((r - g) / delta) + 4.0)
            }
        }
        let hNorm = Int((h < 0 ? h + 360.0 : h).rounded()) % 360
        let sPct = Int((s * 100.0).rounded())
        let lPct = Int((l * 100.0).rounded())
        return "hsl(\(hNorm), \(sPct)%, \(lPct)%)"
    }

    var swiftUIString: String {
        "Color(hex: \"\(hexString)\")"
    }
}
