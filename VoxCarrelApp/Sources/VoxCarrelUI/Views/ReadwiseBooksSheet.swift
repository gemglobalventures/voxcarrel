import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// Bring In From Readwise Books: what would change, in counted lists, the books only the
/// owner can place, and Bring In. Everything said and done is the session's.
struct ReadwiseBooksSheet: View {
    @Environment(AppModel.self) private var model
    let session: ReadwiseBooksSession
    /// The book there that the owner is being asked about.
    @State private var asking: Asking?

    private struct Asking: Identifiable {
        var choice: ReadwiseBooksReport.Choice
        /// Whether it was left out before, which is then what is picked at first.
        var wasLeftOut: Bool
        var id: String { choice.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ReadwiseText.heading)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content
            buttons
        }
        .padding(20)
        // Escape leaves the sheet in every stage but the one that is bringing in.
        .onExitCommand { session.cancel() }
        .frame(width: 520)
        .sheet(item: $asking) { asking in
            WhichBookSheet(choice: asking.choice, wasLeftOut: asking.wasLeftOut) { bookId in
                Task { await session.choose(bookId, for: asking.choice.readwiseId) }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch session.stage {
        case .reading:
            progress(ReadwiseText.reading)
        case .working:
            progress(ReadwiseText.working)
        case .review(let report):
            Text(ReadwiseText.nothingToBringIn(report) ?? ReadwiseText.read(books: report.books, sessions: report.sessions))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("readwiseBooks.message")
            lists(report)
            if let notice = session.notice {
                Text(notice)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("readwiseBooks.notice")
            }
        case .done:
            Text(ReadingHistoryText.done)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("readwiseBooks.message")
        case .failed(let problem):
            if model.readwiseIsConnecting {
                progress(ReadwiseText.waiting)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(problem.title).fontWeight(.semibold)
                    Text(problem.message)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if problem.remedy == .signIn, let why = model.readwiseProblem, why != ReadwiseText.ended {
                        Label(why, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("readwiseBooks.problem")
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lists(_ report: ReadwiseBooksReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HistoryGroup(
                title: ReadingHistoryText.matchedTitle, lines: report.matched, id: "readwiseBooks.matched", startsOpen: true)
            if !report.toChoose.isEmpty {
                choices(ReadwiseText.chooseGroupTitle, report.toChoose, id: "choose", leftOut: false, startsOpen: true)
            }
            Text("\(ReadingHistoryText.nothingNewTitle): \(report.nothingNew)")
                .padding(.leading, 18)
                .accessibilityIdentifier("readwiseBooks.nothingNew")
            HistoryGroup(
                title: ReadingHistoryText.notInLibraryTitle, lines: report.notInLibrary, id: "readwiseBooks.notInLibrary",
                note: report.notInLibrary.isEmpty ? nil : ReadingHistoryText.notInLibraryNote)
            if !report.leftOut.isEmpty {
                HistoryGroup(title: ReadingHistoryText.leftOutTitle, lines: report.leftOut, id: "readwiseBooks.leftOut")
            }
            if !report.answeredOut.isEmpty {
                choices(ReadwiseText.answeredOutTitle, report.answeredOut, id: "answeredOut", leftOut: true, startsOpen: false)
            }
        }
    }

    private func choices(
        _ title: String, _ choices: [ReadwiseBooksReport.Choice], id: String, leftOut: Bool, startsOpen: Bool
    ) -> some View {
        OpenableGroup(startsOpen: startsOpen) {
            ForEach(choices) { choice in
                HStack(alignment: .center, spacing: 8) {
                    HistoryLine(title: choice.title, authors: choice.authors, note: choice.note)
                    Button(ReadwiseText.chooseTitle) { asking = Asking(choice: choice, wasLeftOut: leftOut) }
                        .disabled(session.isReworking || choice.candidates.isEmpty)
                        .accessibilityLabel("Choose a book for \(choice.title)")
                        .accessibilityIdentifier("readwiseBooks.choose.\(choice.readwiseId)")
                }
            }
        } label: {
            Text("\(title): \(choices.count)")
        }
        .accessibilityIdentifier("readwiseBooks.\(id)")
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            switch session.stage {
            case .working:
                EmptyView()
            case .reading:
                cancel
            case .review(let report) where !report.changesNothing:
                cancel
                Button(ReadingHistoryText.bringInTitle) { Task { await session.confirm() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.canBringIn)
                    .accessibilityIdentifier("readwiseBooks.bringIn")
            case .review, .done:
                done
            case .failed(let problem):
                if model.readwiseIsConnecting {
                    Button(ReadwiseText.cancelTitle) { model.cancelReadwiseConnect() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("readwiseBooks.cancelSignIn")
                } else if let remedy = problem.remedy, let title = problem.remedyTitle {
                    cancel
                    Button(title) { help(remedy) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("readwiseBooks.remedy")
                } else {
                    done
                }
            }
        }
    }

    private var cancel: some View {
        Button(ReadingHistoryText.cancelTitle) { session.cancel() }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("readwiseBooks.cancel")
    }

    private var done: some View {
        Button(ReadingHistoryText.doneTitle) { session.cancel() }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("readwiseBooks.done")
    }

    private func help(_ remedy: ReadwiseBooksProblem.Remedy) {
        switch remedy {
        case .signIn: Task { await session.signIn() }
        case .tryAgain: session.retry()
        case .openBooks:
            model.openReadwiseBooksPage()
            session.cancel()
        }
    }
}

/// Which book here a book there is: one of those it fits, or none of them.
private struct WhichBookSheet: View {
    @Environment(\.dismiss) private var dismiss
    let choice: ReadwiseBooksReport.Choice
    let use: (Int64?) -> Void
    /// The book picked; nil leaves it out.
    @State private var picked: Int64?

    init(choice: ReadwiseBooksReport.Choice, wasLeftOut: Bool, use: @escaping (Int64?) -> Void) {
        self.choice = choice
        self.use = use
        _picked = State(initialValue: wasLeftOut ? nil : choice.candidates.first?.bookId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ReadwiseText.whichBook(choice.title))
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Picker(ReadwiseText.whichBook(choice.title), selection: $picked) {
                ForEach(choice.candidates) { candidate in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(candidate.title)
                        Text([candidate.authors.joined(separator: ", "), candidate.form].filter { !$0.isEmpty }.joined(separator: ". "))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .tag(Int64?.some(candidate.bookId))
                }
                Text(choice.candidates.count == 2 ? ReadwiseText.neither : ReadwiseText.none).tag(Int64?.none)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("readwiseBooks.which")
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(ReadingHistoryText.cancelTitle) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(picked == nil ? ReadwiseText.leaveOutTitle : ReadwiseText.useBookTitle) {
                    use(picked)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("readwiseBooks.use")
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
