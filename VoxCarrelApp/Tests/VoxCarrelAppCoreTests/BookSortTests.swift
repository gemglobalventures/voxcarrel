import Foundation
import Testing
import VoxCarrelAppCore
import VoxCarrelCore

/// S1
@Suite struct BookSortTests {
    private func row(
        _ id: Int64, _ title: String, authors: [String] = ["Someone"], series: String? = nil,
        number: String? = nil, duration: Double? = nil, added: TimeInterval = 0,
        audio: Bool = true, ebook: Bool = false, status: ReadStatus = .unread
    ) -> BookRow {
        var metadata = BookMetadata(title: title, authors: authors)
        metadata.series = series
        metadata.seriesNumber = number
        metadata.durationSeconds = duration
        var book = Book(metadata: metadata, dateAdded: Date(timeIntervalSinceReferenceDate: added))
        book.id = id
        book.setReadStatus(status)
        return BookRow(
            id: id, book: book, hasAudio: audio, hasEbook: ebook,
            formats: (audio ? [.m4b] : []) + (ebook ? [.epub] : []), coverURL: nil, hasWriteProblem: false)
    }

    private func ids(_ sort: BookSort, _ rows: [BookRow]) -> [Int64] { sort.sorted(rows).map(\.id) }

    /// Plan 6, 9: the books of one series are shown in the order of the series while the
    /// sort is the one nobody chose (by title): numbers numerically, then numbers that
    /// are not numbers, then books with none; ties by title.
    @Test func oneSeriesIsShownInItsOwnOrderWhileSortedByTitle() {
        let rows = [
            row(1, "Zebra", series: "Saga", number: "1"), row(2, "Apple", series: "Saga", number: "10"),
            row(3, "Mango", series: "Saga", number: "2"), row(4, "Aardvark", series: "Saga"),
            row(5, "Kiwi", series: "Saga", number: "2.5"), row(6, "Lime", series: "Saga", number: "1-3"),
            row(7, "Fig", series: "Saga", number: "2"),
        ]
        let series = SidebarItem.browse(.series, "Saga")
        #expect(BookSort().sorted(rows, showing: series).map(\.id) == [1, 7, 3, 5, 2, 6, 4])
        // Backwards is the same order reversed, with the books that have no number still last.
        #expect(BookSort(key: .title, ascending: false).sorted(rows, showing: series).map(\.id) == [6, 2, 5, 3, 7, 1, 4])

        // Anywhere else, and under any key the user chose, the sort is what it says.
        #expect(BookSort().sorted(rows, showing: .allBooks).map(\.id) == BookSort().sorted(rows).map(\.id))
        #expect(BookSort().sorted(rows, showing: .browse(.authors, "Someone")).map(\.id) == [4, 2, 7, 5, 6, 3, 1])
        #expect(BookSort().sorted(rows, showing: nil).map(\.id) == [4, 2, 7, 5, 6, 3, 1])
        let byAuthor = BookSort(key: .author)
        #expect(byAuthor.sorted(rows, showing: series) == byAuthor.sorted(rows))
        let byLength = BookSort(key: .length, ascending: false)
        #expect(byLength.sorted(rows, showing: series) == byLength.sorted(rows))
    }

    @Test func defaultsToTitleAscending() {
        #expect(BookSort() == BookSort(key: .title, ascending: true))
    }

    /// S1: text ignores case, and numbers inside it are in natural order.
    @Test func titleIgnoresCaseAndUsesNaturalNumbers() {
        let rows = [row(1, "Book 10"), row(2, "book 2"), row(3, "apple"), row(4, "Banana")]
        #expect(ids(BookSort(key: .title), rows) == [3, 4, 2, 1])
        #expect(ids(BookSort(key: .title, ascending: false), rows) == [1, 2, 4, 3])
    }

    /// S1: every key breaks ties by title then id.
    @Test func equalTitlesAreOrderedById() {
        let rows = [row(3, "Same"), row(1, "same"), row(2, "SAME")]
        #expect(ids(BookSort(key: .title), rows) == [1, 2, 3])
        #expect(ids(BookSort(key: .title, ascending: false), rows) == [3, 2, 1])
    }

