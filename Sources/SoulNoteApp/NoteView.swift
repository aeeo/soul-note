import AppKit
import SoulNoteCore
import SwiftUI

struct NoteView: View {
    @ObservedObject var model: NoteWindowModel
    private var placements: [NotePlacement] { [.desktop, .float, .hidden] }

    init(model: NoteWindowModel) {
        self.model = model
    }

    var body: some View {
        Group {
            if let note = model.note {
                card(note)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }

    private func card(_ note: Note) -> some View {
        VStack(spacing: 0) {
            topBar(note)
            editor(note)
            footer(note)
        }
        .background(
            LinearGradient(
                colors: [note.color.paper, note.color.paperEdge],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(note.color.border, lineWidth: 1)
        )
        .overlay(alignment: .bottomTrailing) {
            WindowResizeHandle()
                .frame(width: 18, height: 18)
                .overlay {
                    Image(systemName: "arrow.down.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(note.color.ink.opacity(0.34))
                        .allowsHitTesting(false)
                }
                .padding(.trailing, 3)
                .padding(.bottom, 3)
        }
    }

    private func topBar(_ note: Note) -> some View {
        HStack(spacing: 0) {
            WindowDragArea()
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .overlay(alignment: .leading) {
                    DragDots(color: note.color.muted)
                        .padding(.leading, 10)
                        .allowsHitTesting(false)
                }

            Button {
                model.openManager()
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 29, height: 29)
                    .foregroundStyle(note.color.ink.opacity(0.66))
            }
            .buttonStyle(.plain)
            .help("打开管理器")
            .accessibilityLabel("打开管理器")

            Menu {
                Button("新建便签") { model.newNote() }
                Button("打开管理器") { model.openManager() }
                Divider()
                ForEach(placements, id: \.rawValue) { placement in
                    Button {
                        model.setPlacement(placement)
                    } label: {
                        Label(
                            placement.label,
                            systemImage: note.placement == placement ? "checkmark" : placement.symbol
                        )
                    }
                }
                Divider()
                Button("归档") { model.archive() }
                Button("移到回收站", role: .destructive) { model.trash() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 29, height: 29)
                    .foregroundStyle(note.color.ink.opacity(0.66))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多操作")
            .accessibilityLabel("更多操作")
        }
        .padding(.leading, 3)
        .padding(.trailing, 9)
        .frame(height: 36)
    }

    private func editor(_ note: Note) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField(
                "便签标题",
                text: Binding(
                    get: { model.title },
                    set: { model.updateTitle($0) }
                )
            )
            .textFieldStyle(.plain)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(note.color.ink)

            ZStack(alignment: .topLeading) {
                TextEditor(
                    text: Binding(
                        get: { model.body },
                        set: { model.updateBody($0) }
                    )
                )
                .font(.system(size: 14))
                .foregroundStyle(note.color.ink)
                .scrollContentBackground(.hidden)
                .background(Color.clear)

                if model.body.isEmpty {
                    Text("写点什么…")
                        .font(.system(size: 14))
                        .foregroundStyle(note.color.muted.opacity(0.9))
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func footer(_ note: Note) -> some View {
        HStack(spacing: 8) {
            Text(model.saveLabel)
                .font(.system(size: 12))
                .foregroundStyle(saveColor(note))
                .monospacedDigit()
                .lineLimit(1)
                .help(Text(model.lastError ?? ""))
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                Image(systemName: note.placement.symbol)
                    .font(.system(size: 11, weight: .medium))
                Text(note.placement.label)
                    .font(.system(size: 12))
            }
            .foregroundStyle(note.color.ink)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(
                Capsule()
                    .fill(note.color.controlBackground)
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 7)
        .padding(.bottom, 11)
    }

    private func saveColor(_ note: Note) -> Color {
        if model.hasSaveError { return NoteTheme.danger }
        if model.isSaving || model.isDirty { return note.color.accent }
        return note.color.muted
    }
}

private struct DragDots: View {
    let color: Color

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Circle().frame(width: 3, height: 3)
                Circle().frame(width: 3, height: 3)
                Circle().frame(width: 3, height: 3)
            }
            HStack(spacing: 3) {
                Circle().frame(width: 3, height: 3)
                Circle().frame(width: 3, height: 3)
                Circle().frame(width: 3, height: 3)
            }
        }
        .foregroundStyle(color.opacity(0.8))
    }
}
