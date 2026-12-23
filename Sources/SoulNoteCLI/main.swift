import Darwin
import Foundation
import SoulNoteCore

private let usage = """
灵魂便签的命令行入口（JSON 输出）

用法：
  soul-note-cli list [--filter all|desktop|archived|trash] [--query 文字]
  soul-note-cli get <id>
  soul-note-cli create [--title 标题] [--body 正文] [--color amber|sage|sky|rose|lilac] [--placement desktop|float|hidden]
  soul-note-cli update <id> [--title 标题] [--body 正文] [--color 颜色] [--placement 位置]
  soul-note-cli archive <id>
  soul-note-cli unarchive <id>
  soul-note-cli trash <id>
  soul-note-cli restore <id>
  soul-note-cli delete <id> --yes
  soul-note-cli status

  --json 为兼容调用方而接受，所有命令本来就输出 JSON。

退出码：0 成功 / 1 业务或存储错误 / 2 用法错误
"""

private struct Failure: Error {
    let error: NoteError
    let exitCode: Int32

    static func usage(_ message: String) -> Failure {
        Failure(error: NoteError.badRequest(message), exitCode: 2)
    }

    static func business(_ error: NoteError) -> Failure {
        Failure(error: error, exitCode: 1)
    }
}

private struct ErrorResponse: Encodable {
    let version = 1
    let ok = false
    let error: NoteError
}

private struct NoteResponse: Encodable {
    let version = 1
    let ok = true
    let note: Note
    let revision: UInt64
    let counts: Counts?

    private enum CodingKeys: String, CodingKey {
        case version
        case ok
        case note
        case revision
        case counts
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(ok, forKey: .ok)
        try container.encode(note, forKey: .note)
        try container.encode(revision, forKey: .revision)
        if let counts {
            try container.encode(counts, forKey: .counts)
        }
    }
}

private struct ListResponse: Encodable {
    let version = 1
    let ok = true
    let filter: String
    let query: String?
    let revision: UInt64
    let counts: Counts
    let notes: [Note]

    private enum CodingKeys: String, CodingKey {
        case version
        case ok
        case filter
        case query
        case revision
        case counts
        case notes
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(ok, forKey: .ok)
        try container.encode(filter, forKey: .filter)
        if let query {
            try container.encode(query, forKey: .query)
        } else {
            try container.encodeNil(forKey: .query)
        }
        try container.encode(revision, forKey: .revision)
        try container.encode(counts, forKey: .counts)
        try container.encode(notes, forKey: .notes)
    }
}

private struct DeleteResponse: Encodable {
    let version = 1
    let ok = true
    let deletedId: UInt64
    let revision: UInt64
    let counts: Counts
}

private struct StatusResponse: Encodable {
    let ok = true
    let app: String
    let shape: String
    let platform: String
    let version: String
    let dataDir: String
    let revision: UInt64
    let counts: Counts
}

private func writeStderr(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
}

private func printJSON<T: Encodable>(_ value: T) {
    do {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            writeStderr("[soul-note-cli] JSON 输出不是 UTF-8\n")
            exit(1)
        }
        print(text)
    } catch {
        writeStderr("[soul-note-cli] JSON 编码失败：\(error.localizedDescription)\n")
        exit(1)
    }
}

private func takeValue(
    _ arguments: [String],
    _ index: inout Int,
    _ flag: String
) throws -> String {
    guard index + 1 < arguments.count else {
        throw Failure.usage("\(flag) 后面缺少值")
    }
    index += 1
    return arguments[index]
}

private func parseId(_ arguments: [String], _ index: inout Int) throws -> UInt64 {
    guard index < arguments.count else {
        throw Failure.usage("缺少便签 id")
    }
    let raw = arguments[index]
    guard let id = UInt64(raw), id > 0 else {
        throw Failure.usage("便签 id 必须是正整数：\(raw)")
    }
    index += 1
    return id
}

private func noteResponse(note: Note, view: StoreView, includeCounts: Bool = true) -> NoteResponse {
    NoteResponse(
        note: note,
        revision: view.revision,
        counts: includeCounts ? view.counts : nil
    )
}

private func unknownArguments(_ arguments: [String], from index: Int) throws {
    if index < arguments.count {
        throw Failure.usage("未知参数：\(arguments[index])")
    }
}

private func valueFlags(for command: String) -> Set<String> {
    switch command {
    case "list":
        return ["--filter", "--query"]
    case "create", "update":
        return ["--title", "--body", "--color", "--placement"]
    default:
        return []
    }
}

/// 去掉 `--json` 开关，但保留选项值：`--title ""` 和 `--title --json` 都是合法值。
private func normalizedArguments(_ arguments: [String], command: String) -> [String] {
    let flags = valueFlags(for: command)
    var result: [String] = []
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if argument == "--json" {
            index += 1
            continue
        }
        result.append(argument)
        if flags.contains(argument), index + 1 < arguments.count {
            result.append(arguments[index + 1])
            index += 2
        } else {
            index += 1
        }
    }
    return result
}

