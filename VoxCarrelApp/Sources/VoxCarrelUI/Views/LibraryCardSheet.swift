import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import VoxCarrelAppCore

/// Make a Library Card: the card as it will be saved, and beside it what can be changed
/// on it and the three ways out. Everything decided is the session's; this only draws.
struct LibraryCardSheet: View {
    @Bindable var session: LibraryCardSession
    /// The cover being chosen: the place it is to take, counted from 0.
    @State private var choosing: Int?

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            LibraryCardView(picture: session.preview, description: session.content.spoken)
                .frame(width: 560)
            controls
                .frame(width: 280)
        }
        .padding(20)
        .frame(width: 900)
        .task(id: session.content.coverBookIds) { await session.loadCovers() }
        .onExitCommand { session.close() }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(LibraryCardText.heading)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            picker
            if let note = session.thinYearNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("libraryCard.thinYear")
            }
            coverWells
            VStack(alignment: .leading, spacing: 4) {
                ForEach(session.boxKeys, id: \.self) { key in
                    tick(key.capitalized, key: key)
                }
                tick(LibraryCardText.titlesLabel, key: LibraryCardContent.titlesKey)
                if session.personName != nil, case .year = session.kind {
                    tick(LibraryCardText.nameLabel, key: LibraryCardContent.nameKey)
                }
            }
            Text(LibraryCardText.nothingSent)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button(LibraryCardText.copyTitle) { copy() }
                    .disabled(!session.coversReady)
                    .accessibilityIdentifier("libraryCard.copy")
                Button(LibraryCardText.saveTitle) { save() }
                    .disabled(!session.coversReady)
                    .accessibilityIdentifier("libraryCard.save")
                ShareLink(item: CardPicture(session: session, name: session.suggestedFileName), preview: SharePreview(session.suggestedFileName))
                    .labelStyle(.iconOnly)
                    .disabled(!session.coversReady)
                    .accessibilityIdentifier("libraryCard.share")
                Spacer(minLength: 0)
                Button(LibraryCardText.doneTitle) { session.close() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("libraryCard.done")
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var picker: some View {
        Picker(
            "Card",
            selection: Binding<Int?>(
                get: { if case .year(let year) = session.kind { year } else { nil } },
                set: { session.kind = $0.map { .year($0) } ?? .library })
        ) {
            ForEach(session.years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
            Text(LibraryCardText.myLibrary).tag(Int?.none)
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("libraryCard.kind")
    }

    // MARK: Covers

    private var coverWells: some View {
        let ids = session.content.coverBookIds
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Covers").font(.subheadline)
                Spacer(minLength: 0)
                if session.kind == .library {
                    Button(LibraryCardText.shuffleTitle) { session.shuffle() }
                        .controlSize(.small)
                        .accessibilityIdentifier("libraryCard.shuffle")
                }
            }
            HStack(spacing: 6) {
                ForEach(Array(ids.enumerated()), id: \.offset) { index, id in
                    well(index, image: session.covers[id]?.image, label: session.covers[id]?.title ?? "")
                }
                if ids.count < 5, !session.candidates.isEmpty {
                    well(ids.count, image: nil, label: "Add a cover")
                }
            }
        }
    }

    private func well(_ index: Int, image: CGImage?, label: String) -> some View {
        Button { choosing = index } label: {
            Group {
                if let image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(.quaternary).overlay(Image(systemName: "plus").foregroundStyle(.secondary))
                }
            }
            .frame(width: 44, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label.isEmpty ? "Cover \(index + 1)" : "Cover \(index + 1): \(label)")
        .accessibilityHint("Choose another book for this cover")
        .accessibilityIdentifier("libraryCard.cover\(index)")
        .popover(isPresented: Binding(get: { choosing == index }, set: { if !$0 && choosing == index { choosing = nil } })) {
            CoverChoice(candidates: session.candidates) { id in
                session.swapCover(at: index, to: id)
                choosing = nil
            }
        }
    }

    // MARK: Ticks

    private func tick(_ title: String, key: String) -> some View {
        Toggle(
            title,
            isOn: Binding(get: { session.shows(key) }, set: { session.set(key, shown: $0) })
        )
        .toggleStyle(.checkbox)
        .accessibilityIdentifier("libraryCard.tick.\(key)")
    }

    // MARK: Out

    private func copy() {
        guard let data = session.png() else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(data, forType: .png)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.identifier = NSUserInterfaceItemIdentifier("panel.libraryCard")
        panel.title = LibraryCardText.heading
        panel.message = LibraryCardText.savePanelMessage
        panel.nameFieldStringValue = session.suggestedFileName
        panel.allowedContentTypes = [.png]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.save(to: url)
    }
}

/// The books a cover can be taken from, found by typing part of a title or an author.
private struct CoverChoice: View {
    let candidates: [LibraryCardSession.Candidate]
    let choose: (Int64) -> Void
    @State private var search = ""

    /// A long list is not shown whole: the first of what matches.
    private var shown: [LibraryCardSession.Candidate] {
        let words = search.lowercased().split(separator: " ")
        let matching = words.isEmpty
            ? candidates
            : candidates.filter { candidate in
                words.allSatisfy { candidate.title.lowercased().contains($0) || candidate.author.lowercased().contains($0) }
            }
        return Array(matching.prefix(60))
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField("Search", text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("libraryCard.coverSearch")
            List(shown) { candidate in
                Button { choose(candidate.id) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(candidate.title).lineLimit(1)
                        if !candidate.author.isEmpty {
                            Text(candidate.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(width: 300, height: 260)
        }
        .padding(12)
    }
}

/// The card as a file for the system's share picker, drawn when it is wanted.
private struct CardPicture: Transferable {
    let session: LibraryCardSession
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { item in
            let url = await MainActor.run { item.session.shareFile(named: item.name) }
            guard let url else { throw CocoaError(.fileWriteUnknown) }
            return SentTransferredFile(url)
        }
    }
}
