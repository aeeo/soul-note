import Foundation
import XCTest
import SoulNoteCore

private final class ErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []

    func record(_ error: Error) {
        lock.lock()
        messages.append(String(describing: error))
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return messages.count
    }
}

final class StoreTests: XCTestCase {
    private var directory: URL!
    private var store: NoteStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("soul-note-tests-\(UUID().uuidString)", isDirectory: true)
        store = try NoteStore(directory: directory)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testCreateUpdateSearchAndViews() throws {
        let first = try store.create(
            title: "本周要做的三件事",
            body: "整理桌面\n把标签补全",
            color: .amber,
            placement: .desktop
        )
        XCTAssertEqual(first.note.id, 1)
        XCTAssertEqual(first.view.revision, 1)
        XCTAssertEqual(first.view.counts, Counts(all: 1, desktop: 1, archived: 0, trash: 0))

        let second = try store.create(
            title: "灵感",
            body: "便签应该像一张纸：打开就能写，不用登录。",
            color: .lilac,
            placement: .float
        )
        XCTAssertEqual(second.note.id, 2)
        XCTAssertEqual(second.view.counts.desktop, 2)

        let updated = try store.updateText(id: 2, title: "灵感 · 桌面便签", body: nil)
        XCTAssertEqual(updated.note.title, "灵感 · 桌面便签")
        XCTAssertEqual(updated.note.body, "便签应该像一张纸：打开就能写，不用登录。")

        let matched = try store.list(filter: .all, query: "  标签 桌面 ")
        XCTAssertEqual(matched.notes.map(\.id), [1])
        let none = try store.list(filter: .all, query: "no-such-word")
        XCTAssertTrue(none.notes.isEmpty)
        let all = try store.list(query: "BODY")
        XCTAssertTrue(all.notes.isEmpty)
        let caseInsensitive = try store.list(filter: .all, query: "便签".lowercased())
        XCTAssertEqual(caseInsensitive.notes.map(\.id), [2])
    }

    func testArchiveTrashRestoreAndDelete() throws {
        let created = try store.create(title: "生命週期", body: "归档后应当隐藏")
        XCTAssertEqual(created.note.placement, .desktop)

        let archived = try store.setArchived(id: created.note.id, archived: true)
        XCTAssertTrue(archived.note.archived)
        XCTAssertEqual(archived.note.placement, .hidden)
        XCTAssertFalse(archived.note.isActive)
        XCTAssertEqual(archived.view.counts, Counts(all: 0, desktop: 0, archived: 1, trash: 0))

        let unarchived = try store.setArchived(id: created.note.id, archived: false)
        XCTAssertFalse(unarchived.note.archived)
        XCTAssertEqual(unarchived.note.placement, .hidden)

        let trashed = try store.trash(id: created.note.id)
        XCTAssertTrue(trashed.note.deleted)
        XCTAssertEqual(trashed.note.placement, .hidden)
        XCTAssertEqual(trashed.view.counts.trash, 1)

        let restored = try store.restore(id: created.note.id)
        XCTAssertFalse(restored.note.deleted)
        XCTAssertEqual(restored.note.placement, .hidden)
        XCTAssertEqual(restored.view.counts.all, 1)

        let trashedAgain = try store.trash(id: created.note.id)
        XCTAssertTrue(trashedAgain.note.deleted)
        let deleted = try store.delete(id: created.note.id)
        XCTAssertTrue(deleted.notes.isEmpty)

        XCTAssertThrowsError(try store.delete(id: 99)) { error in
            XCTAssertEqual((error as? NoteError)?.code, "not-found")
        }
    }

    func testDeleteRequiresTrashAndLifecycleConflicts() throws {
        let created = try store.create(title: "还不能删除")
        XCTAssertThrowsError(try store.delete(id: created.note.id)) { error in
            XCTAssertEqual((error as? NoteError)?.code, "conflict")
        }
        XCTAssertThrowsError(try store.restore(id: created.note.id)) { error in
            XCTAssertEqual((error as? NoteError)?.code, "conflict")
        }

        _ = try store.trash(id: created.note.id)
        XCTAssertThrowsError(try store.updateText(id: created.note.id, title: "x", body: nil)) { error in
            XCTAssertEqual((error as? NoteError)?.code, "conflict")
        }
        XCTAssertThrowsError(try store.setColor(id: created.note.id, color: .rose)) { error in
            XCTAssertEqual((error as? NoteError)?.code, "conflict")
        }
        XCTAssertThrowsError(try store.setArchived(id: created.note.id, archived: true)) { error in
            XCTAssertEqual((error as? NoteError)?.code, "conflict")
        }
    }

