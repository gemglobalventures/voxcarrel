import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// Bring In Reading History: what would change, in five counted lines that each open
/// their list, and Bring In. Everything said and done is the session's; this only draws.
struct ReadingHistorySheet: View {
    @Bindable var session: ReadingHistorySession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ReadingHistoryText.heading)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            switch session.stage {
            case .reading:
                progress(ReadingHistoryText.reading)
            case .working:
                progress(ReadingHistoryText.working)
            case .failed(let message):
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("readingHistory.message")
            case .review(let report):
                if report.changesNothing {
                    Text(ReadingHistoryText.nothingToDo)
                        .accessibilityIdentifier("readingHistory.message")
                } else {
                    lists(report)
                }
                if let notice = session.notice {
                    Text(notice)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("readingHistory.notice")
                }
            case .done(let report):
                Text(ReadingHistoryText.done(report))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("readingHistory.message")
                if !session.coverBooks.isEmpty {
                    FindCoversBar(session: session.findCovers) { Task { await session.findCoversOfAddedBooks() } }
                }
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if case .review(let report) = session.stage, !report.changesNothing {
                    Button(ReadingHistoryText.cancelTitle) { session.cancel() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("readingHistory.cancel")
                    Button(ReadingHistoryText.bringInTitle) { Task { await session.confirm() } }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("readingHistory.bringIn")
                } else if session.stage == .reading {
                    Button(ReadingHistoryText.cancelTitle) { session.cancel() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("readingHistory.cancel")
                } else if session.stage == .working {
                    EmptyView()
                } else {
                    Button(ReadingHistoryText.doneTitle) { session.cancel() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("readingHistory.done")
                }
            }
        }
        .padding(20)
        // Escape leaves the sheet in every stage but the one that is bringing in.
        .onExitCommand { session.cancel() }
        .frame(width: 520)
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lists(_ report: ReadingHistoryReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            group(ReadingHistoryText.matchedTitle, report.matched, id: "matched")
            group(ReadingHistoryText.readNotOwnedTitle, report.newRead, id: "readNotOwned")
            group(ReadingHistoryText.wishListTitle, report.newWished, id: "wishList")
            Text("\(ReadingHistoryText.nothingNewTitle): \(report.nothingNew)")
                .padding(.leading, 18)
                .accessibilityIdentifier("readingHistory.nothingNew")
            group(ReadingHistoryText.leftOutTitle, report.notMatched + report.skipped, id: "leftOut")
        }
    }

    /// One counted line, opening the books it counts.
    private func group(_ title: String, _ lines: [ReadingHistoryReport.Line], id: String) -> some View {
        DisclosureGroup {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line.authors.isEmpty ? line.title : "\(line.title) · \(line.authors.joined(separator: ", "))")
                            if !line.note.isEmpty {
                                Text(line.note).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 160)
        } label: {
            Text("\(title): \(lines.count)")
        }
        .disabled(lines.isEmpty)
        .accessibilityIdentifier("readingHistory.\(id)")
    }
}

/// The button that looks covers up, with what it sends beside it; while it runs, how far
/// it has got and Stop; afterwards, what it found. Nothing is asked until the button is clicked.
struct FindCoversBar: View {
    let session: FindCoversSession?
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let session, session.phase != .ready {
                HStack(spacing: 8) {
                    if session.phase == .running { ProgressView().controlSize(.small) }
                    Text(session.text ?? "")
                        .accessibilityIdentifier("findCovers.progress")
                    if session.phase == .running {
                        Spacer(minLength: 8)
                        Button(FindCoversText.stopTitle) { session.stop() }
                            .disabled(!session.canStop)
                            .accessibilityIdentifier("findCovers.stop")
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Button(FindCoversText.buttonTitle, action: start)
                        .accessibilityIdentifier("findCovers.start")
                    Text(FindCoversText.beside)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("findCovers.beside")
                }
            }
        }
    }
}
