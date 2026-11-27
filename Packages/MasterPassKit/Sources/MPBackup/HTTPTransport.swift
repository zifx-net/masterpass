import Foundation
import os

/// Minimal HTTP response used by the WebDAV client.
public struct HTTPResponse: Sendable, Equatable {
    public let status: Int
    /// Header names lowercased.
    public let headers: [String: String]
    public let body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        self.body = body
    }
}

/// Sends a request; `bodyFile` (when non-nil) is streamed as the request body.
/// Implementations throw `URLError` for transport failures.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, bodyFile: URL?) async throws -> HTTPResponse
}

/// Production transport over a lazily instantiated ephemeral `URLSession` (no cookies, no cache).
///
/// Creating `URLSession` is deferred until the first actual `send(_:bodyFile:)` call so offline
/// users never spin up CFNetwork / `nsurlsessiond` connections on launch.
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let sessionLock = OSAllocatedUnfairLock<URLSession?>(initialState: nil)

    public init() {}

    deinit { reset() }

    /// Whether an underlying `URLSession` has been created (diagnostics / tests).
    public var hasActiveSession: Bool { sessionLock.withLock { $0 != nil } }

    /// Tears down the `URLSession` when the user disables remote backup.
    public func reset() {
        let old = sessionLock.withLock { s -> URLSession? in
            defer { s = nil }
            return s
        }
        old?.invalidateAndCancel()
    }

    public func send(_ request: URLRequest, bodyFile: URL?) async throws -> HTTPResponse {
        let session = activeSession()
        let (data, response): (Data, URLResponse)
        if let bodyFile {
            (data, response) = try await session.upload(for: request, fromFile: bodyFile)
        } else {
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let k = key as? String, let v = value as? String { headers[k] = v }
        }
        return HTTPResponse(status: http.statusCode, headers: headers, body: data)
    }

    private func activeSession() -> URLSession {
        sessionLock.withLock { existing in
            if let existing { return existing }
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.waitsForConnectivity = false
            let created = URLSession(configuration: config)
            existing = created
            return created
        }
    }
}
