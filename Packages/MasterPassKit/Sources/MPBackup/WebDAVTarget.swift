import Foundation
import MPDomain

/// WebDAV backup target (HTTP / HTTPS). Uploads to a `.part-<uuid>` file, then MOVEs over the target.
public struct WebDAVTarget: BackupTarget {
    public let kind: BackupTargetKind = .webdav
    private let config: WebDAVConfig
    private let transport: any HTTPTransport

    static let propfindBody = Data("""
    <?xml version="1.0" encoding="utf-8"?>
    <d:propfind xmlns:d="DAV:"><d:prop><d:getcontentlength/><d:getetag/></d:prop></d:propfind>
    """.utf8)

    public init(config: WebDAVConfig, transport: any HTTPTransport = URLSessionTransport()) {
        self.config = config; self.transport = transport
    }

    /// PROPFIND Depth 0 on the backup file; 404 means it does not exist.
    public func probe() async throws(BackupError) -> RemoteState {
        let url = try fileURL()
        let response = try await send(propfind(url), accepting: [404])
        if response.status == 404 { return RemoteState(exists: false, bytes: nil) }
        let props = try WebDAVPropfindParser.parse(response.body)
        return RemoteState(exists: true, bytes: props.contentLength)
    }

    /// MKCOL parents, PUT part file, MOVE over target (fallback DELETE+MOVE), then verify size.
    public func upload(_ snapshot: SnapshotInfo) async throws(BackupError) -> RemoteReceipt {
        let target = try fileURL()
        try await makeParents()
        let part = target.deletingLastPathComponent()
            .appending(path: "\(target.lastPathComponent).part-\(UUID().uuidString)")
        _ = try await send(request(part, method: "PUT"), bodyFile: snapshot.url)
        let moved = try await move(part, to: target)
        let verify = try await send(propfind(target))
        let props = try WebDAVPropfindParser.parse(verify.body)
        guard props.contentLength == snapshot.bytes else { throw .verificationFailed }
        return RemoteReceipt(bytes: snapshot.bytes, reference: props.etag ?? moved.headers["etag"])
    }

    /// Checks credentials and write access: PROPFIND server, MKCOL parents, PUT+DELETE a probe file.
    public func testConnection() async throws(BackupError) {
        let server = try serverURL()
        _ = try await send(propfind(server))
        try await makeParents()
        let probe = try fileURL().deletingLastPathComponent()
            .appending(path: ".masterpass-probe-\(UUID().uuidString)")
        var put = request(probe, method: "PUT")
        put.httpBody = Data("ok".utf8)
        _ = try await send(put)
        _ = try await send(request(probe, method: "DELETE"), accepting: [404])
    }

    // MARK: - Steps

    private func move(_ source: URL, to target: URL) async throws(BackupError) -> HTTPResponse {
        var move = request(source, method: "MOVE")
        move.setValue(target.absoluteString, forHTTPHeaderField: "Destination")
        move.setValue("T", forHTTPHeaderField: "Overwrite")
        let first = try await send(move, accepting: [403, 412])
        guard first.status == 403 || first.status == 412 else { return first }
        _ = try await send(request(target, method: "DELETE"), accepting: [404])
        return try await send(move)
    }

    private func makeParents() async throws(BackupError) {
        var dir = try serverURL()
        for component in pathComponents().dropLast() {
            dir = dir.appending(path: component, directoryHint: .isDirectory)
            _ = try await send(request(dir, method: "MKCOL"), accepting: [405])
        }
    }

    // MARK: - Requests

    private func pathComponents() -> [String] {
        config.filePath.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private func serverURL() throws(BackupError) -> URL {
        let scheme = config.serverURL.scheme?.lowercased()
        guard (scheme == "http" || scheme == "https"), config.serverURL.host?.isEmpty == false else {
            throw .insecureURL
        }
        return config.serverURL
    }

    private func fileURL() throws(BackupError) -> URL {
        let components = pathComponents()
        guard !components.isEmpty else { throw .notConfigured }
        return components.reduce(try serverURL()) { $0.appending(path: $1) }
    }

    private func request(_ url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = method
        let credentials = Data("\(config.username):\(config.password)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func propfind(_ url: URL) -> URLRequest {
        var request = request(url, method: "PROPFIND")
        request.setValue("0", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        return request
    }

    /// Sends and maps failures. Statuses in `accepting` are returned instead of thrown.
    private func send(_ request: URLRequest, bodyFile: URL? = nil,
                      accepting: Set<Int> = []) async throws(BackupError) -> HTTPResponse {
        let response: HTTPResponse
        do {
            response = try await transport.send(request, bodyFile: bodyFile)
        } catch let error as URLError {
            throw Self.map(error)
        } catch {
            throw .io
        }
        if (200..<300).contains(response.status) || accepting.contains(response.status) { return response }
        if response.status == 401 || response.status == 403 { throw .authenticationFailed }
        throw .http(status: response.status)
    }

    static func map(_ error: URLError) -> BackupError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            .offline
        case .userAuthenticationRequired:
            .authenticationFailed
        case .appTransportSecurityRequiresSecureConnection:
            .insecureURL
        default:
            .io
        }
    }
}
