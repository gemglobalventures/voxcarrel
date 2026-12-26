import Foundation

extension BookKind {
    /// The kind of a book by the files being filed, as they are named.
    init(of files: [LibraryService.FilingSource]) {
        self.init(files: files.map { ($0.role, FileFormat(url: $0.url)) })
    }
}

extension BookKind {
    init(of files: [LibraryService.WorkingFile]) {
        self.init(files: files.map { ($0.role, $0.format) })
    }
}

extension LibraryService {
    /// A book's folder relative to the library, before the folders that exist are
    /// looked at: a comic's by its series, any other book's by the pattern.
    static func relativeFolder(
        for metadata: BookMetadata, kind: BookKind, pattern: FolderPattern, titleSuffix: String? = nil
    ) -> String? {
        switch kind {
        // What this version does not know how to file is left where it is.
        case .notKnown: nil
        case .comic: PathBuilder.comicFolder(metadata: metadata)
        case .audiobook, .ebook:
            PathBuilder.bookFolder(
                values: FolderPatternValues(metadata: metadata, kind: kind, titleSuffix: titleSuffix), pattern: pattern)
        }
    }

    /// What a book of this kind lacks that its folder needs, in pattern order: for a
    /// comic, only ever a title.
    static func missingTokens(for metadata: BookMetadata, kind: BookKind, pattern: FolderPattern) -> [FolderToken] {
        if kind == .notKnown { return [] }
        if kind == .comic { return PathBuilder.comicFolder(metadata: metadata) == nil ? [.title] : [] }
        return pattern.missingTokens(for: FolderPatternValues(metadata: metadata, kind: kind))
    }

    /// One file to be filed: where it is now, and what it is to its book.
    struct FilingSource {
        var url: URL
        var role: FileRole
        /// For an extra: the name to file it under instead of the name it has now.
        var extraName: String? = nil
    }

    /// Where a book's files belong, and the moves needed to get them there.
    struct FilingPlan {
        /// The book's folder, in the capitalisation it has (or will have) on disk.
        var folder: URL
        /// One per file, in order: where the file is once the moves are made.
        var locations: [URL]
        /// Only the moves that are needed, each with the index of its file.
        var moves: [(index: Int, move: PlannedMove)]
    }

    /// The one place destinations are planned, for importing, adding to a book, saving
    /// and changing a role alike.
    ///
    /// Names come from `PathBuilder.fileNames` over the whole list; each destination uses
    /// the capitalisation of folders that already exist; and a file whose destination
    /// differs from where it is in nothing but capitalisation is not moved (the
    /// capitalisation decision): it stays exactly where and as it is spelled. A destination
    /// that is where another of the files is now, but for capitalisation, is given that
    /// file's spelling: the files then take each other's places, whatever the volume
    /// makes of the two spellings.
    /// - Parameter taken: For a folder that books share: the names in it that are other
    ///   books' files, none of which is given to a file of this one.
    func filingPlan(for files: [FilingSource], title: String, folder: URL, taken: Set<String> = []) -> FilingPlan {
        let names = PathBuilder.fileNames(
            title: title,
            files: files.map { file in
                let named = file.role == .extra
                    ? file.extraName.map { file.url.deletingLastPathComponent().appendingPathComponent($0) }
                    : nil
                return CandidateFile(url: named ?? file.url, role: file.role)
            }, taken: taken)
        var plan = FilingPlan(folder: folder, locations: [], moves: [])
        func key(_ url: URL) -> String { url.path.precomposedStringWithCanonicalMapping.lowercased() }
        let places = files.map { LibraryLayout.canonical($0.url) }
        let now = Dictionary(zip(places.map(key), files.map(\.url)), uniquingKeysWith: { first, _ in first })
        for (index, (file, name)) in zip(files, names).enumerated() {
            var destination = layout.adoptingExistingCapitalisation(folder.appendingPathComponent(name))
            let place = LibraryLayout.canonical(destination)
            if LibraryLayout.samePathIgnoringCase(places[index], place) {
                plan.locations.append(file.url)
            } else {
                // Unless one of them is there under this very name.
                if let other = now[key(place)], !places.contains(place) { destination = other }
                plan.locations.append(destination)
                plan.moves.append((index, PlannedMove(from: file.url, to: destination)))
            }
        }
        return plan
    }

    /// The one place a book's folder is decided: where `pattern` files a book with this
    /// metadata, in the capitalisation of the folders that already exist. Nil when the
    /// book lacks something the pattern needs (under the standard pattern, a usable
    /// title or first author).
    /// A comic is filed by its series whatever the pattern: in its series' folder,
    /// which it shares with the other issues.
    /// - Parameters:
    ///   - kind: What kind of book it is once the operation asking is done: what
    ///     `{Kind}` goes by, and whether it is filed as a comic.
    ///   - names: For a caller that asks about many books while nothing on disk
    ///     changes: what the folders hold is then looked up once.
    func bookFolder(
        for metadata: BookMetadata, kind: BookKind, pattern: FolderPattern, names: FolderNames? = nil,
        titleSuffix: String? = nil
    ) -> URL? {
        guard let relative = Self.relativeFolder(for: metadata, kind: kind, pattern: pattern, titleSuffix: titleSuffix),
              !isNeededByTheLibrary(relative)
        else { return nil }
        // The folder is the last component of nothing that is moved, so it is adopted
        // as the parent of a stand-in file name.
        return layout.adoptingExistingCapitalisation(
            layout.root.appendingPathComponent(relative, isDirectory: true).appendingPathComponent("x"),
            remembering: names
        ).deletingLastPathComponent()
    }

