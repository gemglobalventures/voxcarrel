import SwiftUI
import VoxCarrelAppCore

/// The command palette: a field, and under it what answers the words typed.
struct PaletteSheet: View {
    @Environment(AppModel.self) private var model
    let session: PaletteSession
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var session = session
        let results = session.results

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(PaletteText.prompt, text: $session.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .onSubmit { choose(session.markedItem) }
                    .onKeyPress(.downArrow) {
                        session.move(1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        session.move(-1)
                        return .handled
                    }
                    .accessibilityIdentifier("palette.field")
            }
            .padding(14)

            Divider()

            if results.isEmpty {
                Text(PaletteText.nothing)
                    .foregroundStyle(.secondary)
                    .padding(14)
                    // The same height as the list, so the sheet does not jump as the words change.
                    .frame(maxWidth: .infinity, minHeight: 360, alignment: .topLeading)
                    .accessibilityIdentifier("palette.nothing")
            } else {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(results) { item in
                                row(item, isMarked: item == session.markedItem)
                                    .id(item.id)
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: 360)
                    .onChange(of: session.marked) {
                        if let id = session.markedItem?.id { scroller.scrollTo(id) }
                    }
                }
            }
        }
        .frame(width: 540)
        .onAppear { fieldFocused = true }
        .onExitCommand { model.closePalette() }
    }

    private func row(_ item: PaletteItem, isMarked: Bool) -> some View {
        Button {
            choose(item)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol(of: item.kind))
                    .frame(width: 18)
                    .foregroundStyle(isMarked ? Color.white : Color.secondary)
                Text(item.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isMarked ? Color.white : Color.primary)
                Spacer(minLength: 8)
                Text(item.subtitle)
                    .font(.callout)
                    .lineLimit(1)
                    .foregroundStyle(isMarked ? Color.white.opacity(0.85) : Color.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isMarked ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("palette.item.\(item.id)")
    }

    private func symbol(of kind: PaletteItem.Kind) -> String {
        switch kind {
        case .command: "command"
        case .place: "sidebar.left"
        case .book: "book.closed"
        }
    }

    private func choose(_ item: PaletteItem?) {
        guard let item else { return }
        Task { await model.choose(item) }
    }
}
