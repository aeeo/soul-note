import Combine
import Foundation
import SoulNoteCore

/// 管理器窗口的状态与动作。与 Windows 端相同：草稿在页面内保存，所有切换先落盘；
/// 外部 CLI / MCP / 便签窗口的改动通过轮询 revision 发现。
@MainActor
final class NoteModel: ObservableObject {
    let store: NoteStore

    @Published private(set) var notes: [Note] = []
    @Published private(set) var counts = Counts(all: 0, desktop: 0, archived: 0, trash: 0)
    @Published private(set) var revision: UInt64 = 0
    @Published private(set) var filter: NoteFilter = .all
    @Published private(set) var query = ""
    @Published private(set) var selectedID: UInt64?
    @Published private(set) var draftTitle = ""
    @Published private(set) var draftBody = ""
    @Published private(set) var isDirty = false
    @Published private(set) var isSaving = false
    @Published private(set) var savedAt: UInt64 = 0
    @Published private(set) var isLoading = true
    @Published var errorMessage: String?
    @Published private(set) var toastMessage: String?

    var onStoreChanged: (() -> Void)?

    private var saveTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    init(store: NoteStore) {
        self.store = store
        reloadFromStore(syncSelection: true)
        startPolling()
    }

    var visibleNotes: [Note] {
        filterNotes(notes, filter: filter, query: query)
    }

    var selectedNote: Note? {
        guard let selectedID else { return nil }
        return notes.first { $0.id == selectedID }
    }

    var locked: Bool {
        guard let selectedNote else { return false }
        return selectedNote.archived || selectedNote.deleted
    }

    var canEdit: Bool {
        guard let selectedNote else { return false }
        return selectedNote.isActive
    }

    var filterTitle: String {
        switch filter {
        case .all: return "全部便签"
        case .desktop: return "桌面上的"
        case .archived: return "已归档"
        case .trash: return "回收站"
        }
    }

    var filterSymbol: String {
        switch filter {
        case .all: return "note.text"
        case .desktop: return "display"
        case .archived: return "archivebox"
        case .trash: return "trash"
        }
    }

    var saveLabel: String {
        if isSaving || isDirty {
            return "保存中…"
        }
        guard selectedNote != nil else { return "" }
        return "已保存 \(noteClock(selectedNote?.updatedAt ?? savedAt))"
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

    private func pollExternal() {
        guard !isDirty, !isSaving else { return }
        do {
            let view = try store.snapshot()
            guard view.revision != revision else { return }
            apply(view, syncSelection: true)
        } catch {
            // 外部状态暂时不可读时保留已有内容；下一次失败会通过操作反馈。
        }
    }

    func refreshNow() {
        guard !isDirty, !isSaving else { return }
        reloadFromStore(syncSelection: true)
    }

    @discardableResult
    private func reloadFromStore(syncSelection: Bool) -> Bool {
        do {
            apply(try store.snapshot(), syncSelection: syncSelection)
            return true
        } catch {
            isLoading = false
            errorMessage = noteErrorText(error)
            return false
        }
    }

    private func apply(_ view: StoreView, syncSelection: Bool) {
        notes = view.notes
        counts = view.counts
        revision = view.revision
        isLoading = false
        if syncSelection {
            ensureSelection()
        } else if let selectedID, !notes.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
        }
        loadDraftFromSelection()
    }

    private func ensureSelection() {
        let list = visibleNotes
        if let selectedID, list.contains(where: { $0.id == selectedID }) {
            return
        }
        selectedID = list.first?.id
    }

    private func loadDraftFromSelection() {
        if let note = selectedNote {
            if draftTitle != note.title { draftTitle = note.title }
            if draftBody != note.body { draftBody = note.body }
            savedAt = note.updatedAt
        } else {
            draftTitle = ""
            draftBody = ""
            savedAt = 0
        }
        isDirty = false
        isSaving = false
    }

    // MARK: - Filters and selection

    func setFilter(_ value: NoteFilter) {
        guard filter != value else { return }
        guard commitDraft() else { return }
        filter = value
        query = ""
        ensureSelection()
        loadDraftFromSelection()
    }

    func updateQuery(_ value: String) {
        guard query != value else { return }
        query = value
        guard !isDirty, !isSaving else { return }
        ensureSelection()
        loadDraftFromSelection()
    }

    func revealNote(_ id: UInt64) {
        guard commitDraft() else { return }
        filter = .all
        query = ""
        selectedID = id
        reloadFromStore(syncSelection: true)
    }

    func clearQuery() {
        updateQuery("")
    }

    func selectNote(_ id: UInt64) {
        guard selectedID != id else { return }
        guard commitDraft() else { return }
        guard notes.contains(where: { $0.id == id }) else { return }
        selectedID = id
        loadDraftFromSelection()
    }

    // MARK: - Draft editing

    func updateDraftTitle(_ value: String) {
        guard let note = selectedNote, note.isActive else { return }
        draftTitle = value
        isDirty = true
        scheduleSave()
    }

