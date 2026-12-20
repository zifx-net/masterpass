#if os(iOS)
import Darwin
import SwiftUI
import UIKit

/// Runtime checks from TECH §5.6 / §8 that lock the vault.
enum SecurityMonitor {
    /// True when a debugger is attached (`P_TRACED`). Release builds only: Xcode attaches
    /// a debugger to every Debug run, so the check is compiled out there.
    static var isBeingDebugged: Bool {
        #if DEBUG
        return false
        #else
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
        #endif
    }
}

/// Covers **every** window (including sheets and full-screen covers) while the app is not active,
/// so the app-switcher snapshot never shows secrets (TECH §5.4, §8). SwiftUI overlays on the root
/// view do not cover presented sheets; a separate high-level `UIWindow` does.
@MainActor
final class PrivacyShield {
    static let shared = PrivacyShield()
    private var window: UIWindow?

    func show() {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let w = UIWindow(windowScene: scene)
        w.windowLevel = .alert + 1
        w.rootViewController = UIHostingController(rootView: PrivacyCover())
        w.isHidden = false
        window = w
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}
#endif
