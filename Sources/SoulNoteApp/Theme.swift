import AppKit
import SoulNoteCore
import SwiftUI

enum NoteTheme {
    private static func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        let red = CGFloat((hex >> 16) & 0xFF) / 255.0
        let green = CGFloat((hex >> 8) & 0xFF) / 255.0
        let blue = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    static func adaptive(_ light: UInt32, _ dark: UInt32, alpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let darkMode = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return color(darkMode ? dark : light, alpha: alpha)
        })
    }

    static let surface = adaptive(0xFBF9F5, 0x25211E)
    static let surface2 = adaptive(0xF4F0EA, 0x2D2824)
    static let surface3 = adaptive(0xEAE4DA, 0x37312C)
    static let text = adaptive(0x29221C, 0xF1E9DF)
    static let textSoft = adaptive(0x5D5247, 0xC8BCAF)
    static let muted = adaptive(0x786C60, 0xA99B8C)
    static let line = adaptive(0x342414, 0xFFEEDC, alpha: 0.12)
    static let lineStrong = adaptive(0x342414, 0xFFEEDC, alpha: 0.22)
    static let accent = adaptive(0xA9582B, 0xE9A36E)
    static let accentStrong = adaptive(0x93491F, 0xF3B787)
    static let accentSoft = adaptive(0xA9582B, 0xE9A36E, alpha: 0.12)
    static let accentLine = adaptive(0xA9582B, 0xE9A36E, alpha: 0.32)
    static let danger = adaptive(0xAB3933, 0xFF9A91)
    static let dangerSoft = adaptive(0xAB3933, 0xFF9A91, alpha: 0.12)
    static let success = adaptive(0x3E754B, 0x93D4A0)
    static let buttonText = adaptive(0xFFFFFF, 0x2D1B0E)
    static let dangerButtonText = adaptive(0xFFFFFF, 0x2B0E0B)
}

extension NoteColor {
    var paper: Color {
        switch self {
        case .amber: return NoteTheme.adaptive(0xFBF1D8, 0x3A2F1D)
        case .sage: return NoteTheme.adaptive(0xEAF0E2, 0x273126)
        case .sky: return NoteTheme.adaptive(0xE7EFF5, 0x222F38)
        case .rose: return NoteTheme.adaptive(0xF7E7E8, 0x39282D)
        case .lilac: return NoteTheme.adaptive(0xEEE8F7, 0x2F293C)
        }
    }

    var paperEdge: Color {
        switch self {
        case .amber: return NoteTheme.adaptive(0xF3DCAB, 0x47371D)
        case .sage: return NoteTheme.adaptive(0xD8E5C9, 0x303D2A)
        case .sky: return NoteTheme.adaptive(0xD4E4EF, 0x2A3944)
        case .rose: return NoteTheme.adaptive(0xEFD4D7, 0x452E34)
        case .lilac: return NoteTheme.adaptive(0xDDD2EE, 0x3A3147)
        }
    }

    var ink: Color {
        switch self {
        case .amber: return NoteTheme.adaptive(0x3A2A14, 0xF5E9D1)
        case .sage: return NoteTheme.adaptive(0x2F3A27, 0xE9F1E0)
        case .sky: return NoteTheme.adaptive(0x263541, 0xE2EDF6)
        case .rose: return NoteTheme.adaptive(0x3F2A2D, 0xF3E3E5)
        case .lilac: return NoteTheme.adaptive(0x322B40, 0xEEE6F8)
        }
    }

    var muted: Color {
        switch self {
        case .amber: return NoteTheme.adaptive(0x6B5430, 0xC4AA82)
        case .sage: return NoteTheme.adaptive(0x526248, 0xACBB9F)
        case .sky: return NoteTheme.adaptive(0x4A5D6D, 0xA5B8C6)
        case .rose: return NoteTheme.adaptive(0x6F5257, 0xC7AAB0)
        case .lilac: return NoteTheme.adaptive(0x5F5478, 0xB4A8CA)
        }
    }

    var accent: Color {
        switch self {
        case .amber: return NoteTheme.adaptive(0x9D5A1E, 0xEAB06B)
        case .sage: return NoteTheme.adaptive(0x4F7545, 0x9DC18D)
        case .sky: return NoteTheme.adaptive(0x3E789D, 0x8CC0E2)
        case .rose: return NoteTheme.adaptive(0xA85664, 0xE8A0AA)
        case .lilac: return NoteTheme.adaptive(0x7559B0, 0xC5A8F0)
        }
    }

    var border: Color { ink.opacity(0.18) }
    var controlBackground: Color { ink.opacity(0.07) }
    var dot: Color { accent }

    var label: String {
        switch self {
        case .amber: return "暖纸"
        case .sage: return "苔绿"
        case .sky: return "天青"
        case .rose: return "蔷薇"
        case .lilac: return "藤紫"
        }
    }
}

extension NotePlacement {
    var label: String {
        switch self {
        case .desktop: return "桌面"
        case .float: return "悬浮"
        case .hidden: return "隐藏"
        }
    }

    var symbol: String {
        switch self {
        case .desktop: return "display"
        case .float: return "square.on.square"
        case .hidden: return "eye.slash"
        }
    }

    var help: String {
        switch self {
        case .desktop: return "留在桌面层，不挡其他应用；点击编辑时临时浮起"
        case .float: return "始终显示在其他应用上方"
        case .hidden: return "不显示桌面窗口，只在管理器里保留"
        }
    }
}