    func updateDraftBody(_ value: String) {
        guard let note = selectedNote, note.isActive else { return }
        draftBody = value
        isDirty = true
        scheduleSave()
    }

    private func scheduleSave() {
        guard let id = selectedID else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
            self?.commitScheduledDraft(expectedID: id)
        }
    }

    private func commitScheduledDraft(expectedID: UInt64) {
        guard selectedID == expectedID else { return }
        saveTask = nil
        _ = commitDraft()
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
        guard let note = selectedNote else {
            isDirty = false
            return true
        }
        guard note.isActive else {
            isDirty = false
            isSaving = false
            let message = "这张便签已归档或移到回收站，未保存的修改没有写入。"
            let reloaded = reloadFromStore(syncSelection: true)
            errorMessage = message
            return reloaded
        }
        isSaving = true
        do {
            let result = try store.updateText(
                id: note.id,
                title: draftTitle,
                body: draftBody
            )
            isSaving = false
            apply(result.view, syncSelection: false)
            errorMessage = nil
            onStoreChanged?()
            return true
        } catch {
            isSaving = false
            if isNoteConflict(error) {
                // 外部归档/回收站导致保存冲突：清掉卡住的草稿，载入外部最新状态并提示。
                isDirty = false
                let message = "这张便签已在外部被归档或移到回收站，未保存的修改没有写入。"
                let reloaded = reloadFromStore(syncSelection: true)
                errorMessage = message
                return reloaded
            }
            isDirty = true
            errorMessage = noteErrorText(error)
            return false
        }
    }

    // MARK: - Actions

    func newNote() {
        clearError()
        guard commitDraft() else { return }
        do {
            let created = try store.create()
            filter = .all
            query = ""
            selectedID = created.note.id
            apply(created.view, syncSelection: true)
            onStoreChanged?()
            toast("已新建便签，并贴到桌面")
        } catch {
            errorMessage = noteErrorText(error)
        }
    }

    func setColor(_ color: NoteColor) {
        clearError()
        guard commitDraft(), let note = selectedNote, note.isActive else { return }
        do {
            let result = try store.setColor(id: note.id, color: color)
            apply(result.view, syncSelection: true)
            onStoreChanged?()
            toast("已换成「\(color.label)」")
        } catch {
            errorMessage = noteErrorText(error)
        }
    }

    func setPlacement(_ placement: NotePlacement) {
        clearError()
        guard commitDraft(), let note = selectedNote, note.isActive else { return }
        do {
            let result = try store.setPlacement(id: note.id, placement: placement)
            apply(result.view, syncSelection: true)
            onStoreChanged?()
            toast(placement == .desktop ? "已放到桌面层" : placement == .float ? "已设为悬浮" : "已隐藏这张便签")
        } catch {
            errorMessage = noteErrorText(error)
        }
    }

    func archiveSelected() {
        clearError()
        guard commitDraft(), let note = selectedNote, note.isActive else { return }
        do {
            let result = try store.setArchived(id: note.id, archived: true)
            apply(result.view, syncSelection: true)
            onStoreChanged?()
            toast("已归档，可在「已归档」里取回")
        } catch {
            errorMessage = noteErrorText(error)
        }
    }

    func unarchiveSelected() {
        clearError()
        guard commitDraft(), let note = selectedNote, note.archived, !note.deleted else { return }
        do {
            let result = try store.setArchived(id: note.id, archived: false)
            filter = .all
            query = ""
            selectedID = note.id
            apply(result.view, syncSelection: true)
            onStoreChanged?()
            toast("已取回；显示位置已重置为隐藏")
        } catch {
            errorMessage = noteErrorText(error)
        }
    }

    func trashSelected() {
        clearError()
        guard commitDraft(), let note = selectedNote, !note.deleted else { return }
        do {
            let result = try store.trash(id: note.id)
            apply(result.view, syncSelection: true)
            onStoreChanged?()
            toast("已移到回收站，可以恢复")
        } catch {
            errorMessage = noteErrorText(error)
        }
    }

    func restoreSelected() {
        clearError()
        guard commitDraft(), let note = selectedNote, note.deleted else { return }
        do {
            let result = try store.restore(id: note.id)
            filter = .all
            query = ""
            selectedID = note.id
            apply(result.view, syncSelection: true)
            onStoreChanged?()
            toast("已恢复；请重新选择显示位置")
        } catch {
            errorMessage = noteErrorText(error)
        }
    }

    func deleteNote(id: UInt64) {
        clearError()
        guard commitDraft(), let note = notes.first(where: { $0.id == id }), note.deleted else { return }
        do {
            let view = try store.delete(id: id)
            apply(view, syncSelection: true)
            onStoreChanged?()
            toast("已永久删除")
        } catch {
            errorMessage = noteErrorText(error)
        }
    }

    // MARK: - Feedback and teardown

    func clearError() {
        errorMessage = nil
    }

    func toast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        saveTask?.cancel()
        saveTask = nil
        toastTask?.cancel()
        toastTask = nil
    }
}
