import AppKit
import SoulNoteCore
import SwiftUI

struct ManagerView: View {
    @ObservedObject var model: NoteModel
    @State private var pendingDeleteID: UInt64?

    init(model: NoteModel) {
        self.model = model
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(NoteTheme.line).frame(width: 1)
                listPane
                Rectangle().fill(NoteTheme.line).frame(width: 1)
                editorPane
            }
            .background(NoteTheme.surface)

            if let toast = model.toastMessage {
                Text(toast)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(0.84))
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 26)
                    .allowsHitTesting(false)
            }

            if let error = model.errorMessage {
                errorBanner(error)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 12)
            }

            if let pendingDeleteID,
               let note = model.notes.first(where: { $0.id == pendingDeleteID }) {
                deleteOverlay(note: note, id: pendingDeleteID)
            }
        }
        .background(NoteTheme.surface)
        .frame(minWidth: 900, minHeight: 600)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(NoteTheme.danger)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(NoteTheme.text)
                .lineLimit(2)
            Spacer(minLength: 0)
            Button("关闭") { model.clearError() }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NoteTheme.muted)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: 620)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(NoteTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(NoteTheme.danger.opacity(0.7), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 6)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("灵魂便签")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(NoteTheme.text)
                    Text("本地备忘录")
                        .font(.system(size: 12))
                        .foregroundStyle(NoteTheme.muted)
                }
            }
            .padding(.horizontal, 4)

            Button {
                model.newNote()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                    Text("新建便签")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(NoteTheme.buttonText)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(NoteTheme.accent)
                )
                .shadow(color: Color.black.opacity(0.14), radius: 2, x: 0, y: 1)
            }
            .buttonStyle(.plain)
            .padding(.top, 16)
            .padding(.bottom, 14)

            VStack(spacing: 2) {
                navButton(.all, title: "全部便签", symbol: "note.text", count: model.counts.all)
                navButton(.desktop, title: "桌面上的", symbol: "display", count: model.counts.desktop)
                navButton(.archived, title: "已归档", symbol: "archivebox", count: model.counts.archived)
                navButton(.trash, title: "回收站", symbol: "trash", count: model.counts.trash)
            }

            Spacer(minLength: 12)

            HStack(spacing: 5) {
                Circle().fill(NoteTheme.success).frame(width: 5, height: 5)
                Text("仅保存在这台电脑")
                    .font(.system(size: 12))
                    .foregroundStyle(NoteTheme.muted)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .frame(width: 196, alignment: .topLeading)
        .background(NoteTheme.surface2)
    }

    private func navButton(
        _ filter: NoteFilter,
        title: String,
        symbol: String,
        count: Int
    ) -> some View {
        let selected = model.filter == filter
        return Button {
            model.setFilter(filter)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .opacity(0.78)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
                Text("\(count)")
                    .font(.system(size: 12))
                    .foregroundStyle(NoteTheme.muted)
                    .monospacedDigit()
            }
            .foregroundStyle(selected ? NoteTheme.text : NoteTheme.textSoft)
            .padding(.horizontal, 9)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? NoteTheme.surface : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - List

    private var listPane: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.filterTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(NoteTheme.text)
                    Text(listCountLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(NoteTheme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)

            searchField
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 10)

            if model.isLoading {
                EmptyStateView(
                    symbol: "note.text",
                    title: "正在读取便签…",
                    message: "数据只存放在这台电脑上。"
                )
            } else if model.visibleNotes.isEmpty {
                listEmptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(model.visibleNotes) { note in
                            Button {
                                model.selectNote(note.id)
                            } label: {
                                NoteListRow(note: note, selected: model.selectedID == note.id)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }
        }
        .frame(width: 292)
        .background(NoteTheme.surface)
    }

    private var listCountLabel: String {
        if model.isLoading { return "读取中…" }
        let suffix = model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "匹配"
        return "\(model.visibleNotes.count) 条\(suffix)"
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(NoteTheme.muted)
            TextField(
                "搜索标题或内容",
                text: Binding(
                    get: { model.query },
                    set: { model.updateQuery($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(NoteTheme.text)

            if !model.query.isEmpty {
                Button {
                    model.clearQuery()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(NoteTheme.muted)
                }
                .buttonStyle(.plain)
                .help("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(NoteTheme.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(NoteTheme.line, lineWidth: 1)
        )
    }

    private var listEmptyState: some View {
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return EmptyStateView(
                symbol: "magnifyingglass",
                title: "没有匹配的便签",
                message: "没有找到包含“\(query)”的便签。"
            )
        }
        switch model.filter {
        case .all:
            if !model.notes.isEmpty && model.counts.all == 0 {
                return EmptyStateView(
                    symbol: "note.text",
                    title: "没有正在使用的便签",
                    message: "已归档和回收站里的便签不在这里。"
                )
            }
            return EmptyStateView(
                symbol: "note.text",
                title: "还没有便签",
                message: "写下一句话，它会出现在桌面上。"
            )
        case .desktop:
            return EmptyStateView(
                symbol: "display",
                title: "桌面上还没有便签",
                message: "新建一张，或把隐藏的便签显示在桌面上。"
            )
        case .archived:
            return EmptyStateView(
                symbol: "archivebox",
                title: "没有已归档的便签",
                message: "归档的便签会出现在这里，内容不会被删除。"
            )
        case .trash:
            return EmptyStateView(
                symbol: "trash",
                title: "回收站是空的",
                message: "移到回收站的便签会留在这里，直到你恢复或永久删除。"
            )
        }
    }

    // MARK: - Editor

    private var editorPane: some View {
        Group {
            if let note = model.selectedNote {
                EditorPane(
                    model: model,
                    note: note,
                    onPermanentDelete: { pendingDeleteID = note.id }
                )
            } else {
                editorEmptyPane
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NoteTheme.surface)
    }

    private var editorEmptyPane: some View {
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isLoading {
            return AnyView(EmptyStateView(
                symbol: "note.text",
                title: "正在读取便签…",
                message: "数据只存放在这台电脑上。"
            ))
        }
        if let error = model.errorMessage, model.notes.isEmpty {
            return AnyView(EmptyStateView(
                symbol: "exclamationmark.triangle",
                title: "无法读取本地便签",
                message: error,
                actionTitle: "重试",
                action: {
                    model.clearError()
                    model.refreshNow()
                }
            ))
        }
        if !query.isEmpty {
            return AnyView(EmptyStateView(
                symbol: "magnifyingglass",
                title: "没有找到“\(query)”",
                message: "换个关键词，或清除搜索。",
                actionTitle: "清除搜索",
                action: { model.clearQuery() }
            ))
        }
        switch model.filter {
        case .all:
            if model.counts.all == 0 && model.notes.isEmpty {
                return AnyView(EmptyStateView(
                    symbol: "note.text",
                    title: "还没有便签",
                    message: "写下一句话，它会出现在桌面上。",
                    actionTitle: "写第一条",
                    action: { model.newNote() }
                ))
            }
            if model.counts.all == 0 {
                return AnyView(EmptyStateView(
                    symbol: "note.text",
                    title: "没有正在使用的便签",
                    message: "已归档和回收站里的便签不在这里。",
                    actionTitle: "新建便签",
                    action: { model.newNote() }
                ))
            }
            return AnyView(EmptyStateView(
                symbol: "note.text",
                title: "选择一条便签",
                message: "从左侧列表选一条，或新建一条。",
                actionTitle: "新建便签",
                action: { model.newNote() }
            ))
        case .desktop:
            return AnyView(EmptyStateView(
                symbol: "display",
                title: "桌面上还没有便签",
                message: "新建一张，或把隐藏的便签显示在桌面上。",
                actionTitle: "新建便签",
                action: { model.newNote() }
            ))
        case .archived:
            return AnyView(EmptyStateView(
                symbol: "archivebox",
                title: "没有已归档的便签",
                message: "归档的便签会出现在这里，内容不会被删除。"
            ))
        case .trash:
            return AnyView(EmptyStateView(
                symbol: "trash",
                title: "回收站是空的",
                message: "移到回收站的便签会留在这里，直到你恢复或永久删除。"
            ))
        }
    }

    // MARK: - Modal

    private func deleteOverlay(note: Note, id: UInt64) -> some View {
        ZStack {
            Color.black.opacity(0.30)
                .ignoresSafeArea()
                .onTapGesture { pendingDeleteID = nil }

            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: "trash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(NoteTheme.danger)
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(NoteTheme.dangerSoft)
                    )
                    .padding(.bottom, 12)

                Text("永久删除这张便签？")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(NoteTheme.text)
                    .padding(.bottom, 7)

                Text("“\(noteDisplayTitle(note))”将被永久删除，之后无法恢复，内容也不会再保留。")
                    .font(.system(size: 13))
                    .foregroundStyle(NoteTheme.textSoft)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("取消") { pendingDeleteID = nil }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(NoteTheme.text)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(NoteTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(NoteTheme.line, lineWidth: 1)
                        )

                    Button("永久删除") {
                        model.deleteNote(id: id)
                        pendingDeleteID = nil
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(NoteTheme.dangerButtonText)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(NoteTheme.danger)
                    )
                }
                .padding(.top, 20)
            }
            .padding(21)
            .frame(width: 390)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(NoteTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(NoteTheme.line, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.28), radius: 40, x: 0, y: 16)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onTapGesture { }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct NoteListRow: View {
    let note: Note
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Circle()
                    .fill(note.color.dot)
                    .frame(width: 8, height: 8)
                Text(noteDisplayTitle(note))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(NoteTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            Text(noteSnippet(note))
                .font(.system(size: 12.5))
                .foregroundStyle(NoteTheme.textSoft)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Text(noteRelativeDate(note.updatedAt))
                    .font(.system(size: 12))
                    .foregroundStyle(NoteTheme.muted)
                Spacer(minLength: 0)
                if note.isActive && note.placement != .hidden {
                    HStack(spacing: 3) {
                        Image(systemName: note.placement.symbol)
                            .font(.system(size: 11))
                        Text(note.placement.label)
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(NoteTheme.muted)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? NoteTheme.accentSoft : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(selected ? NoteTheme.accentLine : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct EditorPane: View {
    @ObservedObject var model: NoteModel
    let note: Note
    let onPermanentDelete: () -> Void

    private var placements: [NotePlacement] { [.desktop, .float, .hidden] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField(
                "无标题便签",
                text: Binding(
                    get: { model.draftTitle },
                    set: { model.updateDraftTitle($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(NoteTheme.text)
            .disabled(model.locked)

            HStack(spacing: 8) {
                Text("最近编辑：\(noteRelativeDate(note.updatedAt))")
                    .font(.system(size: 12))
                    .foregroundStyle(NoteTheme.muted)
                savePill
            }
            .padding(.top, 5)

            if note.deleted {
                lockBanner(
                    symbol: "trash",
                    text: "在回收站里，可随时恢复",
                    danger: true
                ) {
                    Button("恢复") { model.restoreSelected() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NoteTheme.text)
                        .padding(.horizontal, 9)
                        .frame(height: 29)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(NoteTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(NoteTheme.line, lineWidth: 1)
                        )

                    Button("永久删除") { onPermanentDelete() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NoteTheme.dangerButtonText)
                        .padding(.horizontal, 9)
                        .frame(height: 29)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(NoteTheme.danger)
                        )
                }
            } else if note.archived {
                lockBanner(
                    symbol: "archivebox",
                    text: "已归档，桌面不会显示它",
                    danger: false
                ) {
                    Button("取回") { model.unarchiveSelected() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NoteTheme.text)
                        .padding(.horizontal, 9)
                        .frame(height: 29)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(NoteTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(NoteTheme.line, lineWidth: 1)
                        )
                }
            }

            ZStack(alignment: .topLeading) {
                TextEditor(
                    text: Binding(
                        get: { model.draftBody },
                        set: { model.updateDraftBody($0) }
                    )
                )
                .font(.system(size: 14))
                .foregroundStyle(NoteTheme.text)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
                .disabled(model.locked)

                if model.draftBody.isEmpty {
                    Text("写下来，之后能搜到。")
                        .font(.system(size: 14))
                        .foregroundStyle(NoteTheme.muted.opacity(0.9))
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(.top, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !model.locked {
                toolbar
            }

            footer
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private var savePill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(saveDotColor)
                .frame(width: 5, height: 5)
            Text(model.saveLabel)
                .font(.system(size: 12))
                .foregroundStyle(saveTextColor)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .frame(height: 21)
        .background(
            Capsule()
                .fill(NoteTheme.surface2)
        )
    }

    private var saveDotColor: Color {
        if model.errorMessage != nil { return NoteTheme.danger }
        if model.isSaving || model.isDirty { return NoteTheme.accent }
        return NoteTheme.success
    }

    private var saveTextColor: Color {
        if model.errorMessage != nil { return NoteTheme.danger }
        if model.isSaving || model.isDirty { return NoteTheme.accent }
        return NoteTheme.muted
    }

    private func lockBanner<Actions: View>(
        symbol: String,
        text: String,
        danger: Bool,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 12))
            Spacer(minLength: 0)
            actions()
        }
        .foregroundStyle(danger ? NoteTheme.danger : NoteTheme.textSoft)
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(danger ? NoteTheme.dangerSoft : NoteTheme.surface2)
        )
        .padding(.top, 12)
    }

    private var toolbar: some View {
        VStack(spacing: 10) {
            Rectangle()
                .fill(NoteTheme.line)
                .frame(height: 1)

            HStack(spacing: 8) {
                HStack(spacing: 1) {
                    ForEach(placements, id: \.rawValue) { placement in
                        Button {
                            model.setPlacement(placement)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: placement.symbol)
                                    .font(.system(size: 12))
                                Text(placement.label)
                                    .font(.system(size: 12, weight: note.placement == placement ? .semibold : .regular))
                            }
                            .foregroundStyle(note.placement == placement ? NoteTheme.text : NoteTheme.muted)
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(note.placement == placement ? NoteTheme.surface : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(Text(placement.help))
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(NoteTheme.surface2)
                )

                Spacer(minLength: 0)

                Button {
                    model.archiveSelected()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "archivebox")
                        Text("归档")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(NoteTheme.muted)
                    .padding(.horizontal, 7)
                    .frame(height: 29)
                }
                .buttonStyle(.plain)
                .help("从列表和桌面移除，可在已归档里取回")

                Button {
                    model.trashSelected()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                        Text("移到回收站")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(NoteTheme.muted)
                    .padding(.horizontal, 7)
                    .frame(height: 29)
                }
                .buttonStyle(.plain)
                .help("移到回收站，可以恢复")
            }
        }
        .padding(.top, 10)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if !model.locked {
                HStack(spacing: 8) {
                    ForEach(NoteColor.allCases, id: \.rawValue) { color in
                        Button {
                            model.setColor(color)
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(color.dot)
                                    .frame(width: 21, height: 21)
                                Circle()
                                    .stroke(
                                        note.color == color ? NoteTheme.surface : Color.clear,
                                        lineWidth: 2
                                    )
                                    .frame(width: 21, height: 21)
                                Circle()
                                    .stroke(
                                        note.color == color ? color.dot : Color.clear,
                                        lineWidth: 2
                                    )
                                    .frame(width: 25, height: 25)
                            }
                            .frame(width: 25, height: 25)
                        }
                        .buttonStyle(.plain)
                        .help(Text(color.label))
                    }
                }
            }

            Spacer(minLength: 0)

            Text(model.locked ? "内容仍可选中复制" : "修改会自动保存")
                .font(.system(size: 12))
                .foregroundStyle(NoteTheme.muted)
        }
        .padding(.top, 9)
    }
}

private struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(NoteTheme.muted)
                .opacity(0.68)
                .padding(.bottom, 2)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(NoteTheme.text)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(NoteTheme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(NoteTheme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(NoteTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(NoteTheme.line, lineWidth: 1)
                    )
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
