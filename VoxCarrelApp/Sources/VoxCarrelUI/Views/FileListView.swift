import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// I6: the book's files, each with its role, and what is wrong with any of them.
struct FileListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.controlActiveState) private var windowState
    let detail: BookDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Only those in sight are drawn: a book can have hundreds of parts.
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(detail.files) { file in
                    FileItem(file: file)
                }
            }
            if detail.showsMendAll {
                Button(detail.mendAllTitle) { Task { await model.mendAll() } }
                    .controlSize(.small)
                    .disabled(!model.canMend)
                    .help(MendText.mendAllHelp)
                    .accessibilityIdentifier("inspector.mendAll")
            }
            if let note = detail.mendNote(unlocked: model.mendsAudio) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(note == .locked ? "inspector.mendLocked" : "inspector.mendOutside")
                    if note == .locked {
                        Button(MendText.aboutTitle) { model.openAboutBookmend() }
                            .buttonStyle(.link)
                            .font(.caption)
                            .accessibilityIdentifier("inspector.mendLocked.about")
                    }
                }
            }
            if detail.showsRewriteTags {
                Button("Rewrite Tags") {
                    Task { await model.rewriteTags() }
                }
                .help("Try again to write this book's details into its files")
                .accessibilityIdentifier("inspector.rewriteTags")
            }
            if detail.showsRepairLength {
                Button("Repair") {
                    Task { await model.repairLengthHeaders() }
                }
                .help("Rewrite the length header of each file that states the wrong length. Undo puts the files back exactly.")
                .accessibilityIdentifier("inspector.repairLength")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A licence is put in or taken out in Settings, which tells nobody: it is looked at
        // when this window is used again.
        .onChange(of: windowState) { model.noteLicence() }
    }
}

private struct FileItem: View {
    @Environment(AppModel.self) private var model
    let file: FileRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(file.name)
                .foregroundStyle(
                    file.isMissing
                        ? (file.isKeptOutside ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red)) : AnyShapeStyle(.primary))
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .help(file.url.path)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.open(file: file) }
                .accessibilityIdentifier("inspector.file.\(file.id).name")

            HStack(spacing: 6) {
                role
                Spacer(minLength: 4)
                if file.isMissing {
                    Button("Locate…") {
                        Panels.locate(file, for: model)
                    }
                    .disabled(!model.canChangeFiles)
                    .help("Choose the file to use in place of the missing one")
                    .accessibilityIdentifier("inspector.file.\(file.id).locate")
                }
                Button {
                    model.open(file: file)
                } label: {
                    Label("Open", systemImage: "arrow.up.forward.app")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .disabled(file.isMissing)
                .help("Open this file")
                .accessibilityIdentifier("inspector.file.\(file.id).open")
                Button {
                    model.reveal(file: file)
                } label: {
                    Label("Reveal in Finder", systemImage: "magnifyingglass.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .disabled(file.isMissing)
                .help("Reveal in Finder")
                .accessibilityIdentifier("inspector.file.\(file.id).reveal")
            }
            .controlSize(.small)

            if let missing = file.missingText {
                Text(missing)
                    .font(.caption)
                    .foregroundStyle(file.isKeptOutside ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    .accessibilityIdentifier("inspector.file.\(file.id).missing")
            }
            if let problem = file.file.writeProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("inspector.file.\(file.id).writeProblem")
            }
            if let problem = file.lengthProblemText {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("inspector.file.\(file.id).lengthProblem")
            }
            ForEach(file.findingLines) { line in
                Label(line.text, systemImage: "stethoscope")
                    .font(.caption)
                    .foregroundStyle(.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("inspector.file.\(file.id).checkFinding.\(line.id)")
                if let note = line.note {
                    mendNote(note, id: "mendNote.\(line.fault.rawValue)")
                }
                if let button = line.button {
                    Button(button.title) { Task { await model.press(button, ofFile: file.id) } }
                        .controlSize(.small)
                        .disabled(!model.canMend)
                        .help(button.help)
                        .accessibilityIdentifier("inspector.file.\(file.id).mend.\(button.fault.rawValue)")
                }
            }
            if let filled = file.filledWithSilenceText {
                Label(filled, systemImage: "speaker.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("inspector.file.\(file.id).filledWithSilence")
            }
            if let away = file.mends.away {
                mendNote(away, id: "mendAway")
            }
            if file.canBeRepaired {
                Button(FileCheckText.repairTitle) { Task { await model.repairEbook(fileId: file.id) } }
                    .controlSize(.small)
                    .disabled(!model.canRepairEbooks)
                    .help(FileCheckText.repairHelp)
                    .accessibilityIdentifier("inspector.file.\(file.id).repair")
            }
            if let note = file.lengthUnmeasuredText {
                Label(note, systemImage: "questionmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("inspector.file.\(file.id).lengthUnmeasured")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func mendNote(_ text: String, id: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityIdentifier("inspector.file.\(file.id).\(id)")
    }

    /// A menu when the file may take more than one role; otherwise the role in words.
    @ViewBuilder private var role: some View {
        if file.allowedRoles.count > 1 {
            Picker(
                "Role",
                selection: Binding(
                    get: { file.file.role },
                    set: { role in
                        Task { await model.setRole(role, forFile: file.id) }
                    })
            ) {
                ForEach(file.allowedRoles, id: \.self) { role in
                    Text(role.title).tag(role)
                }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(!model.canChangeFiles)
            .help("What this file is to the book")
            .accessibilityIdentifier("inspector.file.\(file.id).role")
        } else {
            Text(file.file.role.title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("inspector.file.\(file.id).role")
        }
    }
}
