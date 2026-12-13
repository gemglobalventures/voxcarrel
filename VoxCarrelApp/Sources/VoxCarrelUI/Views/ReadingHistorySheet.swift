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
                Text(patron.name).tag(patron.isOwner ? nil : Optional(patron.id))
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .accessibilityIdentifier("readingHistory.person")
    }

    private func lists(_ report: ReadingHistoryReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            group(matchedTitle, report.matched, id: "matched")
            Text("\(ReadingHistoryText.nothingNewTitle): \(report.nothingNew)")
                .padding(.leading, 18)
                .accessibilityIdentifier("readingHistory.nothingNew")
            group(
                ReadingHistoryText.notInLibraryTitle, report.notInLibrary, id: "notInLibrary",
                note: report.notInLibrary.isEmpty ? nil : ReadingHistoryText.notInLibraryNote)
            group(ReadingHistoryText.leftOutTitle, report.notMatched + report.skipped, id: "leftOut")
        }
    }

    /// One counted line, opening the books it counts; with a note under it, when given.
    private func group(
        _ title: String, _ lines: [ReadingHistoryReport.Line], id: String, note: String? = nil
    ) -> some View {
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
        .accessibilityIdentifier("readingHistory.\(id)")
    }
}
