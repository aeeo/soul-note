import Foundation

/// 数据文件格式与两端共用的限制。
public enum StoreSchema {
    public static let version = 1
    public static let maxTitleScalars = 200
    public static let maxBodyScalars = 100_000
}

public struct NoteError: Error, Codable, Equatable, Sendable, LocalizedError {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { "\(code): \(message)" }

    public static func badRequest(_ message: String) -> NoteError {
        NoteError(code: "bad-request", message: message)
    }

    public static func invalid(_ message: String) -> NoteError {
        NoteError(code: "invalid", message: message)
    }

    public static func notFound(_ message: String) -> NoteError {
        NoteError(code: "not-found", message: message)
    }

    public static func conflict(_ message: String) -> NoteError {
        NoteError(code: "conflict", message: message)
    }

    public static func io(_ message: String) -> NoteError {
        NoteError(code: "io", message: message)
    }

    public static func corrupt(_ message: String) -> NoteError {
        NoteError(code: "corrupt", message: message)
    }

    public static func unsupported(_ message: String) -> NoteError {
        NoteError(code: "unsupported", message: message)
    }
}

public enum NoteColor: String, Codable, CaseIterable, Equatable, Sendable {
    case amber
    case sage
    case sky
    case rose
    case lilac

    public static func parse(_ value: String) throws -> NoteColor {
        guard let color = NoteColor(rawValue: value) else {
            throw NoteError.invalid("未知便签颜色：\(value)")
        }
        return color
    }
}

public enum NotePlacement: String, Codable, Equatable, Sendable {
    case desktop
    case float
    case hidden

    public static func parse(_ value: String) throws -> NotePlacement {
        guard let placement = NotePlacement(rawValue: value) else {
            throw NoteError.invalid("未知显示位置：\(value)")
        }
        return placement
    }
}

public struct NoteWindow: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func validate() throws {
        let values = [x, y, width, height]
        if values.contains(where: { !$0.isFinite }) {
            throw NoteError.invalid("窗口位置必须是有限数值")
        }
        if width < 1.0 || height < 1.0 {
            throw NoteError.invalid("窗口宽高必须大于 0")
        }
    }
}

public struct Note: Codable, Equatable, Identifiable, Sendable {
    public var id: UInt64
    public var title: String
    public var body: String
    public var color: NoteColor
    public var placement: NotePlacement
    public var archived: Bool
    public var deleted: Bool
    public var createdAt: UInt64
    public var updatedAt: UInt64
    public var window: NoteWindow?

    public init(
        id: UInt64,
        title: String,
        body: String,
        color: NoteColor,
        placement: NotePlacement,
        archived: Bool = false,
        deleted: Bool = false,
        createdAt: UInt64,
        updatedAt: UInt64,
        window: NoteWindow? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.color = color
        self.placement = placement
        self.archived = archived
        self.deleted = deleted
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.window = window
    }

    public var isActive: Bool { !archived && !deleted }

    public var isVisible: Bool { isActive && placement != .hidden }
}

/// `notes.json` 的根对象。version 必须存在且为 1；nextId/revision/notes 缺失时
/// 按 Rust 端默认值读取。空文件、损坏 JSON 与不支持的版本永远不会被自动覆盖。
public struct Store: Codable, Equatable, Sendable {
    public var version: Int
    public var nextId: UInt64
    public var revision: UInt64
    public var notes: [Note]

    private enum CodingKeys: String, CodingKey {
        case version
        case nextId
        case revision
        case notes
    }

    public init(
        version: Int = StoreSchema.version,
        nextId: UInt64 = 0,
        revision: UInt64 = 0,
        notes: [Note] = []
    ) {
        self.version = version
        self.nextId = nextId
        self.revision = revision
        self.notes = notes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        nextId = try container.decodeIfPresent(UInt64.self, forKey: .nextId) ?? 0
        revision = try container.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0
        notes = try container.decodeIfPresent([Note].self, forKey: .notes) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(nextId, forKey: .nextId)
        try container.encode(revision, forKey: .revision)
        try container.encode(notes, forKey: .notes)
    }
}

