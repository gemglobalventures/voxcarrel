import SwiftUI
import VoxCarrelAppCore

/// Report a Problem: on the project's list of issues, or by email for someone with no
/// account there or with something private to say.
struct ProblemReportSheet: View {
    @Environment(AppModel.self) private var model
    let draft: ProblemReportDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ProblemReport.heading)
                .font(.headline)
                .accessibilityIdentifier("problemReport.heading")
            Text(ProblemReport.explanation)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Toggle(
                    ProblemReport.attachTitle,
                    isOn: Binding(get: { draft.attachesDiagnostics }, set: { model.setProblemReportAttaches($0) })
                )
                .accessibilityIdentifier("problemReport.attach")
                Text(ProblemReport.attachNote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
            }

            HStack {
                Button("Cancel", role: .cancel) { model.cancelProblemReport() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("problemReport.cancel")
                Spacer()
                if draft.isWorking {
                    ProgressView()
                        .controlSize(.small)
                }
                Button(ProblemReport.gitHubTitle) { model.reportOnGitHub() }
                    .accessibilityIdentifier("problemReport.gitHub")
                Button(ProblemReport.emailTitle) { Task { await model.reportByEmail() } }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("problemReport.email")
            }
            .disabled(draft.isWorking)
        }
        .padding(20)
        .frame(width: 480)
        .interactiveDismissDisabled()
    }
}
