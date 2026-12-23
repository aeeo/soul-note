import AppKit
import Foundation

// 菜单栏 App：无 Dock 图标（LSUIElement + .accessory）。
// 在创建 NSApplication 之前不解析任何 SwiftUI 状态；窗口都由 AppDelegate 管理。
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
}
