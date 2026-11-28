import SwiftUI
import VoxCarrelAppCore

/// Keep in Step with Hardcover: what would change, book by book, and Apply. Everything
/// said and done is the session's; this only draws.
struct HardcoverSyncSheet: View {
    @Bindable var session: HardcoverSyncSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(session.heading)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            switch session.phase {
            case .reading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(HardcoverSyncText.reading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .applying:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(HardcoverSyncText.applying)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .review, .failed:
                if let message = session.message {
                    Text(message)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("hardcoverSync.message")
                }
                if let summary = session.summary {
                    Text(summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("hardcoverSync.summary")
                }
                if !session.entries.isEmpty {
                    List {
                        ForEach(session.entries) { entry in
                            HStack(alignment: .top, spacing: 10) {
                                Toggle(
                                    entry.title,
                                    isOn: Binding(
                                        get: { entry.isIncluded },
                                        set: { session.setIncluded($0, for: entry.id) })
                                )
                                .labelsHidden()
                                .disabled(!entry.canInclude)
                                .accessibilityLabel(entry.title)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.title)
                                        .font(.body.weight(.medium))
                                        .lineLimit(2)
                                    ForEach(entry.lines, id: \.self) { line in
                                        Text(line)
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    if entry.isSearching {
                                        HStack(spacing: 6) {
                                            ProgressView().controlSize(.small)
                                            Text(HardcoverSyncText.searching).font(.callout)
                                        }
                                    } else if let candidates = entry.candidates {
                                        ForEach(candidates, id: \.bookId) { found in
                                            Button(HardcoverSyncText.choice(found)) { session.choose(found.bookId, for: entry.id) }
                                                .buttonStyle(.link)
                                                .accessibilityIdentifier("hardcoverSync.choice.\(found.bookId)")
                                        }
                                        Button(HardcoverSyncText.noneOfThese) { session.choose(nil, for: entry.id) }
                                            .controlSize(.small)
                                    } else if entry.canSearch, !entry.canInclude {
                                        Button(HardcoverSyncText.findTitle) { Task { await session.search(for: entry.id) } }
                                            .controlSize(.small)
                                            .accessibilityIdentifier("hardcoverSync.find.\(entry.id)")
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .frame(minHeight: 160, idealHeight: 320, maxHeight: 420)
                    .accessibilityIdentifier("hardcoverSync.list")
                }
                if session.unsearched.count > 1 {
                    Button(HardcoverSyncText.findAllTitle) { Task { await session.searchAll() } }
                        .controlSize(.small)
                        .accessibilityIdentifier("hardcoverSync.findAll")
                }
                if let footnote = session.footnote {
                    Text(footnote)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !session.entries.isEmpty {
                    Text(HardcoverSyncText.note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if session.entries.contains(where: \.canInclude), session.phase == .review {
                    Button(HardcoverSyncText.cancelTitle) { session.close() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("hardcoverSync.cancel")
                    Button(HardcoverSyncText.applyTitle) { Task { await session.apply() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!session.canApply)
                        .accessibilityIdentifier("hardcoverSync.apply")
                } else {
                    Button(HardcoverSyncText.closeTitle) { session.close() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(session.phase == .applying)
                        .accessibilityIdentifier("hardcoverSync.close")
                }
            }
        }
        .padding(20)
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled()
    }
}