    func testWindowGeometryDoesNotBumpRevision() throws {
        let created = try store.create(title: "几何")
        let frame = NoteWindow(x: 120.5, y: 88.25, width: 300, height: 280)
        let changed = try store.setWindow(id: created.note.id, window: frame)
        XCTAssertEqual(changed.window, frame)
        let loaded = try store.load()
        XCTAssertEqual(loaded.revision, created.view.revision)
        XCTAssertEqual(loaded.notes.first?.window, frame)
        XCTAssertThrowsError(try store.setWindow(
            id: created.note.id,
            window: NoteWindow(x: .nan, y: 0, width: 300, height: 280)
        ))
    }

    func testLimitsCountUnicodeScalars() throws {
        let atLimit = String(repeating: "便", count: StoreSchema.maxTitleScalars)
        XCTAssertNoThrow(try validateTitle(atLimit))
        XCTAssertThrowsError(try validateTitle(atLimit + "便")) { error in
            XCTAssertEqual((error as? NoteError)?.code, "invalid")
        }
        let emojiLimit = String(repeating: "😀", count: StoreSchema.maxBodyScalars)
        XCTAssertNoThrow(try validateBody(emojiLimit))
        XCTAssertThrowsError(try validateBody(emojiLimit + "😀"))
    }

    func testCorruptEmptyAndUnsupportedFilesAreNeverOverwritten() throws {
        let bad = Data("{ not valid json".utf8)
        try bad.write(to: store.storeURL)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual((error as? NoteError)?.code, "corrupt")
        }
        XCTAssertThrowsError(try store.create(title: "不能写坏文件")) { error in
            XCTAssertEqual((error as? NoteError)?.code, "corrupt")
        }
        XCTAssertEqual(try Data(contentsOf: store.storeURL), bad)

