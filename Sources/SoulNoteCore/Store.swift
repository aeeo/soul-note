import Darwin
import Foundation

/// 本机 `notes.json` 的读写入口：文件锁 + 临时文件 + 原子替换。
///
/// 与 Windows Rust 实现共享 schema；GUI、CLI、测试都只通过这里读写。
public struct NoteStore {
    public let directory: URL

    public init(directory: URL) throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            if !isDirectory.boolValue {
                throw NoteError.io("数据目录不是文件夹：\(directory.path)")
            }
        } else {
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
            } catch {
                throw NoteError.io("创建数据目录 \(directory.path) 失败：\(error.localizedDescription)")
            }
        }
        self.directory = directory
    }

    public static func open() throws -> NoteStore {
        try NoteStore(directory: defaultDataDirectory())
    }

    public var dataDirectory: String { directory.path }

    public var storeURL: URL { directory.appendingPathComponent("notes.json") }

    private var lockURL: URL { directory.appendingPathComponent("notes.lock") }

    public static func defaultDataDirectory() -> URL {
        if let value = ProcessInfo.processInfo.environment["SOUL_NOTE_DATA_DIR"],
           !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: value, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("SoulNote", isDirectory: true)
    }

    public func load() throws -> Store {
        let path = storeURL.path
        guard FileManager.default.fileExists(atPath: path) else {
            return Store()
        }
        let data: Data
        do {
            data = try Data(contentsOf: storeURL)
        } catch {
            throw NoteError.io("读取 \(path) 失败：\(error.localizedDescription)")
        }
        guard let raw = String(data: data, encoding: .utf8) else {
            throw NoteError.corrupt("\(path) 不是合法 UTF-8；未覆盖")
        }
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw NoteError.corrupt("\(path) 为空；未覆盖原文件")
        }
        let store: Store
        do {
            store = try JSONDecoder().decode(Store.self, from: data)
        } catch {
            throw NoteError.corrupt("\(path) 不是合法状态文件（\(error)）；未覆盖")
        }
        if store.version != StoreSchema.version {
            throw NoteError.unsupported(
                "状态文件版本 \(store.version) 不受支持（需要 \(StoreSchema.version)）；未覆盖"
            )
        }
        return store
    }

    private func writeStore(_ store: Store) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let encoded: Data
        do {
            encoded = try encoder.encode(store)
        } catch {
            throw NoteError.io("序列化状态失败：\(error.localizedDescription)")
        }
        var data = encoded
        data.append(0x0A)

        let temporary = directory.appendingPathComponent("notes.json.tmp")
        guard FileManager.default.createFile(
            atPath: temporary.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw NoteError.io("写入 \(temporary.path) 失败")
        }
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: temporary.path
            )
            let handle = try FileHandle(forWritingTo: temporary)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw NoteError.io("写入 \(temporary.path) 失败：\(error.localizedDescription)")
        }

        let source = temporary.path
        let destination = storeURL.path
        let result = source.withCString { sourcePointer in
            destination.withCString { destinationPointer in
                Darwin.rename(sourcePointer, destinationPointer)
            }
        }
        guard result == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw NoteError.io("替换 \(destination) 失败：\(String(cString: strerror(code)))")
        }
    }

    @discardableResult
    private func withLock<T>(
        bumpRevision: Bool,
        body: (inout Store) throws -> T
    ) throws -> (value: T, store: Store) {
        let descriptor = lockURL.path.withCString { pointer in
            Darwin.open(pointer, O_CREAT | O_RDWR, 0o600)
        }
        guard descriptor >= 0 else {
            throw NoteError.io("打开锁文件 \(lockURL.path) 失败：\(String(cString: strerror(errno)))")
        }
        guard flock(descriptor, LOCK_EX) == 0 else {
            let code = errno
            _ = Darwin.close(descriptor)
            throw NoteError.io("加锁失败：\(String(cString: strerror(code)))")
        }
        defer {
            _ = flock(descriptor, LOCK_UN)
            _ = Darwin.close(descriptor)
        }

        var store = try load()
        let value = try body(&store)
        if bumpRevision {
            let (next, overflow) = store.revision.addingReportingOverflow(1)
            store.revision = overflow ? .max : next
        }
        try writeStore(store)
        return (value, store)
    }

    public func snapshot() throws -> StoreView {
        fullView(store: try load())
    }

    public func list(filter: NoteFilter = .all, query: String? = nil) throws -> StoreView {
        viewOf(store: try load(), filter: filter, query: query)
    }

    public func get(id: UInt64) throws -> Note {
        let store = try load()
        guard let note = store.notes.first(where: { $0.id == id }) else {
            throw NoteError.notFound("找不到便签 \(id)")
        }
        return note
    }

    public func create(
        title: String = "",
        body: String = "",
        color: NoteColor = .amber,
        placement: NotePlacement = .desktop
    ) throws -> (note: Note, view: StoreView) {
        try validateTitle(title)
        try validateBody(body)
        let time = nowMilliseconds()
        let (note, store) = try withLock(bumpRevision: true) { store in
            let largest = store.notes.map { $0.id }.max() ?? 0
            let (next, overflow) = max(store.nextId, largest).addingReportingOverflow(1)
            if overflow {
                throw NoteError.conflict("便签编号已用尽")
            }
            store.nextId = next
            let note = Note(
                id: next,
                title: title,
                body: body,
                color: color,
                placement: placement,
                createdAt: time,
                updatedAt: time,
                window: nil
            )
            store.notes.append(note)
            return note
        }
        return (note, fullView(store: store))
    }

    public func updateText(
        id: UInt64,
        title: String? = nil,
        body: String? = nil
    ) throws -> (note: Note, view: StoreView) {
        if title == nil && body == nil {
            throw NoteError.badRequest("至少提供 title 或 body")
        }
        if let title { try validateTitle(title) }
        if let body { try validateBody(body) }
        let time = nowMilliseconds()
        let (note, store) = try withLock(bumpRevision: true) { store in
            let index = try noteIndex(in: store, id: id)
            try requireActive(store.notes[index])
            if let title { store.notes[index].title = title }
            if let body { store.notes[index].body = body }
            store.notes[index].updatedAt = time
            return store.notes[index]
        }
        return (note, fullView(store: store))
    }

    public func setColor(id: UInt64, color: NoteColor) throws -> (note: Note, view: StoreView) {
        let (note, store) = try withLock(bumpRevision: true) { store in
            let index = try noteIndex(in: store, id: id)
            try requireActive(store.notes[index])
            store.notes[index].color = color
            return store.notes[index]
        }
        return (note, fullView(store: store))
    }

    public func setPlacement(
        id: UInt64,
        placement: NotePlacement
    ) throws -> (note: Note, view: StoreView) {
        let (note, store) = try withLock(bumpRevision: true) { store in
            let index = try noteIndex(in: store, id: id)
            try requireActive(store.notes[index])
            store.notes[index].placement = placement
            return store.notes[index]
        }
        return (note, fullView(store: store))
    }

    /// CLI `update` 的事务式更新：一次持锁、一次 revision，字段要么全部生效要么全不生效。
    public func update(
        id: UInt64,
        title: String? = nil,
        body: String? = nil,
        color: NoteColor? = nil,
        placement: NotePlacement? = nil
    ) throws -> (note: Note, view: StoreView) {
        if title == nil && body == nil && color == nil && placement == nil {
            throw NoteError.badRequest("至少提供 title、body、color 或 placement 之一")
        }
        if let title { try validateTitle(title) }
        if let body { try validateBody(body) }
        let time = nowMilliseconds()
        let touchesText = title != nil || body != nil
        let (note, store) = try withLock(bumpRevision: true) { store in
            let index = try noteIndex(in: store, id: id)
            try requireActive(store.notes[index])
            if let title { store.notes[index].title = title }
            if let body { store.notes[index].body = body }
            if let color { store.notes[index].color = color }
            if let placement { store.notes[index].placement = placement }
            if touchesText { store.notes[index].updatedAt = time }
            return store.notes[index]
        }
        return (note, fullView(store: store))
    }

    public func setArchived(
        id: UInt64,
        archived: Bool
    ) throws -> (note: Note, view: StoreView) {
        let (note, store) = try withLock(bumpRevision: true) { store in
            let index = try noteIndex(in: store, id: id)
            var note = store.notes[index]
            if note.deleted {
                throw NoteError.conflict("回收站里的便签不能直接归档或取回")
            }
            if archived {
                note.archived = true
                note.placement = .hidden
            } else {
                if !note.archived {
                    throw NoteError.conflict("这张便签没有被归档")
                }
                note.archived = false
                note.placement = .hidden
            }
            store.notes[index] = note
            return note
        }
        return (note, fullView(store: store))
    }

    public func trash(id: UInt64) throws -> (note: Note, view: StoreView) {
        let (note, store) = try withLock(bumpRevision: true) { store in
            let index = try noteIndex(in: store, id: id)
            var note = store.notes[index]
            note.deleted = true
            note.archived = false
            note.placement = .hidden
            store.notes[index] = note
            return note
        }
        return (note, fullView(store: store))
    }

    public func restore(id: UInt64) throws -> (note: Note, view: StoreView) {
        let (note, store) = try withLock(bumpRevision: true) { store in
            let index = try noteIndex(in: store, id: id)
            var note = store.notes[index]
            if !note.deleted {
                throw NoteError.conflict("这张便签不在回收站")
            }
            note.deleted = false
            note.archived = false
            note.placement = .hidden
            store.notes[index] = note
            return note
        }
        return (note, fullView(store: store))
    }

    public func delete(id: UInt64) throws -> StoreView {
        let store = try withLock(bumpRevision: true) { store in
            let index = try noteIndex(in: store, id: id)
            if !store.notes[index].deleted {
                throw NoteError.conflict("永久删除前请先把便签移到回收站")
            }
            store.notes.remove(at: index)
        }
        return fullView(store: store.store)
    }

    /// 几何信息是窗口副作用，不增加 revision；拖动窗口不需要重载正文。
    public func setWindow(id: UInt64, window: NoteWindow) throws -> Note {
        try window.validate()
        let (note, _) = try withLock(bumpRevision: false) { store in
            let index = try noteIndex(in: store, id: id)
            store.notes[index].window = window
            return store.notes[index]
        }
        return note
    }

    public func counts() throws -> Counts {
        countsOf(try load().notes)
    }
}

private func noteIndex(in store: Store, id: UInt64) throws -> Int {
    guard let index = store.notes.firstIndex(where: { $0.id == id }) else {
        throw NoteError.notFound("找不到便签 \(id)")
    }
    return index
}

private func requireActive(_ note: Note) throws {
    if note.deleted {
        throw NoteError.conflict("回收站里的便签不能编辑")
    }
    if note.archived {
        throw NoteError.conflict("已归档的便签请先取回")
    }
}
