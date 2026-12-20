import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// V2: Library (with Up Next), Shelves, Browse, Genres and Collections.
struct SidebarView: View {
    @Environment(AppModel.self) private var model

    /// Which Browse fields are open. All closed at first.
    @State private var expanded: Set<BrowseField> = []
    @State private var nameText = ""
    @State private var isNamingNew = false
    @State private var renaming: BookCollection?
    @State private var deleting: BookCollection?

    /// One list of the Library section. Inbox and Up Next show no badge at zero; the
    /// rest always say how many.
    @ViewBuilder private func libraryRow(_ item: SidebarItem) -> some View {
        let row = Label(model.title(of: item), systemImage: item.symbol)
            .badge(libraryBadge(item))
            .tag(item)
            .accessibilityIdentifier("sidebar.\(String(describing: item))")
        if item == .notDownloaded {
            row.help("Books you own on Audible that have no audio files on this Mac yet")
        } else {
            row
        }
    }

    private func libraryBadge(_ item: SidebarItem) -> Text? {
        func some(_ count: Int) -> Text? { count > 0 ? Text("\(count)") : nil }
        return switch item {
        case .inbox: some(model.inboxCount)
        case .upNext: some(model.upNextCount)
        case .missingFromSeries: Text("\(model.missingFromSeriesCount)")
        case .highlights: Text("\(model.highlightedBookCount)")
        case .comics: Text("\(model.comicCount)")
        case .notDownloaded: Text("\(model.notDownloadedCount)")
        case .onKindle: Text("\(model.onKindleCount)")
        case .hidden: Text("\(model.hiddenBookCount)")
        case .statistics, .statisticsBooks: nil
        case .badges: Text(model.badgeCountText)
        default: Text("\(model.sidebar.counts[item] ?? 0)")
        }
    }

