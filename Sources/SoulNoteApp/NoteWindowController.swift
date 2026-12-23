import AppKit
import CoreGraphics
import Foundation
import SoulNoteCore
import SwiftUI

private final class NoteWindowShell: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 一张便签的 NSWindow 及其模型。窗口是 borderless 的，拖动和右下角缩放由
/// SwiftUI 里的透明 AppKit 区域完成；层级和持久化几何由这个 controller 管理。
@MainActor
final class NoteWindowController: NSObject, NSWindowDelegate {
    let noteID: UInt64
    let model: NoteWindowModel
    let window: NSWindow

    private var placement: NotePlacement
    private var persistTask: Task<Void, Never>?
    private var isClosed = false

    init(
        note: Note,
        revision: UInt64,
        store: NoteStore,
        onStoreChanged: @escaping () -> Void,
        onOpenManager: @escaping (UInt64) -> Void
    ) {
        noteID = note.id
        placement = note.placement
        model = NoteWindowModel(note: note, revision: revision, store: store)

        let frame = Self.initialFrame(for: note)
        let window = NoteWindowShell(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.window = window
        super.init()

        model.onStoreChanged = onStoreChanged
        model.onOpenManager = onOpenManager

        let hosting = NSHostingController(rootView: NoteView(model: model))
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentViewController = hosting
        window.title = "灵魂便签"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 260, height: 200)
        window.setFrame(frame, display: false)
        window.level = Self.level(for: placement, isKey: false)
        window.delegate = self
    }

    func show(focus: Bool) {
        guard !isClosed else { return }
        if focus {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
    }

    func updatePlacement(_ placement: NotePlacement) {
        self.placement = placement
        applyLevel()
    }

    func persistGeometry() {
        guard !isClosed else { return }
        saveGeometry()
    }

    func closeWindow() {
        guard !isClosed else { return }
        persistTask?.cancel()
        persistTask = nil
        saveGeometry()
        isClosed = true
        model.stop()
        window.delegate = nil
        window.orderOut(nil)
        window.close()
    }

    private func applyLevel() {
        guard !isClosed else { return }
        window.level = Self.level(for: placement, isKey: window.isKeyWindow)
    }

    private static func level(for placement: NotePlacement, isKey: Bool) -> NSWindow.Level {
        switch placement {
        case .desktop:
            if isKey {
                return .normal
            }
            return NSWindow.Level(
                rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1
            )
        case .float:
            return .floating
        case .hidden:
            return NSWindow.Level(
                rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1
            )
        }
    }

    private static func initialFrame(for note: Note) -> NSRect {
        if let saved = note.window,
           saved.x.isFinite, saved.y.isFinite,
           saved.width.isFinite, saved.height.isFinite,
           saved.width >= 260, saved.height >= 200 {
            let frame = NSRect(
                x: saved.x,
                y: saved.y,
                width: saved.width,
                height: saved.height
            )
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                return frame
            }
        }

        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = 300.0
        let height = 280.0
        let index = note.id > 0 ? (note.id - 1) % 6 : 0
        let offset = Double(index) * 26.0
        let x = max(visible.minX, visible.maxX - width - 34.0 - offset)
        let y = max(visible.minY, visible.minY + 40.0 + offset)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func scheduleGeometrySave() {
        guard !isClosed else { return }
        persistTask?.cancel()
        persistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            self.saveGeometry()
        }
    }

    private func saveGeometry() {
        let frame = window.frame
        let state = NoteWindow(
            x: Double(frame.origin.x),
            y: Double(frame.origin.y),
            width: Double(frame.size.width),
            height: Double(frame.size.height)
        )
        do {
            _ = try model.store.setWindow(id: noteID, window: state)
        } catch {
            // 几何写入失败不影响继续编辑。
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        applyLevel()
        model.refreshNow()
    }

    func windowDidResignKey(_ notification: Notification) {
        if model.isDirty {
            _ = model.commitDraft()
        }
        applyLevel()
    }

    func windowDidMove(_ notification: Notification) {
        scheduleGeometrySave()
    }

    func windowDidResize(_ notification: Notification) {
        scheduleGeometrySave()
    }
}
