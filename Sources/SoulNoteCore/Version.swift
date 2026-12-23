import Foundation

/// 版本号唯一事实源。Info.plist 和 CLI / MCP 状态都从这里取。
public enum AppVersion {
    public static let value = "0.1.0"
}

/// 状态报告与数据目录共用的身份。
public enum AppIdentity {
    public static let bundleID = "space.soul.note"
    public static let shape = "swift"
    public static let platform = "darwin"
}
