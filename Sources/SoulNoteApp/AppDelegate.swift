import AppKit
import Foundation
import SoulNoteCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var store: NoteStore?
    private var model: NoteModel?
    private var statusItem: NSStatusItem?
    private var managerWindow: NSWindow?
    private var noteControllers: [UInt64: NoteWindowController] = [:]
    private var syncTask: Task<Void, Never>?
    private var initialSyncDone = false
    private var isTerminating = false
    private var pendingFocus: Set<UInt64> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let store = try NoteStore.open()
            self.store = store
            let managerModel = NoteModel(store: store)
            model = managerModel

            setupMainMenu()
            setupStatusItem()
            setupManagerWindow()
            syncNoteWindows(focusNew: false)
            initialSyncDone = true
            managerModel.onStoreChanged = { [weak self] in
                self?.syncNoteWindows()
            }

            showManager()
            startSyncLoop()
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开灵魂便签"
            alert.informativeText = noteErrorText(error)
            alert.alertStyle = .critical
            alert.addButton(withTitle: "退出")
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminating { return .terminateCancel }
        isTerminating = true
        var failureMessage: String?
        if let model {
            model.onStoreChanged = nil
            if !model.commitDraft() {
                failureMessage = model.errorMessage ?? "管理器草稿保存失败，已取消退出。"
            }
        }
        for controller in noteControllers.values {
            controller.model.onStoreChanged = nil
            if !controller.model.commitDraft(), failureMessage == nil {
                failureMessage = controller.model.lastError ?? "便签草稿保存失败，已取消退出。"
            }
            controller.persistGeometry()
        }
        if let failureMessage {
            // 退出被中止：恢复轮询回调并让管理器显示失败原因，避免静默丢草稿。
            isTerminating = false
            restoreStoreChangeCallbacks()
            model?.errorMessage = failureMessage
            showManager()
            model?.retryPendingDraft()
            for controller in noteControllers.values {
                controller.model.retryPendingDraft()
            }
            return .terminateCancel
        }
        return .terminateNow
    }

    private func restoreStoreChangeCallbacks() {
        model?.onStoreChanged = { [weak self] in
            self?.syncNoteWindows()
        }
        for controller in noteControllers.values {
            controller.model.onStoreChanged = { [weak self] in
                self?.syncNoteWindows()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        syncTask?.cancel()
        model?.stop()
        for controller in noteControllers.values {
            controller.model.stop()
        }
    }

    // MARK: - Menu bar

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem(title: "灵魂便签", action: nil, keyEquivalent: "")
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(
            withTitle: "关于灵魂便签",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(
            withTitle: "退出灵魂便签",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )

        let editItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editItem.submenu = editMenu
        editMenu.addItem(
            withTitle: "撤销",
            action: Selector(("undo:")),
            keyEquivalent: "z"
        )
        let redoItem = editMenu.addItem(
            withTitle: "重做",
            action: Selector(("redo:")),
            keyEquivalent: "z"
        )
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(
            withTitle: "剪切",
            action: Selector(("cut:")),
            keyEquivalent: "x"
        )
        editMenu.addItem(
            withTitle: "拷贝",
            action: Selector(("copy:")),
            keyEquivalent: "c"
        )
        editMenu.addItem(
            withTitle: "粘贴",
            action: Selector(("paste:")),
            keyEquivalent: "v"
        )
        editMenu.addItem(
            withTitle: "全选",
            action: Selector(("selectAll:")),
            keyEquivalent: "a"
        )

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = NSImage(
            systemSymbolName: "note.text",
            accessibilityDescription: "灵魂便签"
        ) {
            image.isTemplate = true
            image.size = NSSize(width: 18, height: 18)
            item.button?.image = image
        } else {
            item.button?.title = "便签"
        }

        let menu = NSMenu()
        let newItem = NSMenuItem(
            title: "新建便签",
            action: #selector(newNoteFromTray),
            keyEquivalent: ""
        )
        newItem.target = self
        menu.addItem(newItem)

        let openItem = NSMenuItem(
            title: "打开管理器",
            action: #selector(openManagerFromTray),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(
            title: "退出",
            action: #selector(quitFromTray),
            keyEquivalent: ""
        )
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    @objc private func newNoteFromTray() {
        guard let store else { return }
        do {
            let created = try store.create()
            pendingFocus.insert(created.note.id)
            NSApp.activate(ignoringOtherApps: true)
            syncNoteWindows()
            model?.refreshNow()
        } catch {
            let alert = NSAlert()
            alert.messageText = "新建便签失败"
            alert.informativeText = noteErrorText(error)
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
    }

    @objc private func openManagerFromTray() {
        showManager()
    }

    @objc private func quitFromTray() {
        NSApp.terminate(nil)
    }

    // MARK: - Manager window

    private func setupManagerWindow() {
        guard let model else { return }
        let hosting = NSHostingController(rootView: ManagerView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        window.title = "灵魂便签"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 900, height: 600)
        window.tabbingMode = .disallowed
        window.delegate = self
        window.setFrameAutosaveName("SoulNoteManager")
        if !window.setFrameUsingName("SoulNoteManager") {
            window.center()
        }
        managerWindow = window
    }

    private func showManager(selecting noteID: UInt64? = nil) {
        guard let managerWindow else { return }
        if managerWindow.isMiniaturized {
            managerWindow.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        managerWindow.makeKeyAndOrderFront(nil)
        if let noteID {
            model?.revealNote(noteID)
        } else {
            model?.refreshNow()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === managerWindow, !isTerminating else { return true }
        _ = model?.commitDraft()
        sender.orderOut(nil)
        return false
    }

    // MARK: - Note windows

    private func startSyncLoop() {
        syncTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { return }
                if self.isTerminating { continue }
                self.syncNoteWindows()
            }
        }
    }

    private func syncNoteWindows(focusNew: Bool? = nil) {
        guard !isTerminating, let store else { return }
        let state: Store
        do {
            state = try store.load()
        } catch {
            return
        }

        let desired = state.notes.filter { $0.isVisible }
        let desiredIDs = Set(desired.map { $0.id })
        let obsolete = noteControllers.filter { !desiredIDs.contains($0.key) }
        for (id, controller) in obsolete {
            controller.model.onStoreChanged = nil
            _ = controller.model.commitDraft()
            noteControllers.removeValue(forKey: id)
            controller.closeWindow()
        }

        for note in desired {
            if let controller = noteControllers[note.id] {
                controller.model.refreshNow()
                controller.updatePlacement(note.placement)
                continue
            }

            let shouldFocus: Bool
            if focusNew == true {
                shouldFocus = true
            } else if focusNew == false || !initialSyncDone {
                shouldFocus = false
            } else {
                shouldFocus = NSApp.isActive || pendingFocus.contains(note.id)
            }
            let controller = NoteWindowController(
                note: note,
                revision: state.revision,
                store: store,
                onStoreChanged: { [weak self] in
                    self?.syncNoteWindows()
                },
                onOpenManager: { [weak self] noteID in
                    self?.showManager(selecting: noteID)
                }
            )
            noteControllers[note.id] = controller
            controller.show(focus: shouldFocus)
            pendingFocus.remove(note.id)
        }

        pendingFocus.formIntersection(desiredIDs)
    }
}
