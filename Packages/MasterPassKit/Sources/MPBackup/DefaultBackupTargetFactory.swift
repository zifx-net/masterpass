import Foundation
import MPDomain

/// Builds concrete backup targets from configuration.
public struct DefaultBackupTargetFactory: BackupTargetFactory {
    private let transport: any HTTPTransport
    private let containerURL: @Sendable () -> URL?

    public init(transport: any HTTPTransport = URLSessionTransport(),
                containerURL: @escaping @Sendable () -> URL? = ICloudDriveTarget.defaultContainer) {
        self.transport = transport; self.containerURL = containerURL
    }

    public func make(_ target: BackupConfiguration.Target) -> any BackupTarget {
        switch target {
        case .icloud(let config): ICloudDriveTarget(config: config, containerURL: containerURL)
        case .webdav(let config): WebDAVTarget(config: config, transport: transport)
        }
    }
}