    /// S1: `author` uses the first author; books with none sort last, whichever way.
    /// The owner's own fields: numbers by size, days and text as text, no before yes,
    /// names by the first, a series by its name and number; books with no value last
    /// whichever way the order runs, and ties by title.
    @Test func aFieldOrdersBooksByTheirValuesForItAndPutsThoseWithNoneLast() {
        func with(_ id: Int64, _ title: String, _ value: CustomValue?) -> BookRow {
            var made = row(id, title)
            if let stored = value?.stored { made.book.customValues["7"] = stored }
            return made
        }
        func order(_ values: [CustomValue?], ascending: Bool = true) -> [Int64] {
            let rows = values.enumerated().map { with(Int64($0.offset + 1), "T\($0.offset + 1)", $0.element) }
            return ids(BookSort(fieldKey: "7", ascending: ascending), rows)
        }
        #expect(order([.number(10), nil, .number(2), .number(2)]) == [3, 4, 1, 2])
        #expect(order([.number(10), nil, .number(2), .number(2)], ascending: false) == [1, 4, 3, 2])
        #expect(order([.text("beta 10"), .text("Alpha"), .text("beta 9"), .text(" ")]) == [2, 3, 1, 4])
        #expect(order([.date("2026-03-14"), .date("2025-12-01"), nil]) == [2, 1, 3])
        #expect(order([.yesNo(true), .yesNo(false), nil]) == [2, 1, 3])
        #expect(order([.rating(7), .rating(10), .rating(0)]) == [1, 2, 3])
        #expect(order([.names(["Zed", "Abe"]), .names(["Abe"]), .names([])]) == [2, 1, 3])
        #expect(order([.series(name: "Saga", number: "10"), .series(name: "Saga", number: "2"), .series(name: "Akira", number: nil)]) == [3, 2, 1])
        // A field no book has a value for leaves them by title; another field's values are nothing to it.
        #expect(ids(BookSort(fieldKey: "8"), [with(1, "B", .number(1)), with(2, "A", .number(2))]) == [2, 1])
        // What the Sort By menu shows and sets.
        var sort = BookSort(key: .author)
        #expect(sort.choice == .key(.author))
        sort.choice = .field("7")
        #expect(sort.fieldKey == "7" && sort.choice == .field("7"))
        sort.choice = .key(.length)
        #expect(sort.fieldKey == nil && sort.key == .length)
    }

    @Test func authorUsesTheFirstAuthorAndPutsNoneLast() {
        let rows = [
            row(1, "A", authors: ["zadie", "Aaron"]),
            row(2, "B", authors: []),
            row(3, "C", authors: ["Aaron", "Zadie"]),
            row(4, "D", authors: ["  "]),
            row(5, "A2", authors: ["Zadie"]),
        ]
        #expect(ids(BookSort(key: .author), rows) == [3, 1, 5, 2, 4])
        #expect(ids(BookSort(key: .author, ascending: false), rows) == [5, 1, 3, 4, 2])
    }

    /// S1: series name, then number (numerically where it is one), no series last, ties by title.
    @Test func seriesSortsByNameThenNumber() {
        let rows = [
            row(1, "Ten", series: "Saga", number: "10"),
            row(2, "Two", series: "saga", number: "2"),
            row(3, "Half", series: "Saga", number: "2.5"),
            row(4, "Alone B"),
            row(5, "Other", series: "Alpha", number: "7"),
            row(6, "Alone A", series: ""),
            row(7, "Twin B", series: "Saga", number: "3"),
            row(8, "Twin A", series: "Saga", number: "3"),
        ]
        #expect(ids(BookSort(key: .series), rows) == [5, 2, 3, 8, 7, 1, 6, 4])
        // Descending: the books in a series are reversed; those with none stay last.
        #expect(ids(BookSort(key: .series, ascending: false), rows) == [1, 7, 8, 3, 2, 5, 4, 6])
    }

    /// S1: a number that is not one ("1-3") or is absent comes after the numbered books.
    @Test func seriesNumbersThatAreNotNumbersFollowTheNumbered() {
        let rows = [
            row(1, "Omnibus", series: "Saga", number: "1-3"),
            row(2, "Unnumbered", series: "Saga"),
            row(3, "Twelve", series: "Saga", number: "12"),
        ]
        #expect(ids(BookSort(key: .series), rows) == [3, 1, 2])
    }

    /// S1: audio-only, then audio and ebook, then ebook-only.
    @Test func formatsSortsAudioThenBothThenEbook() {
        let rows = [
            row(1, "E", audio: false, ebook: true),
            row(2, "B", audio: true, ebook: true),
            row(3, "A2", audio: true, ebook: false),
            row(4, "A1", audio: true, ebook: false),
            row(5, "Neither", audio: false, ebook: false),
        ]
        #expect(ids(BookSort(key: .formats), rows) == [4, 3, 2, 1, 5])
        // A book with neither (extras only) is a "last" group.
        #expect(ids(BookSort(key: .formats, ascending: false), rows) == [1, 2, 3, 4, 5])
    }

    /// R3 (plan 6): a book that is on Audible only sorts with the audiobooks, after
    /// those that have audio files.
    @Test func formatsPutsAudibleOnlyBooksAfterAudioFiles() {
        func audibleOnly(_ id: Int64, _ title: String) -> BookRow {
            var book = Book(metadata: BookMetadata(title: title, authors: ["Someone"]))
            book.id = id
            book.externalCopies = [ExternalCopy(kind: .audible, form: .audio)]
            return BookRow(
                id: id, book: book, hasAudio: true, hasEbook: false, formats: [], coverURL: nil,
                hasWriteProblem: false, hasFiles: false)
        }
        let rows = [
            row(1, "E", audio: false, ebook: true),
            audibleOnly(6, "A0"),
            row(2, "B", audio: true, ebook: true),
            row(3, "A2", audio: true, ebook: false),
            audibleOnly(7, "A00"),
            row(4, "A1", audio: true, ebook: false),
            row(5, "Neither", audio: false, ebook: false),
        ]
        #expect(ids(BookSort(key: .formats), rows) == [4, 3, 6, 7, 2, 1, 5])
        #expect(ids(BookSort(key: .formats, ascending: false), rows) == [1, 2, 7, 6, 3, 4, 5])
    }