public struct Counts: Codable, Equatable, Sendable {
    public var all: Int
    public var desktop: Int
    public var archived: Int
    public var trash: Int

    public init(all: Int, desktop: Int, archived: Int, trash: Int) {
        self.all = all
        self.desktop = desktop
        self.archived = archived
        self.trash = trash
    }
}

/// 管理器、便签窗口和 CLI 共用的只读视图。
public struct StoreView: Codable, Equatable, Sendable {
    public var revision: UInt64
    public var counts: Counts
    public var notes: [Note]

    public init(revision: UInt64, counts: Counts, notes: [Note]) {
        self.revision = revision
        self.counts = counts
        self.notes = notes
    }
}

public enum NoteFilter: String, Codable, Equatable, Sendable {
    case all
    case desktop
    case archived
    case trash

    public static func parse(_ value: String) throws -> NoteFilter {
        guard let filter = NoteFilter(rawValue: value) else {
            throw NoteError.invalid("未知筛选：\(value)")
        }
        return filter
    }
}

public func validateTitle(_ title: String) throws {
    if title.unicodeScalars.count > StoreSchema.maxTitleScalars {
        throw NoteError.invalid("标题最多 \(StoreSchema.maxTitleScalars) 个字符")
    }
}

public func validateBody(_ body: String) throws {
    if body.unicodeScalars.count > StoreSchema.maxBodyScalars {
        throw NoteError.invalid("正文最多 \(StoreSchema.maxBodyScalars) 个字符")
    }
}

public func nowMilliseconds() -> UInt64 {
    let milliseconds = Date().timeIntervalSince1970 * 1000.0
    guard milliseconds.isFinite, milliseconds >= 0 else { return 0 }
    return UInt64(milliseconds.rounded(.down))
}

public func countsOf(_ notes: [Note]) -> Counts {
    Counts(
        all: notes.filter { $0.isActive }.count,
        desktop: notes.filter { $0.isVisible }.count,
        archived: notes.filter { $0.archived && !$0.deleted }.count,
        trash: notes.filter { $0.deleted }.count
    )
}

public func matchesFilter(_ note: Note, _ filter: NoteFilter) -> Bool {
    switch filter {
    case .all: return note.isActive
    case .desktop: return note.isVisible
    case .archived: return note.archived && !note.deleted
    case .trash: return note.deleted
    }
}

public func matchesQuery(_ note: Note, query: String?) -> Bool {
    guard let raw = query?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return true
    }
    let terms = raw
        .split(whereSeparator: { $0.isWhitespace })
        .map { $0.lowercased() }
    guard !terms.isEmpty else { return true }
    let haystack = "\(note.title)\n\(note.body)".lowercased()
    return terms.allSatisfy { haystack.contains($0) }
}

public func filteredNotes(store: Store, filter: NoteFilter, query: String?) -> [Note] {
    filterNotes(store.notes, filter: filter, query: query)
}

/// 对任意便签数组执行核心筛选、搜索与排序。GUI 只展示结果，不另写规则。
public func filterNotes(_ notes: [Note], filter: NoteFilter, query: String?) -> [Note] {
    notes
        .filter { matchesFilter($0, filter) && matchesQuery($0, query: query) }
        .sorted(by: noteSort)
}

public func sortedNotes(store: Store) -> [Note] {
    store.notes.sorted(by: noteSort)
}

private func noteSort(_ left: Note, _ right: Note) -> Bool {
    if left.updatedAt != right.updatedAt {
        return left.updatedAt > right.updatedAt
    }
    return left.id > right.id
}

public func fullView(store: Store) -> StoreView {
    StoreView(
        revision: store.revision,
        counts: countsOf(store.notes),
        notes: sortedNotes(store: store)
    )
}

public func viewOf(store: Store, filter: NoteFilter, query: String?) -> StoreView {
    StoreView(
        revision: store.revision,
        counts: countsOf(store.notes),
        notes: filteredNotes(store: store, filter: filter, query: query)
    )
}