        try Data("   \n".utf8).write(to: store.storeURL)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual((error as? NoteError)?.code, "corrupt")
        }

        let invalidUTF8 = Data([0xFF, 0xFE, 0x00])
        try invalidUTF8.write(to: store.storeURL)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual((error as? NoteError)?.code, "corrupt")
        }
        XCTAssertEqual(try Data(contentsOf: store.storeURL), invalidUTF8)

        let missingVersion = Data("{\"nextId\":0,\"revision\":0,\"notes\":[]}".utf8)
        try missingVersion.write(to: store.storeURL)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual((error as? NoteError)?.code, "corrupt")
        }
        XCTAssertEqual(try Data(contentsOf: store.storeURL), missingVersion)

        let versionTwo = Data("""
        {"version":2,"nextId":0,"revision":0,"notes":[]}
        """.utf8)
        try versionTwo.write(to: store.storeURL)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual((error as? NoteError)?.code, "unsupported")
        }
        XCTAssertEqual(try Data(contentsOf: store.storeURL), versionTwo)
    }

    func testRootFieldsRejectNullAndMissingLikeWindows() throws {
        let cases: [(String, String)] = [
            ("notes: null", #"{"version":1,"nextId":0,"revision":0,"notes":null}"#),
            ("nextId: null", #"{"version":1,"nextId":null,"revision":0,"notes":[]}"#),
            ("revision: null", #"{"version":1,"nextId":0,"revision":null,"notes":[]}"#),
            ("missing notes", #"{"version":1,"nextId":0,"revision":0}"#),
            ("missing nextId", #"{"version":1,"revision":0,"notes":[]}"#),
            ("missing revision", #"{"version":1,"nextId":0,"notes":[]}"#),
        ]
        for (label, raw) in cases {
            let data = Data(raw.utf8)
            try data.write(to: store.storeURL)
            XCTAssertThrowsError(try store.load(), label) { error in
                XCTAssertEqual((error as? NoteError)?.code, "corrupt", label)
            }
            XCTAssertThrowsError(try store.create(title: "不能写坏文件"), label) { error in
                XCTAssertEqual((error as? NoteError)?.code, "corrupt", label)
            }
            XCTAssertEqual(try Data(contentsOf: store.storeURL), data, label)
        }
    }

    func testUpdateIsOneRevisionTransaction() throws {
        let created = try store.create(
            title: "旧标题",
            body: "旧正文",
            color: .amber,
            placement: .desktop
        )
        let id = created.note.id
        let updated = try store.update(
            id: id,
            title: "新标题",
            body: "新正文",
            color: .rose,
            placement: .float
        )
        XCTAssertEqual(updated.view.revision, created.view.revision + 1)
        XCTAssertEqual(updated.note.title, "新标题")
        XCTAssertEqual(updated.note.body, "新正文")
        XCTAssertEqual(updated.note.color, .rose)
        XCTAssertEqual(updated.note.placement, .float)

        let before = try store.load()
        XCTAssertThrowsError(try store.update(
            id: id,
            title: String(repeating: "便", count: StoreSchema.maxTitleScalars + 1),
            color: .sage,
            placement: .hidden
        )) { error in
            XCTAssertEqual((error as? NoteError)?.code, "invalid")
        }
        XCTAssertEqual(try store.load(), before)

        _ = try store.setArchived(id: id, archived: true)
        let archived = try store.load()
        XCTAssertThrowsError(try store.update(
            id: id,
            title: "不能写入",
            body: "不能写入",
            color: .sky,
            placement: .desktop
        )) { error in
            XCTAssertEqual((error as? NoteError)?.code, "conflict")
        }
        XCTAssertEqual(try store.load(), archived)
    }

    func testConcurrentArchiveAndUpdateNeverLeavesPartialFields() throws {
        let iterations = 24
        for index in 0..<iterations {
            let originalTitle = "原始标题 \(index)"
            let created = try store.create(title: originalTitle, body: "原始正文")
            let id = created.note.id
            let errors = ErrorBox()
            let group = DispatchGroup()
            DispatchQueue.global().async(group: group) {
                do {
                    _ = try self.store.update(
                        id: id,
                        title: "新标题",
                        body: "新正文",
                        color: .rose,
                        placement: .float
                    )
                } catch {
                    if (error as? NoteError)?.code != "conflict" {
                        errors.record(error)
                    }
                }
            }
            DispatchQueue.global().async(group: group) {
                do {
                    _ = try self.store.setArchived(id: id, archived: true)
                } catch {
                    errors.record(error)
                }
            }
            group.wait()
            XCTAssertEqual(errors.count, 0)
            let note = try XCTUnwrap(try store.load().notes.first(where: { $0.id == id }))
            XCTAssertTrue(note.archived)
            let allNew = note.title == "新标题" && note.body == "新正文" && note.color == .rose
            let allOld = note.title == originalTitle && note.body == "原始正文" && note.color == .amber
            XCTAssertTrue(allNew || allOld, "update 留下了部分字段")
        }
    }

    func testFileFormatMatchesWindowsShape() throws {
        let created = try store.create(
            title: "共享格式",
            body: "两端读同一个 notes.json",
            color: .sky,
            placement: .float
        )
        let raw = try Data(contentsOf: store.storeURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertEqual(object["nextId"] as? Int, 1)
        XCTAssertEqual(object["revision"] as? Int, 1)
        let notes = try XCTUnwrap(object["notes"] as? [[String: Any]])
        let note = try XCTUnwrap(notes.first)
        XCTAssertEqual(note["id"] as? Int, 1)
        XCTAssertEqual(note["color"] as? String, "sky")
        XCTAssertEqual(note["placement"] as? String, "float")
        XCTAssertEqual(note["archived"] as? Bool, false)
        XCTAssertNil(note["window"])
        XCTAssertNotNil(note["createdAt"])
        XCTAssertNotNil(note["updatedAt"])
        XCTAssertEqual(created.note.id, 1)

        let permissions = try FileManager.default
            .attributesOfItem(atPath: store.storeURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
    }

    func testReadsStoreWrittenByWindows() throws {
        let raw = Data("""
        {
          "version": 1,
          "nextId": 4,
          "revision": 9,
          "notes": [
            {
              "id": 4,
              "title": "从 Windows 写来的",
              "body": "两端共用 schema",
              "color": "rose",
              "placement": "desktop",
              "archived": false,
              "deleted": false,
              "createdAt": 1700000000000,
              "updatedAt": 1700000000000,
              "window": { "x": 100, "y": 120, "width": 300, "height": 280 }
            }
          ]
        }
        """.utf8)
        try raw.write(to: store.storeURL)
        let loaded = try store.load()
        XCTAssertEqual(loaded.revision, 9)
        XCTAssertEqual(loaded.nextId, 4)
        XCTAssertEqual(loaded.notes.first?.title, "从 Windows 写来的")
        XCTAssertEqual(loaded.notes.first?.window, NoteWindow(x: 100, y: 120, width: 300, height: 280))
        let next = try store.create(title: "接着编号")
        XCTAssertEqual(next.note.id, 5)
        XCTAssertEqual(try store.load().nextId, 5)
    }

    func testConcurrentCreatesStayUnique() throws {
        let iterations = 16
        let errors = ErrorBox()
        DispatchQueue.concurrentPerform(iterations: iterations) { index in
            do {
                _ = try store.create(title: "并发 \(index)")
            } catch {
                errors.record(error)
            }
        }
        XCTAssertEqual(errors.count, 0)
        let ids = try store.load().notes.map(\.id)
        XCTAssertEqual(ids.count, iterations)
        XCTAssertEqual(Set(ids).count, iterations)
    }
}
