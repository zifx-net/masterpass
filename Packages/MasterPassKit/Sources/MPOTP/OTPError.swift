/// Errors raised by MPOTP. Never carry user data.
public enum OTPError: Error, Sendable, Equatable {
    /// Base32 text contained a character outside A–Z, 2–7, or misplaced padding.
    case invalidBase32
    /// URI was not a well-formed `otpauth://totp/...` URI.
    case invalidURI
    /// Only TOTP is supported.
    case unsupportedType
    /// Secret missing or outside 10–128 bytes.
    case invalidSecret
    /// Unsupported algorithm name.
    case invalidAlgorithm
    /// Digits not 5, 6 or 8.
    case invalidDigits
    /// Period outside 15–120 seconds.
    case invalidPeriod
    /// Migration payload malformed (bad base64 / protobuf).
    case invalidMigrationPayload
    /// Migration payload holds more than the allowed entries.
    case tooManyEntries
}