    /// As `filingPlan(for:title:folder:)`, in the folder `pattern` files a book with
    /// this metadata and these files in (`files` is the whole book as it will be, so it
    /// says whether the book has audio). Nil when the book cannot be filed.
    func filingPlan(
        for files: [FilingSource], metadata: BookMetadata, pattern: FolderPattern, titleSuffix: String? = nil
    ) -> FilingPlan? {
        let kind = BookKind(of: files)
        guard let folder = bookFolder(for: metadata, kind: kind, pattern: pattern, titleSuffix: titleSuffix)
        else { return nil }
        return filingPlan(for: files, metadata: metadata, kind: kind, folder: folder)
    }

    /// As `filingPlan(for:title:folder:)`, with the files named as the book's kind names
    /// them: a book's for its title; a comic's for its series and number, and never by a
    /// name that another comic's file in the folder has.
    func filingPlan(for files: [FilingSource], metadata: BookMetadata, kind: BookKind, folder: URL) -> FilingPlan {
        guard kind == .comic else { return filingPlan(for: files, title: metadata.title, folder: folder) }
        let own = Set(files.map { $0.url.standardizedFileURL.path.lowercased() })
        let there = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let taken = there.filter { !own.contains($0.standardizedFileURL.path.lowercased()) }.map(\.lastPathComponent)
        return filingPlan(
            for: files, title: PathBuilder.comicFileStem(metadata: metadata), folder: folder, taken: Set(taken))
    }

    // MARK: Names the library needs for itself

    /// Why a book with a file of a format this version does not know is left where it is.
    public static let notKnownReason =
        "It has a file of a kind this version of VoxCarrel does not know, so it is left where it is. A newer version will know it."

    /// Why a book cannot be filed in a folder whose first name is one the library needs.
    public static let ownFilesReason = "Its folder would have the same name as the library's own files."

    /// Whether the first folder of `relative` (a book's folder, relative to the
    /// library) has a name the library needs for itself: the catalogue file, one of
    /// the files the database keeps beside it, or the hidden folder. Names are
    /// compared as the library's volume compares them. A book is never filed there:
    /// a folder of that name would stop the catalogue being written.
    func isNeededByTheLibrary(_ relative: String) -> Bool {
        guard let first = (relative as NSString).pathComponents.first else { return false }
        let naming = volumeNaming
        let catalogue = LibraryStore.databaseFileName
        let needed = [catalogue, catalogue + "-journal", catalogue + "-wal", catalogue + "-shm",
                      layout.hiddenFolder.lastPathComponent]
        return needed.map(naming.key).contains(naming.key(first))
    }

    /// Why a book with these details cannot be filed under `pattern`, as a sentence:
    /// what the pattern needs and the book lacks, or that its folder would have one of
    /// the library's own names. Nil when it can be filed.
    func unfiledReason(for metadata: BookMetadata, kind: BookKind, pattern: FolderPattern) -> String? {
        if kind == .notKnown { return Self.notKnownReason }
        let values = FolderPatternValues(metadata: metadata, kind: kind)
        if kind == .comic {
            guard let relative = PathBuilder.comicFolder(metadata: metadata) else {
                return FolderPattern.unfiledReason(missing: [.title])
            }
            return isNeededByTheLibrary(relative) ? Self.ownFilesReason : nil
        }
        guard let relative = PathBuilder.bookFolder(values: values, pattern: pattern) else {
            return pattern.unfiledReason(for: values) ?? FolderPattern.unfiledReason(missing: [])
        }
        return isNeededByTheLibrary(relative) ? Self.ownFilesReason : nil
    }

    // MARK: Whose folder is whose

    /// Which book has which folder, with names compared as the library's volume
    /// compares them.
    struct FolderOwners {
        private var owners: [[String]: Set<Int64>] = [:]
        private var folders: [Int64: [String]] = [:]
        /// The books that are comics: the only books that may share a folder.
        private var comics = Set<Int64>()

        /// The book's folder, as a key; nil when it has none inside the library.
        func folder(of bookId: Int64) -> [String]? { folders[bookId] }

        func isUsed(_ folder: [String], byOtherThan bookId: Int64?) -> Bool {
            owners[folder]?.contains { $0 != bookId } ?? false
        }

        /// The books that have `folder`, other than `bookId`, lowest id first.
        func users(of folder: [String], otherThan bookId: Int64?) -> [Int64] {
            (owners[folder] ?? []).filter { $0 != bookId }.sorted()
        }

        func isComic(_ bookId: Int64) -> Bool { comics.contains(bookId) }