    var body: some View {
        List(selection: selection) {
            Section("Library") {
                // The lists that have something to show and that the owner has not
                // turned off in Settings, in the order the model gives.
                ForEach(model.libraryEntries, id: \.self) { item in
                    libraryRow(item)
                }
            }

            // What has been read, in figures, and Quill's badges.
            if !model.readingEntries.isEmpty {
                Section("Reading") {
                    ForEach(model.readingEntries, id: \.self) { item in
                        libraryRow(item)
                    }
                }
            }

            // The smart shelves, each with the number of books it holds now. The
            // header has the button that makes one.
            Section(isExpanded: sectionOpen(.shelves)) {
                ForEach(model.shelves) { shelf in
                    Label(shelf.name, systemImage: shelf.item.symbol)
                        .lineLimit(1)
                        .badge(Text("\(shelf.count)"))
                        .tag(shelf.item)
                        .contextMenu {
                            Button("Edit Shelf…") {
                                model.beginEditShelf(shelf.id)
                            }
                            .disabled(!model.canBeginShelf)
                            .accessibilityIdentifier("sidebar.shelf.edit")
                            Button("Delete Shelf…", role: .destructive) {
                                model.deleteShelf(shelf.id)
                            }
                            .disabled(!model.canDeleteShelf(shelf.id))
                            .accessibilityIdentifier("sidebar.shelf.delete")
                            Divider()
                            Button("New Smart Shelf…") {
                                model.beginNewShelf()
                            }
                            .disabled(!model.canBeginShelf)
                            .accessibilityIdentifier("sidebar.shelf.new")
                        }
                        .accessibilityIdentifier("sidebar.shelf.\(shelf.id)")
                }
            } header: {
                ShelvesHeader(model: model)
            }

            // What is untidy about the library: a line for each check that finds
            // something, with how many books it finds. Not shown for a tidy library.
            if model.showsTidy {
                Section("Tidy", isExpanded: tidyOpen) {
                    ForEach(model.sidebar.tidy) { line in
                        Label(line.check.sidebarTitle, systemImage: line.item.symbol)
                            .lineLimit(1)
                            // Nothing listed now, but books let off it that can be put back.
                            .badge(line.count > 0 ? Text("\(line.count)") : nil)
                            .tag(line.item)
                            .help(line.check.explanation)
                            .accessibilityIdentifier("sidebar.tidy.\(line.id)")
                    }
                }
            }

            Section("Browse") {
                ForEach(BrowseField.sidebarOrder, id: \.self) { field in
                    DisclosureGroup(isExpanded: isExpanded(field)) {
                        ForEach(model.sidebar.browse[field] ?? [], id: \.self) { value in
                            Text(value)
                                .lineLimit(1)
                                .tag(SidebarItem.browse(field, value))
                                .accessibilityIdentifier("sidebar.browse.\(field.rawValue).\(value)")
                        }
                    } label: {
                        Label(field.title, systemImage: field.symbol)
                    }
                    .accessibilityIdentifier("sidebar.browse.\(field.rawValue)")
                }
            }

            // G34–G36: the genres by group, each with its count, then the books that
            // have none. G13, G23, G29: the header has what is done with genres.
            Section(isExpanded: sectionOpen(.genres)) {
                ForEach(model.genreTree) { group in
                    DisclosureGroup(isExpanded: isOpen(group.group)) {
                        ForEach(group.genres) { genre in
                            Text(genre.name)
                                .lineLimit(1)
                                .badge(genre.count)
                                .tag(genre.item)
                                .accessibilityIdentifier("sidebar.genre.\(genre.name)")
                        }
                    } label: {
                        Label(group.title, systemImage: group.item.symbol)
                            .lineLimit(1)
                            .badge(group.count)
                            .tag(group.item)
                    }
                    .tag(group.item)
                    .accessibilityIdentifier("sidebar.genreGroup.\(group.group.rawValue)")
                }
                if model.showsNoGenre {
                    Label(model.title(of: .noGenre), systemImage: SidebarItem.noGenre.symbol)
                        .badge(model.noGenreCount)
                        .tag(SidebarItem.noGenre)
                        .contextMenu {
                            // G29
                            Button("Fill in Genres…") {
                                Task { await model.beginGenreFill() }
                            }
                            .disabled(!model.canFillInGenres)
                            .accessibilityIdentifier("sidebar.noGenre.fill")
                        }
                        .accessibilityIdentifier("sidebar.noGenre")
                }
            } header: {
                GenresHeader(model: model)
            }

            Section("Collections") {
                ForEach(model.sidebar.collections) { collection in
                    if let id = collection.id {
                        Label(collection.name, systemImage: SidebarItem.collection(id).symbol)
                            .lineLimit(1)
                            .tag(SidebarItem.collection(id))
                            .contextMenu {
                                Button("Rename…") {
                                    nameText = collection.name
                                    renaming = collection
                                }
                                .accessibilityIdentifier("sidebar.collection.rename")
                                Button("Delete…", role: .destructive) {
                                    deleting = collection
                                }
                                .accessibilityIdentifier("sidebar.collection.delete")
                            }
                            .accessibilityIdentifier("sidebar.collection.\(collection.name)")
                    }
                }
                Button {
                    nameText = ""
                    isNamingNew = true
                } label: {
                    Label("New Collection", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("sidebar.newCollection")
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("sidebar.list")
        .alert("New Collection", isPresented: $isNamingNew) {
            TextField("Name", text: $nameText)
                .accessibilityIdentifier("collection.new.name")
            Button("Create") {
                let name = nameText
                Task { await model.createCollection(name: name, adding: []) }
            }
            .accessibilityIdentifier("collection.new.create")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("collection.new.cancel")
        } message: {
            Text("Enter a name for the collection.")
        }
        .alert("Rename Collection", isPresented: isSet($renaming), presenting: renaming) { collection in
            TextField("Name", text: $nameText)
                .accessibilityIdentifier("collection.rename.name")
            Button("Rename") {
                let name = nameText
                if let id = collection.id {
                    Task { await model.renameCollection(id: id, to: name) }
                }
            }
            .accessibilityIdentifier("collection.rename.confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("collection.rename.cancel")
        } message: { collection in
            Text("Enter a new name for \"\(collection.name)\".")
        }
        .confirmationDialog(
            "Delete the collection \"\(deleting?.name ?? "")\"?",
            isPresented: isSet($deleting), presenting: deleting
        ) { collection in
            Button("Delete Collection", role: .destructive) {
                if let id = collection.id {
                    Task { await model.deleteCollection(id: id) }
                }
            }
            .accessibilityIdentifier("collection.delete.confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("collection.delete.cancel")
        } message: { _ in
            Text("The books in it stay in your library.")
        }
    }

    /// The list always has one item selected: clicking empty space changes nothing.
    private var selection: Binding<SidebarItem?> {
        Binding(
            // The books of a figure are still of the Statistics place.
            get: { model.sidebarSelection == .statisticsBooks ? .statistics : model.sidebarSelection },
            set: { item in
                if let item { model.sidebarSelection = item }
            })
    }

    /// G34: whether a group of genres is open, as the model remembers it.
    private func isOpen(_ group: GenreGroup) -> Binding<Bool> {
        let model = model
        return Binding(
            get: { model.isOpen(group: group) },
            set: { model.setOpen($0, group: group) })
    }

    /// Whether Shelves or Genres is open, as the model remembers it.
    private func sectionOpen(_ section: SidebarSection) -> Binding<Bool> {
        let model = model
        return Binding(get: { model.isSidebarSectionOpen(section) }, set: { model.setSidebarSection(section, open: $0) })
    }

    /// Whether the Tidy section is open, as the model remembers it.
    private var tidyOpen: Binding<Bool> {
        let model = model
        return Binding(get: { model.isTidyOpen }, set: { model.isTidyOpen = $0 })
    }

    private func isExpanded(_ field: BrowseField) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(field) },
            set: { open in
                if open { expanded.insert(field) } else { expanded.remove(field) }
            })
    }

    /// True while there is a collection being renamed or deleted; set false, it is forgotten.
    private func isSet(_ collection: Binding<BookCollection?>) -> Binding<Bool> {
        Binding(
            get: { collection.wrappedValue != nil },
            set: { shown in
                if !shown { collection.wrappedValue = nil }
            })
    }
}

/// The heading of the sidebar's shelves, with the button that makes a new one.
///
/// Handed the model: it is drawn by the list, and reads nothing from the environment.
private struct ShelvesHeader: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Text("Shelves")
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                model.beginNewShelf()
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .disabled(!model.canBeginShelf)
            .help("New Smart Shelf…")
            .accessibilityLabel("New Smart Shelf")
            .accessibilityIdentifier("sidebar.shelves.new")
        }
        // The list keeps room of its own, past the header's end, for the button that folds the section.
    }
}

