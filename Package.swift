// swift-tools-version: 6.0
// 灵魂便签 / soul-note：macOS 原生 Swift 6 + SwiftUI/AppKit。
//
// - soul-note：菜单栏 App，管理器和多张桌面便签窗口。
// - soul-note-cli：所有业务操作的 JSON 入口，也是 macOS MCP helper 唯一调用的入口。
// - SoulNoteCore：模型、校验、查询与 notes.json 存储，可单测；与 Windows Rust 核心共享数据格式。
//
// 界面代码用 Swift 5 语言模式编译，避免 Swift 6 严格并发在主线程 AppKit 代码里制造额外噪音；
// 双栈约定要求的 Swift 6 工具链与平台版本保持在这里。
import PackageDescription

let package = Package(
    name: "soul-note",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "soul-note", targets: ["SoulNoteApp"]),
        .executable(name: "soul-note-cli", targets: ["SoulNoteCLI"]),
        .library(name: "SoulNoteCore", targets: ["SoulNoteCore"]),
    ],
    targets: [
        .target(
            name: "SoulNoteCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "SoulNoteCLI",
            dependencies: ["SoulNoteCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "SoulNoteApp",
            dependencies: ["SoulNoteCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SoulNoteCoreTests",
            dependencies: ["SoulNoteCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
