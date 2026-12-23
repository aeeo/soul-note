import AppKit
import SwiftUI

/// 透明 AppKit 区域：按在它上面就调用 NSWindow.performDrag，交给系统完成拖动。
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragAreaView {
        DragAreaView()
    }

    func updateNSView(_ nsView: DragAreaView, context: Context) {}
}

final class DragAreaView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

/// 右下角的缩放手柄。borderless 窗口没有系统边缘缩放，按住手柄改变 frame，
/// 左上角保持不动；和便签窗口的 300×280 默认尺寸一起工作。
struct WindowResizeHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> ResizeHandleView {
        ResizeHandleView()
    }

    func updateNSView(_ nsView: ResizeHandleView, context: Context) {}
}

final class ResizeHandleView: NSView {
    private var startFrame = NSRect.zero
    private var startMouse = NSPoint.zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        startFrame = window.frame
        startMouse = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let current = NSEvent.mouseLocation
        let deltaX = current.x - startMouse.x
        let deltaY = current.y - startMouse.y
        let minSize = window.minSize
        let newWidth = max(minSize.width, startFrame.width + deltaX)
        let newHeight = max(minSize.height, startFrame.height - deltaY)
        var frame = startFrame
        frame.size = NSSize(width: newWidth, height: newHeight)
        frame.origin.y = startFrame.origin.y + (startFrame.height - newHeight)
        window.setFrame(frame, display: true)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }
}