        /// Whether every book that has `folder`, other than `bookId`, is a comic.
        func holdsOnlyComics(_ folder: [String], otherThan bookId: Int64?) -> Bool {
            (owners[folder] ?? []).allSatisfy { $0 == bookId || comics.contains($0) }
        }

        /// Records that the book's folder is now `folder` (nil for none).
        /// - Parameter kind: What kind of book it is, for a book new to the list or one
        ///   whose kind has changed; nil leaves what is known of it.
        mutating func set(_ folder: [String]?, for bookId: Int64, kind: BookKind? = nil) {
            if let kind {
                if kind == .comic { comics.insert(bookId) } else { comics.remove(bookId) }
            }
            if let old = folders.removeValue(forKey: bookId) {
                owners[old]?.remove(bookId)
                if owners[old]?.isEmpty == true { owners[old] = nil }
            }
            guard let folder else { return }
            folders[bookId] = folder
            owners[folder, default: []].insert(bookId)
        }
    }

    /// A folder inside the library in the form folders are compared in; nil for one
    /// that is not inside it.
    func folderKey(_ folder: URL) -> [String]? {
        layout.relativeComponents(of: folder).map(volumeNaming.key)
    }

    /// `folderKey` of a folder as the catalogue stores it. A path inside the library is
    /// stored relative to it, in the components `folderKey` would find, and is keyed
    /// from them directly: building and taking apart a URL for each of thousands of
    /// books made reading the folders slow. Anything else is keyed as `folderKey` does.
    func storedFolderKey(_ path: String) -> [String]? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !path.hasPrefix("/"), !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return folderKey(store.url(forFolder: path))
        }
        return volumeNaming.key(parts)
    }

    /// Every book's folder, as the catalogue has them now.
    func folderOwners() throws -> FolderOwners {
        var owners = FolderOwners()
        let comics = try store.comicBookIds()
        for (bookId, path) in try store.bookFolders() {
            owners.set(storedFolderKey(path), for: bookId, kind: comics.contains(bookId) ? .comic : .ebook)
        }
        return owners
    }

    /// The folders of the books whose folder could be `key`, and of `bookId`: as
    /// `folderOwners()` for a question about that one folder, without working out the
    /// key of every other book's folder. A folder of the library whose last name does
    /// not match `key`'s, however spelled, cannot be it; one outside the library is
    /// always looked at, as its key is that of where it leads.
    func folderOwners(near key: [String], including bookId: Int64?) throws -> FolderOwners {
        try folderOwners(nearAny: [key], including: bookId.map { [$0] } ?? [])
    }

    /// As `folderOwners(near:including:)`, for several folders at once.
    func folderOwners(nearAny keys: [[String]], including bookIds: Set<Int64>) throws -> FolderOwners {
        func loose(_ name: Substring) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }
        var lasts: Set<String> = []
        for key in keys {
            guard let last = key.last else { return try folderOwners() }
            lasts.insert(loose(Substring(last)))
        }
        var owners = FolderOwners()
        let comics = try store.comicBookIds()
        for (id, path) in try store.bookFolders() {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            // A path that goes round about is keyed by where it leads: always looked at.
            let roundAbout = parts.contains { $0.isEmpty || $0 == "." || $0 == ".." }
            guard bookIds.contains(id) || path.hasPrefix("/") || roundAbout || parts.last.map(loose).map(lasts.contains) == true
            else { continue }
            owners.set(storedFolderKey(path), for: id, kind: comics.contains(id) ? .comic : .ebook)
        }
        return owners
    }

    /// The folders of `books` and of the other books whose folder could be one of
    /// theirs: as `folderOwners()` for questions about those folders alone.
    func folderOwners(ofFoldersOf books: [Book]) throws -> FolderOwners {
        let keys = books.compactMap { book in book.folderPath.flatMap { storedFolderKey($0) } }
        return try folderOwners(nearAny: keys, including: Set(books.compactMap(\.id)))
    }

    /// FP41: whether filing the book in `folder` would put it in another book's
    /// folder. A book is never filed there: it stays where it is and is flagged. A book
    /// that is in the folder already is not being filed into it.
    ///
    /// Comics are the exception: the issues of a series are filed together, so a comic
    /// may be filed into a folder whose every other book is a comic. A comic is still
    /// kept out of a book's folder, and a book out of a folder that comics have.
    /// - Parameter kind: What kind of book is being filed.
    /// - Parameter owners: Read from the catalogue when first needed. An operation that
    ///   moves books keeps it up to date (`FolderOwners.set`) as it goes.
    func isAnotherBooksFolder(
        _ folder: URL, for bookId: Int64?, kind: BookKind, owners: inout FolderOwners?
    ) -> Bool {
        guard let key = folderKey(folder) else { return false }
        if owners == nil { owners = try? folderOwners() }
        guard let owners else { return false }
        if kind == .comic, owners.holdsOnlyComics(key, otherThan: bookId) { return false }
        if let bookId, owners.folder(of: bookId) == key { return false }
        return owners.isUsed(key, byOtherThan: bookId)
    }

    /// A path in the form used to compare locations ignoring capitalisation and however
    /// the path is spelled.
    static func comparablePath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    }
}
