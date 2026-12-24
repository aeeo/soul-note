import Foundation
import SoulNoteCore

func noteErrorText(_ error: Error) -> String {
    if let error = error as? NoteError {
        return error.message
    }
    return error.localizedDescription
}

func isNoteConflict(_ error: Error) -> Bool {
    (error as? NoteError)?.code == "conflict"
}

func noteClock(_ milliseconds: UInt64) -> String {
    let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000.0)
    let components = Calendar.current.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
}

func noteRelativeDate(_ milliseconds: UInt64) -> String {
    let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000.0)
    let calendar = Calendar.current
    let now = Date()
    let days = calendar.dateComponents(
        [.day],
        from: calendar.startOfDay(for: date),
        to: calendar.startOfDay(for: now)
    ).day ?? 0
    if days == 0 {
        return "今天 \(noteClock(milliseconds))"
    }
    if days == 1 {
        return "昨天 \(noteClock(milliseconds))"
    }
    let dateYear = calendar.component(.year, from: date)
    let nowYear = calendar.component(.year, from: now)
    let month = calendar.component(.month, from: date)
    let day = calendar.component(.day, from: date)
    if dateYear == nowYear {
        return "\(month)月\(day)日"
    }
    return "\(dateYear)年\(month)月\(day)日"
}

func noteDisplayTitle(_ note: Note) -> String {
    let trimmed = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "无标题便签" : trimmed
}

func noteSnippet(_ note: Note) -> String {
    let collapsed = note.body
        .split(whereSeparator: { $0.isWhitespace })
        .joined(separator: " ")
    return collapsed.isEmpty ? "还没有内容" : collapsed
}
