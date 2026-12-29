import SwiftUI
import VoxCarrelAppCore

// Import from Audiobookshelf: the sign-in, the server's books beside the library's, the
// import as it runs, and what it did. Everything said and every "can" is the session's.

/// The sheet, by the session's phase.
struct AudiobookshelfImportSheet: View {
    @Bindable var session: AudiobookshelfImportSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(AudiobookshelfImportText.title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("abs.import.heading")

            switch session.phase {
            case .signIn: signIn
            case .reading: working(AudiobookshelfImportText.connecting)
            case .review: review
            case .importing: working(session.progressText)
            case .done:
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(session.outcome.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("abs.import.outcome.\(index)")
                    }
                }
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if session.phase == .importing {
                    Button(AudiobookshelfImportText.stopTitle) { session.stop() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("abs.import.stop")
                } else {
                    Button(session.closeTitle) { session.cancel() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("abs.import.cancel")
                }
                if session.phase == .signIn {
                    Button(AudiobookshelfImportText.connectTitle) { session.connect() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!session.canConnect)
                        .accessibilityIdentifier("abs.import.connect")
                }
                if session.phase == .review {
                    Button(AudiobookshelfImportText.importTitle) { session.start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!session.canImport)
                        .accessibilityIdentifier("abs.import.start")
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled()
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("abs.import.working")
        }
    }

    // MARK: Signing in

    @ViewBuilder private var signIn: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(AudiobookshelfImportText.addressPrompt, text: $session.addressText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityIdentifier("abs.import.address")
            if session.usesKey {
                SecureField(AudiobookshelfImportText.keyPrompt, text: $session.apiKey)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("abs.import.key")
            } else {
                TextField(AudiobookshelfImportText.usernamePrompt, text: $session.username)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("abs.import.username")
                SecureField(AudiobookshelfImportText.passwordPrompt, text: $session.password)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("abs.import.password")
            }
            Toggle(AudiobookshelfImportText.usesKeyTitle, isOn: $session.usesKey)
                .accessibilityIdentifier("abs.import.usesKey")
            Text(AudiobookshelfImportText.signInNote)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem = session.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("abs.import.problem")
            }
        }
    }

    // MARK: The review

    @ViewBuilder private var review: some View {
        Text(session.summary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("abs.import.summary")
        List(session.rows) { row in
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .lineLimit(1)
                Text(row.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .opacity(row.isHad ? 0.6 : 1)
            .accessibilityElement(children: .combine)
        }
        .frame(height: 240)
        .accessibilityIdentifier("abs.import.list")
        Toggle(AudiobookshelfImportText.filesTitle, isOn: $session.fetchesFiles)
            .disabled(!session.canFetchFiles)
            .accessibilityIdentifier("abs.import.files")
        Text(session.downloadNote ?? AudiobookshelfImportText.filesNote)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
