import Foundation
import MPApplication
import MPDomain
import MPOTP

/// Maps domain errors to short localized messages; never includes user data.
public enum ErrorPresenter {
    public static func message(for error: any Error) -> String {
        switch error {
        case let e as VaultError: vault(e)
        case let e as UnlockError: unlock(e)
        case let e as BackupError: backup(e)
        case let e as WalletError: wallet(e)
        case let e as WalletUseCaseError:
            switch e { case .vault(let v): vault(v); case .wallet(let w): wallet(w) }
        case let e as ImportError: importError(e)
        case let e as OTPError: otp(e)
        case let e as UIError: e.message
        default: L("操作失败，请重试")
        }
    }

    static func vault(_ e: VaultError) -> String {
        switch e {
        case .locked: L("保险库已锁定")
        case .invalidState: L("当前状态下无法执行此操作")
        case .wrongCredential: L("密码不正确")
        case .authenticationCancelled: L("已取消验证")
        case .notInitialized: L("尚未创建保险库")
        case .alreadyInitialized: L("保险库已存在")
        case .notFound: L("项目不存在")
        case .integrity: L("数据校验失败，文件可能已损坏")
        case .storageFull: L("存储空间不足")
        case .storage(let code): L("存储错误（\(Int(code))）")
        case .keychain(let status): L("钥匙串错误（\(Int(status))）")
        case .crypto: L("加密操作失败")
        case .invalidInput: L("输入无效")
        }
    }

    static func unlock(_ e: UnlockError) -> String {
        switch e {
        case .vault(let v): vault(v)
        case .throttled(let until):
            L("尝试次数过多，请 \(max(1, Int(until.timeIntervalSinceNow.rounded(.up)))) 秒后再试")
        }
    }

    static func backup(_ e: BackupError) -> String {
        switch e {
        case .notConfigured: L("未设置备份位置")
        case .paused: L("自动备份已暂停")
        case .cellularNotAllowed: L("未允许使用蜂窝数据")
        case .offline: L("网络不可用")
        case .http(let s): L("服务器返回错误（HTTP \(s)）")
        case .insecureURL: L("只允许 HTTP 或 HTTPS 地址")
        case .authenticationFailed: L("用户名或密码错误")
        case .notWritable: L("没有写入权限")
        case .verificationFailed: L("上传校验失败")
        case .iCloudUnavailable: L("iCloud 云盘不可用：请在“设置 › Apple 账户 › iCloud”中登录，并开启 iCloud 云盘")
        case .snapshotFailed: L("无法生成快照")
        case .io: L("读写失败")
        }
    }

    static func wallet(_ e: WalletError) -> String {
        switch e {
        case .invalidWordCount: L("助记词数量应为 12/15/18/21/24")
        case .unknownWord(let i): L("第 \(i + 1) 个单词不在词表中")
        case .badChecksum: L("助记词校验和不正确")
        case .invalidPrivateKey: L("私钥格式不正确")
        case .invalidAddress: L("地址格式不正确")
        case .unsupported: L("此钱包不支持该操作")
        case .derivationFailed: L("派生失败")
        }
    }

    static func importError(_ e: ImportError) -> String {
        switch e {
        case .unrecognizedFormat: L("无法识别的文件格式")
        case .tooLarge: L("文件过大")
        case .malformed(let line): line.map { L("文件格式错误（第 \($0) 行）") } ?? L("文件格式错误")
        case .tooManyItems: L("项目数量过多")
        }
    }

    static func otp(_ e: OTPError) -> String {
        switch e {
        case .invalidBase32: L("密钥不是有效的 Base32")
        case .invalidURI: L("不是有效的 otpauth 链接")
        case .unsupportedType: L("仅支持 TOTP")
        case .invalidSecret: L("密钥长度无效")
        case .invalidAlgorithm: L("不支持的算法")
        case .invalidDigits: L("位数无效")
        case .invalidPeriod: L("周期无效")
        case .invalidMigrationPayload: L("迁移二维码无效")
        case .tooManyEntries: L("迁移条目过多")
        }
    }
}

/// UI-level validation errors.
public struct UIError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
}
