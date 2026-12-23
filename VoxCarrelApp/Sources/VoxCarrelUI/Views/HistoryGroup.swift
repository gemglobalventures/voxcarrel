import SwiftUI
import VoxCarrelCore

/// One book of a reading history being brought in: its title and authors, and what is said of it.
struct HistoryLine: View {
    let title: String
    let authors: [String]
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(authors.isEmpty ? title : "\(title) · \(authors.joined(separator: ", "))")
            if !note.isEmpty {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One counted line, opening the books it counts; with a note under it, when given.
struct HistoryGroup: View {
    let title: String
    let lines: [ReadingHistoryReport.Line]
    let id: String
    var note: String?
    var startsOpen = false

    var body: some View {
        OpenableGroup(startsOpen: startsOpen && !lines.isEmpty) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HistoryLine(title: line.title, authors: line.authors, note: line.note)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(title): \(lines.count)")
                if let note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .disabled(lines.isEmpty)
        .accessibilityIdentifier(id)
    }
}

/// A line that opens a list which scrolls once it is long.
struct OpenableGroup<Content: View, Label: View>: View {
    @State private var isOpen: Bool
    private let content: Content
    private let label: Label

    init(startsOpen: Bool, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        _isOpen = State(initialValue: startsOpen)
        self.content = content()
        self.label = label()
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            ScrollView {
                // Only the rows in view are made: 1,000 books matched held the window for seven seconds.
                LazyVStack(alignment: .leading, spacing: 4) { content }
            }
            .frame(maxHeight: 160)
        } label: {
            label
        }
    }
}