private func runCommand(_ arguments: [String]) -> Int32 {
    do {
        let store = try NoteStore.open()
        guard let command = arguments.first else {
            throw Failure.usage("缺少命令")
        }
        var index = 1
        switch command {
        case "list":
            var filter = NoteFilter.all
            var query: String?
            while index < arguments.count {
                switch arguments[index] {
                case "--filter":
                    filter = try NoteFilter.parse(try takeValue(arguments, &index, "--filter"))
                case "--query":
                    query = try takeValue(arguments, &index, "--query")
                default:
                    throw Failure.usage("未知参数：\(arguments[index])")
                }
                index += 1
            }
            let view = try store.list(filter: filter, query: query)
            printJSON(ListResponse(
                filter: filter.rawValue,
                query: query,
                revision: view.revision,
                counts: view.counts,
                notes: view.notes
            ))
            return 0

        case "get":
            let id = try parseId(arguments, &index)
            try unknownArguments(arguments, from: index)
            let note = try store.get(id: id)
            let view = try store.snapshot()
            printJSON(NoteResponse(note: note, revision: view.revision, counts: nil))
            return 0

        case "create":
            var title = ""
            var body = ""
            var color = NoteColor.amber
            var placement = NotePlacement.desktop
            while index < arguments.count {
                switch arguments[index] {
                case "--title":
                    title = try takeValue(arguments, &index, "--title")
                case "--body":
                    body = try takeValue(arguments, &index, "--body")
                case "--color":
                    color = try NoteColor.parse(try takeValue(arguments, &index, "--color"))
                case "--placement":
                    placement = try NotePlacement.parse(try takeValue(arguments, &index, "--placement"))
                default:
                    throw Failure.usage("未知参数：\(arguments[index])")
                }
                index += 1
            }
            let created = try store.create(title: title, body: body, color: color, placement: placement)
            printJSON(noteResponse(note: created.note, view: created.view))
            return 0

        case "update":
            let id = try parseId(arguments, &index)
            var title: String?
            var body: String?
            var color: NoteColor?
            var placement: NotePlacement?
            while index < arguments.count {
                switch arguments[index] {
                case "--title":
                    title = try takeValue(arguments, &index, "--title")
                case "--body":
                    body = try takeValue(arguments, &index, "--body")
                case "--color":
                    color = try NoteColor.parse(try takeValue(arguments, &index, "--color"))
                case "--placement":
                    placement = try NotePlacement.parse(try takeValue(arguments, &index, "--placement"))
                default:
                    throw Failure.usage("未知参数：\(arguments[index])")
                }
                index += 1
            }
            if title == nil && body == nil && color == nil && placement == nil {
                throw Failure.usage("update 至少提供 --title / --body / --color / --placement 之一")
            }
            if title != nil || body != nil {
                _ = try store.updateText(id: id, title: title, body: body)
            }
            if let color {
                _ = try store.setColor(id: id, color: color)
            }
            if let placement {
                _ = try store.setPlacement(id: id, placement: placement)
            }
            let note = try store.get(id: id)
            let view = try store.snapshot()
            printJSON(noteResponse(note: note, view: view))
            return 0

        case "archive", "unarchive", "trash", "restore":
            let id = try parseId(arguments, &index)
            try unknownArguments(arguments, from: index)
            let result: (note: Note, view: StoreView)
            switch command {
            case "archive":
                result = try store.setArchived(id: id, archived: true)
            case "unarchive":
                result = try store.setArchived(id: id, archived: false)
            case "trash":
                result = try store.trash(id: id)
            default:
                result = try store.restore(id: id)
            }
            printJSON(noteResponse(note: result.note, view: result.view))
            return 0

        case "delete":
            let id = try parseId(arguments, &index)
            var confirmed = false
            while index < arguments.count {
                if arguments[index] == "--yes" {
                    confirmed = true
                } else {
                    throw Failure.usage("未知参数：\(arguments[index])")
                }
                index += 1
            }
            if !confirmed {
                throw Failure.usage("永久删除必须带 --yes")
            }
            let view = try store.delete(id: id)
            printJSON(DeleteResponse(
                deletedId: id,
                revision: view.revision,
                counts: view.counts
            ))
            return 0

        case "status":
            try unknownArguments(arguments, from: index)
            let loaded = try store.load()
            printJSON(StatusResponse(
                app: AppIdentity.bundleID,
                shape: AppIdentity.shape,
                platform: AppIdentity.platform,
                version: AppVersion.value,
                dataDir: store.dataDirectory,
                revision: loaded.revision,
                counts: countsOf(loaded.notes)
            ))
            return 0

        default:
            throw Failure.usage("未知命令：\(command)")
        }
    } catch let failure as Failure {
        printJSON(ErrorResponse(error: failure.error))
        return failure.exitCode
    } catch let error as NoteError {
        printJSON(ErrorResponse(error: error))
        return 1
    } catch {
        printJSON(ErrorResponse(error: NoteError.io("未预期错误：\(error.localizedDescription)")))
        return 1
    }
}

var rawArguments = Array(CommandLine.arguments.dropFirst())
while rawArguments.first == "--json" {
    rawArguments.removeFirst()
}

guard let command = rawArguments.first else {
    writeStderr(usage + "\n")
    exit(2)
}

switch command {
case "-h", "--help":
    print(usage)
    exit(0)
case "--version":
    print(AppVersion.value)
    exit(0)
default:
    break
}

let arguments = [command] + normalizedArguments(Array(rawArguments.dropFirst()), command: command)
exit(runCommand(arguments))
