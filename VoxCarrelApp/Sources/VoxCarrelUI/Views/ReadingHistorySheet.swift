import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// Bring In Reading History: what would change, in counted lines that each open their
/// list, and Bring In. Everything said and done is the session's; this only draws.
struct ReadingHistorySheet: View {
    @Environment(AppModel.self) private var model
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
                if let line = ReadingHistoryText.nothingToBringIn(report) {
                    Text(line)
                        .accessibilityIdentifier("readingHistory.message")
                }
                if model.patrons.count > 1 { personPicker }
                if ReadingHistoryText.showsGroups(report) {
                    lists(report)
                }
                if let notice = session.notice {
                    Text(notice)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("readingHistory.notice")
                }
            case .done:
                Text(ReadingHistoryText.done)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("readingHistory.message")
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if case .review(let report) = session.stage, !report.changesNothing {
                    Button(ReadingHistoryText.cancelTitle) { session.cancel() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("readingHistory.cancel")
                    Button(ReadingHistoryText.bringInTitle) { Task { await session.confirm() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!session.canBringIn)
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

    private var matchedTitle: String {
        guard let id = session.patronId, let name = model.patronNames[id] else { return ReadingHistoryText.matchedTitle }
        return ReadingHistoryText.matchedTitle(for: name)
    }

    /// Whose readings these are: the owner first.
    private var personPicker: some View {
        Picker(
            ReadingHistoryText.personPicker,
            selection: Binding(get: { session.patronId }, set: { id in Task { await session.choose(patron: id) } })
        ) {
            ForEach(model.patrons) { patron in
                Text(patron.name).tag(patron.idUnlessOwner)
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .accessibilityIdentifier("readingHistory.person")
    }

    private func lists(_ report: ReadingHistoryReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HistoryGroup(title: matchedTitle, lines: report.matched, id: "readingHistory.matched")
            Text("\(ReadingHistoryText.nothingNewTitle): \(report.nothingNew)")
                .padding(.leading, 18)
                .accessibilityIdentifier("readingHistory.nothingNew")
            HistoryGroup(
                title: ReadingHistoryText.notInLibraryTitle, lines: report.notInLibrary, id: "readingHistory.notInLibrary",
                note: report.notInLibrary.isEmpty ? nil : ReadingHistoryText.notInLibraryNote)
            HistoryGroup(title: ReadingHistoryText.leftOutTitle, lines: report.notMatched + report.skipped, id: "readingHistory.leftOut")
        }
    }
}