/// The heading of the sidebar's genres. G13: "Update files…" with how many books have
/// files to update, while any has. G23, G29: a menu of what is done with genres.
///
/// Handed the model: it is drawn by the list, and reads nothing from the environment.
private struct GenresHeader: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Text("Genres")
                .lineLimit(1)
            Spacer(minLength: 4)
            if let offer = model.genreFilesOffer {
                Button {
                    Task { await model.beginGenreFilesUpdate() }
                } label: {
                    HStack(spacing: 4) {
                        Text(offer.title)
                            .lineLimit(1)
                        Text("\(offer.count)")
                            .monospacedDigit()
                            .padding(.horizontal, 5)
                            .background(.quaternary, in: Capsule())
                    }
                    .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(!model.canUpdateGenreFiles)
                .help(offer.help)
                .accessibilityIdentifier("sidebar.genres.updateFiles")
            }
            Menu {
                GenreCommandItems(model: model, updateTitle: "Update Files…", prefix: "sidebar.genres.menu")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Manage genres, update files and fill in genres")
            .accessibilityLabel("Genres")
            .accessibilityIdentifier("sidebar.genres.menu")
        }
        // The list keeps room of its own, past the header's end, for the button that folds the section.
    }
}

/// G14, G23, G29: the three commands about genres, for the Library menu and for the
/// menu in the sidebar's heading. Whether each applies is the model's to say.
struct GenreCommandItems: View {
    let model: AppModel
    /// What the command that updates files is called here.
    let updateTitle: String
    /// The start of each item's accessibility identifier.
    let prefix: String

    var body: some View {
        Button("Manage Genres…") {
            model.beginManageGenres()
        }
        .disabled(!model.canManageGenres)
        .accessibilityIdentifier("\(prefix).manageGenres")
        Button(updateTitle) {
            Task { await model.beginGenreFilesUpdate() }
        }
        .disabled(!model.canUpdateGenreFiles)
        .accessibilityIdentifier("\(prefix).updateFiles")
        Button("Fill in Genres…") {
            Task { await model.beginGenreFill() }
        }
        .disabled(!model.canFillInGenres)
        .accessibilityIdentifier("\(prefix).fillInGenres")
    }
}
