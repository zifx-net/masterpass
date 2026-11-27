import Foundation
import MPDomain

/// Parser/builder for `otpauth://totp/...` URIs (Key Uri Format).
public enum OTPAuthURI {
    /// Allowed secret length in bytes.
    public static let secretRange = 10...128
    /// Allowed period in seconds (30/60 typical).
    public static let periodRange = 15...120
    /// Allowed digit counts.
    public static let allowedDigits: Set<Int> = [5, 6, 8]

    /// Parses a TOTP URI into entry metadata and raw seed.
    public static func parse(_ uri: String) throws(OTPError) -> (entry: TOTPEntry, seed: Data) {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "otpauth", let host = comps.host else { throw .invalidURI }
        guard host.lowercased() == "totp" else { throw .unsupportedType }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] where query[item.name.lowercased()] == nil {
            query[item.name.lowercased()] = item.value ?? ""
        }
        let seed = try validatedSecret(query["secret"])
        let (labelIssuer, account) = splitLabel(comps.path)
        let issuer = query["issuer"].flatMap { $0.isEmpty ? nil : $0 } ?? labelIssuer
        let algorithm = try parseAlgorithm(query["algorithm"])
        let steam = issuer.lowercased() == "steam" || query["encoder"]?.lowercased() == "steam"
        let digits = steam ? 5 : try parseDigits(query["digits"])
        let period = try parsePeriod(query["period"])
        let entry = TOTPEntry(issuer: issuer, account: account, algorithm: algorithm, digits: digits,
                              period: period, style: steam ? .steam : .numeric)
        return (entry, seed)
    }

    /// Builds a URI for the entry and seed.
    public static func build(entry: TOTPEntry, seed: Data) -> String {
        var comps = URLComponents()
        comps.scheme = "otpauth"; comps.host = "totp"
        comps.path = "/" + (entry.issuer.isEmpty ? entry.account : "\(entry.issuer):\(entry.account)")
        var items = [URLQueryItem(name: "secret", value: Base32.encode(seed))]
        if !entry.issuer.isEmpty { items.append(URLQueryItem(name: "issuer", value: entry.issuer)) }
        items.append(URLQueryItem(name: "algorithm", value: entry.algorithm.rawValue))
        items.append(URLQueryItem(name: "digits", value: String(entry.digits)))
        items.append(URLQueryItem(name: "period", value: String(entry.period)))
        if entry.style == .steam { items.append(URLQueryItem(name: "encoder", value: "steam")) }
        comps.queryItems = items
        // URLComponents leaves '+' and ':' alone; encode '+' so it is not read as a space.
        return (comps.string ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    static func validatedSecret(_ raw: String?) throws(OTPError) -> Data {
        guard let raw, !raw.isEmpty else { throw .invalidSecret }
        let seed: Data
        do { seed = try Base32.decode(raw) } catch { throw .invalidSecret }
        guard secretRange.contains(seed.count) else { throw .invalidSecret }
        return seed
    }

    private static func splitLabel(_ path: String) -> (String, String) {
        var label = path.hasPrefix("/") ? String(path.dropFirst()) : path
        label = label.removingPercentEncoding ?? label
        guard let colon = label.firstIndex(of: ":") else { return ("", label.trimmingCharacters(in: .whitespaces)) }
        return (String(label[..<colon]).trimmingCharacters(in: .whitespaces),
                String(label[label.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
    }

    private static func parseAlgorithm(_ raw: String?) throws(OTPError) -> OTPAlgorithm {
        guard let raw else { return .sha1 }
        guard let alg = OTPAlgorithm(rawValue: raw.uppercased()) else { throw .invalidAlgorithm }
        return alg
    }

    private static func parseDigits(_ raw: String?) throws(OTPError) -> Int {
        guard let raw else { return 6 }
        guard let d = Int(raw), allowedDigits.contains(d) else { throw .invalidDigits }
        return d
    }

    private static func parsePeriod(_ raw: String?) throws(OTPError) -> Int {
        guard let raw else { return 30 }
        guard let p = Int(raw), periodRange.contains(p) else { throw .invalidPeriod }
        return p
    }
}