    /// S1: `length` uses duration; books with none sort last.
    @Test func lengthPutsBooksWithNoDurationLast() {
        let rows = [
            row(1, "Long", duration: 9000), row(2, "None B"), row(3, "Short", duration: 60),
            row(4, "None A"), row(5, "Also short", duration: 60),
        ]
        #expect(ids(BookSort(key: .length), rows) == [5, 3, 1, 4, 2])
        #expect(ids(BookSort(key: .length, ascending: false), rows) == [1, 3, 5, 2, 4])
    }

    @Test func dateAddedSortsOldestFirstThenByTitle() {
        let rows = [row(1, "New", added: 300), row(2, "Old", added: 100), row(3, "Mid B", added: 200),
                    row(4, "Mid A", added: 200)]
        #expect(ids(BookSort(key: .dateAdded), rows) == [2, 4, 3, 1])
        #expect(ids(BookSort(key: .dateAdded, ascending: false), rows) == [1, 3, 4, 2])
    }

    /// S1: the order does not depend on the order the rows arrive in.
    @Test func orderIsStableWhateverTheInputOrder() {
        let rows = [
            row(1, "Same", authors: ["Ann"]), row(2, "Same", authors: ["ann"]),
            row(3, "Other", authors: []), row(4, "Other", authors: []),
        ]
        for key in BookSortKey.allCases {
            for ascending in [true, false] {
                let sort = BookSort(key: key, ascending: ascending)
                #expect(ids(sort, rows) == ids(sort, rows.reversed()), "\(key) \(ascending)")
            }
        }
    }

    /// S1, for the list's Status column: unread, in progress, finished; then by title.
    @Test func statusSortsUnreadThenInProgressThenFinished() {
        let rows = [
            row(1, "F", status: .finished), row(2, "U2", status: .unread), row(3, "P", status: .inProgress),
            row(4, "U1", status: .unread),
        ]
        #expect(ids(BookSort(key: .status), rows) == [4, 2, 3, 1])
        #expect(ids(BookSort(key: .status, ascending: false), rows) == [1, 3, 2, 4])
    }

    @Test func didNotFinishSortsBetweenInProgressAndFinished() {
        let rows = [
            row(1, "F", status: .finished), row(2, "D", status: .didNotFinish), row(3, "P", status: .inProgress),
            row(4, "U", status: .unread),
        ]
        #expect(ids(BookSort(key: .status), rows) == [4, 3, 2, 1])
        #expect(rows.sorted { $0.statusSortKey < $1.statusSortKey }.map(\.id) == [4, 3, 2, 1])
    }

    // MARK: G3 The list's column headers

    /// G3: every key has a column, and a click on its header comes back as that key.
    @Test func everySortIsAColumnSortOrderAndBack() {
        for key in BookSortKey.allCases {
            for ascending in [true, false] {
                let sort = BookSort(key: key, ascending: ascending)
                let order = sort.tableSortOrder
                #expect(order.count == 1)
                #expect(order.first?.order == (ascending ? .forward : .reverse))
                #expect(BookSort(tableSortOrder: order) == sort)
            }
        }
        // Each key's column is keyed by something of its own.
        #expect(Set(BookSortKey.allCases.map { BookSort(key: $0).tableSortOrder[0].keyPath }).count
            == BookSortKey.allCases.count)
    }

    /// G3: a column of text is named with the comparator a table's text column has. With
    /// any other the table does not know its own column: no arrow, and no change of direction.
    @Test func textColumnsUseTheTablesOwnComparator() {
        for key in [BookSortKey.title, .author, .series, .status] {
            for order in [SortOrder.forward, .reverse] {
                let ours = BookSort(key: key, ascending: order == .forward).tableSortOrder[0]
                let standard = String.StandardComparator.localizedStandard
                let expected: [KeyPathComparator<BookRow>] = [
                    KeyPathComparator(\.titleSortKey, comparator: standard, order: order),
                    KeyPathComparator(\.authorSortKey, comparator: standard, order: order),
                    KeyPathComparator(\.seriesSortKey, comparator: standard, order: order),
                    KeyPathComparator(\.statusSortKey, comparator: standard, order: order),
                ]
                #expect(expected.contains(ours), "\(key) \(order)")
                #expect(String(describing: ours).contains("StandardComparator"))
            }
        }
    }

    /// G3: a table hands back the clicked column first and the earlier ones after it; only the first counts.
    @Test func theFirstColumnOfASortOrderIsTheSort() {
        let order = BookSort(key: .length, ascending: false).tableSortOrder + BookSort(key: .title).tableSortOrder
        #expect(BookSort(tableSortOrder: order) == BookSort(key: .length, ascending: false))
        #expect(BookSort(tableSortOrder: []) == nil)
        // A column that is not one of the sort keys.
        #expect(BookSort(tableSortOrder: [KeyPathComparator(\BookRow.id)]) == nil)
    }
}
