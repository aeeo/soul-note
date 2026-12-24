import Combine
import Foundation
import SoulNoteCore

/// 单张桌面便签窗口的状态。正文保存、显示位置、归档、回收站都走同一个 NoteStore；
/// 其他窗口对同一张便签的修改由轮询 revision 合并进来。
@MainActor
final class NoteWindowModel: ObservableObject {
    let noteID: UInt64
    let store: NoteStore

    @Published private(set) var note: Note?
    @Published private(set) var title = ""
    @Published private(set) var body = ""
    @Published private(set) var isDirty = false
    @Published private(set) var isSaving = false
    @Published private(set) var lastError: String?

    var onOpenManager: ((UInt64) -> Void)?
    var onStoreChanged: (() -> Void)?

    private var lastRevision: UInt64
    private var saveTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?

    init(note: Note, revision: UInt64, store: NoteStore) {
        self.noteID = note.id
        self.store = store
        self.note = note
        title = note.title
        body = note.body
        lastRevision = revision
        startPolling()
    }

    var saveLabel: String {
        if let lastError, !lastError.isEmpty {
            return "操作失败"
        }
        if isSaving || isDirty {
            return "保存中…"
        }
        guard let note else { return "读取中…" }
        return "已保存 \(noteClock(note.updatedAt))"
    }

    var hasSaveError: Bool {
        lastError != nil
    }

    // MARK: - Loading

    private func startPolling() {
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard !Task.isCancelled else { return }
                self?.pollExternal()
            }
        }
    }

    func refreshNow() {
        guard !isDirty, !isSaving else { return }
        do {
            let view = try store.snapshot()
            apply(view)
        } catch {
            // 暂时读不到时保留正在显示的内容。
        }
    }

    private func pollExternal() {
        guard !isDirty, !isSaving else { return }
        do {
            let view = try store.snapshot()
            guard view.revision != lastRevision else { return }
            apply(view)
        } catch {
            // 读取失败不覆盖当前窗口；下一次保存或管理器操作会给出反馈。
        }
    }

    private func apply(_ view: StoreView) {
        lastRevision = view.revision
        guard let found = view.notes.first(where: { $0.id == noteID }) else {
            note = nil
            return
        }
        note = found
        if !isDirty, !isSaving {
            if title != found.title { title = found.title }
            if body != found.body { body = found.body }
        }
    }

    @discardableResult
    private func reloadFromStore() -> Bool {
        do {
            apply(try store.snapshot())
            return true
        } catch {
            lastError = noteErrorText(error)
            return false
        }
    }

    // MARK: - Draft editing

    func updateTitle(_ value: String) {
        guard let note, note.isActive else { return }
        title = value
        isDirty = true
        lastError = nil
        scheduleSave()
    }

    func updateBody(_ value: String) {
        guard let note, note.isActive else { return }
        body = value
        isDirty = true
        lastError = nil
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
            self?.saveTask = nil
            _ = self?.commitDraft()
        }
    }

    /// 退出被中止后让仍然 dirty 的草稿重新进入防抖保存，不必等用户再编辑。
    func retryPendingDraft() {
        guard isDirty, !isSaving else { return }
        scheduleSave()
    }

    @discardableResult
    func commitDraft() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        guard isDirty else { return true }
        guard let note else {
            isDirty = false
            return true
        }
        guard note.isActive else {
            isDirty = false
            isSaving = false
            let message = "这张便签已归档或移到回收站，未保存的修改没有写入。"
            let reloaded = reloadFromStore()
            lastError = message
            return reloaded
        }
        isSaving = true
        do {
            let result = try store.updateText(id: noteID, title: title, body: body)
            isSaving = false
            isDirty = false
            lastError = nil
            apply(result.view)
            onStoreChanged?()
            return true
        } catch {
            isSaving = false
            if isNoteConflict(error) {
                // 外部归档/回收站导致保存冲突：清掉卡住的草稿，载入外部最新状态并提示。
                isDirty = false
                let message = "这张便签已在外部被归档或移到回收站，未保存的修改没有写入。"
                let reloaded = reloadFromStore()
                lastError = message
                return reloaded
            }
            isDirty = true
            lastError = noteErrorText(error)
            return false
        }
    }

    // MARK: - Actions

    func setPlacement(_ placement: NotePlacement) {
        lastError = nil
        guard commitDraft(), let note, note.isActive else { return }
        do {
            let result = try store.setPlacement(id: noteID, placement: placement)
            apply(result.view)
            onStoreChanged?()
        } catch {
            lastError = noteErrorText(error)
        }
    }

    func archive() {
        lastError = nil
        guard commitDraft(), let note, note.isActive else { return }
        do {
            let result = try store.setArchived(id: noteID, archived: true)
            apply(result.view)
            onStoreChanged?()
        } catch {
            lastError = noteErrorText(error)
        }
    }

    func trash() {
        lastError = nil
        guard commitDraft(), let note, !note.deleted else { return }
        do {
            let result = try store.trash(id: noteID)
            apply(result.view)
            onStoreChanged?()
        } catch {
            lastError = noteErrorText(error)
        }
    }

    func newNote() {
        lastError = nil
        guard commitDraft() else { return }
        do {
            _ = try store.create()
            onStoreChanged?()
        } catch {
            lastError = noteErrorText(error)
        }
    }

    func openManager() {
        guard commitDraft() else { return }
        onOpenManager?(noteID)
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        saveTask?.cancel()
        saveTask = nil
    }
}
