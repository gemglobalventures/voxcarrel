import Charts
import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// The Statistics page: what has been read in a year or in all time, and the library in
/// figures. Every figure and row opens its books.
struct StatisticsView: View {
    @Environment(AppModel.self) private var model
    let stats: StatisticsModel
    /// The lists that are open past their first five rows.
    @State private var expanded: Set<String> = []

    private static let monthInitials = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if stats.isLoaded {
                    cardButton
                    offer
                    readingSection
                    librarySection
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .hardTopEdge()
        .task { await stats.reload() }
        .accessibilityIdentifier("statistics.page")
    }

    /// The card of the year shown, or of the library when it is all time or nothing is read.
    private var cardButton: some View {
        Button(LibraryCardText.menuTitle) {
            Task { await model.beginLibraryCard(showing: stats.year.map { .year($0) } ?? .library) }
        }
        .disabled(!model.canMakeLibraryCard)
        .accessibilityIdentifier("statistics.libraryCard")
    }

    // MARK: Crowded days

    @ViewBuilder private var offer: some View {
        if let day = stats.crowded.first {
            VStack(alignment: .leading, spacing: 8) {
                Text(StatisticsText.question(count: day.readingIds.count, day: day.day))
                HStack {
                    Button(StatisticsText.theyWere) { stats.dismiss(day) }
                        .accessibilityIdentifier("statistics.theyWere")
                    Button(StatisticsText.markUnknown) { Task { await stats.markUnknown(day) } }
                        .accessibilityIdentifier("statistics.markUnknown")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("statistics.offer")
        }
        // Alongside any offer: the undo stays within reach while other days are pending.
        if let message = stats.markedMessage {
            HStack {
                Text(message)
                Button(StatisticsText.putBack) { Task { await stats.putBack() } }
                    .accessibilityIdentifier("statistics.putBack")
            }
            .accessibilityIdentifier("statistics.marked")
        }
    }

    // MARK: What was read

    @ViewBuilder private var readingSection: some View {
        let figures = stats.reading
        if stats.years.isEmpty && figures.books == 0 {
            // The person picker stays, so that another person's figures can still be reached.
            if stats.showsPeople { personPicker }
            Text(stats.nothingReadText)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("statistics.nothingRead")
        } else {
            if stats.showsPeople {
                HStack(spacing: 16) {
                    personPicker
                    picker
                }
            } else {
                picker
            }
            QuillCard(stats: stats)
            if figures.books > 0 {
                tiles(figures)
                chart(figures)
                lists(figures)
                highlights(figures)
            } else {
                Text(StatisticsText.nothingReadIn(stats.year))
                    .foregroundStyle(.secondary)
            }
            if let spent = stats.timeSpent { timeSpent(spent) }
            if stats.year == nil, figures.withNoDate > 0 {
                Text(StatisticsText.withNoDate(figures.withNoDate))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("statistics.noDate")
            }
        }
    }

    /// Whose readings are counted: the owner, each other person, then everyone.
    private var personPicker: some View {
        @Bindable var stats = stats
        return Picker("Read by", selection: $stats.who) {
            ForEach(stats.patrons) { patron in
                Text(patron.name).tag(patron.readingsOf)
            }
            Text(StatisticsText.everyone).tag(ReadingsOf.everyone)
        }
        .pickerStyle(.menu)
        .fixedSize()
        .accessibilityIdentifier("statistics.person")
    }

    private var picker: some View {
        @Bindable var stats = stats
        return Picker("Read in", selection: $stats.year) {
            Text(StatisticsText.allTime).tag(Int?.none)
            ForEach(stats.years, id: \.self) { Text(String($0)).tag(Int?.some($0)) }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .accessibilityIdentifier("statistics.year")
    }

    private func tiles(_ figures: ReadingFigures) -> some View {
        HStack(alignment: .top, spacing: 32) {
            tile("\(figures.books)", figures.books == 1 ? "book" : "books", id: "books", from: nil) { stats.showReadings() }
            if figures.hours.total > 0 {
                tile(
                    Self.number(figures.hours.total), "hours", id: "hours",
                    from: figures.hours.fromBooks < figures.books ? figures.hours.fromBooks : nil
                ) { stats.showListened() }
            }
            if figures.pages.total > 0 {
                tile(
                    Self.number(figures.pages.total), "pages", id: "pages",
                    from: figures.pages.fromBooks < figures.books ? figures.pages.fromBooks : nil
                ) { stats.showReadOnThePage() }
            }
        }
    }

    private func tile(
        _ value: String, _ label: String, id: String, from: Int?, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.system(size: 40, weight: .semibold)).monospacedDigit()
                Text(label).foregroundStyle(.secondary)
                if let from {
                    Text(StatisticsText.fromBooks(from, of: stats.reading.books))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("statistics.tile.\(id)")
    }

    private static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)))
    }

    // MARK: Chart

    private struct Bar: Identifiable {
        var id: String
        var label: String
        /// What a screen reader says for the bar: the month's name, or the year.
        var spoken: String
        var count: Int
    }

    /// The room each bar has, at most: a chart of a few bars keeps them narrow, from the left.
    private static let barSlot: CGFloat = 56

    private func bars(_ figures: ReadingFigures) -> [Bar] {
        if figures.year != nil {
            let names = Calendar.current.standaloneMonthSymbols
            return figures.byMonth.enumerated().map {
                Bar(
                    id: String(format: "%02d", $0.offset + 1), label: Self.monthInitials[$0.offset],
                    spoken: names.indices.contains($0.offset) ? names[$0.offset] : Self.monthInitials[$0.offset],
                    count: $0.element)
            }
        }
        return figures.byYear.map { Bar(id: String($0.year), label: String($0.year), spoken: String($0.year), count: $0.books) }
    }

    @ViewBuilder private func chart(_ figures: ReadingFigures) -> some View {
        let bars = bars(figures)
        // No chart when every value is zero: an empty axis says nothing.
        if bars.contains(where: { $0.count > 0 }) {
            let labels = Dictionary(uniqueKeysWithValues: bars.map { ($0.id, $0.label) })
            Chart(bars) { bar in
                BarMark(x: .value("Period", bar.id), y: .value("Books", bar.count), width: .ratio(0.7))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(bar.spoken)
                    .accessibilityValue(bar.count == 1 ? "1 book" : "\(bar.count) books")
            }
            .chartXAxis {
                AxisMarks { value in
                    AxisValueLabel {
                        if let key = value.as(String.self), let label = labels[key] { Text(label) }
                    }
                }
            }
            .frame(height: 160)
            // A bar is never wider than about 40 points: a chart of one year's bar is not a slab.
            .frame(maxWidth: CGFloat(bars.count) * Self.barSlot + 40, alignment: .leading)
            .accessibilityIdentifier("statistics.chart")
        }
    }

    // MARK: Time spent

    private struct TimeBar: Identifiable {
        var id: String
        var label: String
        var spoken: String
        var seconds: Int
    }

    /// The hours sat with books, apart from the hours above: those are the books' lengths.
    private func timeSpent(_ spent: TimeSpent) -> some View {
        let names = Calendar.current.standaloneMonthSymbols
        let bars = spent.bars.map { bar in
            let month = bar.key - 1
            return spent.year == nil
                ? TimeBar(id: String(bar.key), label: String(bar.key), spoken: String(bar.key), seconds: bar.seconds)
                : TimeBar(
                    id: String(format: "%02d", bar.key), label: Self.monthInitials[month],
                    spoken: names.indices.contains(month) ? names[month] : Self.monthInitials[month], seconds: bar.seconds)
        }
        let labels = Dictionary(uniqueKeysWithValues: bars.map { ($0.id, $0.label) })
        return VStack(alignment: .leading, spacing: 4) {
            Divider().padding(.bottom, 8)
            Text(ReadwiseText.timeSpentTitle)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(ReadwiseText.timeSpent(spent))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("statistics.timeSpent.total")
            Chart(bars) { bar in
                BarMark(x: .value("Period", bar.id), y: .value("Hours", Double(bar.seconds) / 3600), width: .ratio(0.7))
                    .foregroundStyle(Color.accentColor)
                    .annotation(position: .top, spacing: 2) {
                        if bar.seconds > 0 {
                            Text(ReadwiseText.short(seconds: bar.seconds)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel(bar.spoken)
                    .accessibilityValue(TimeSpent.text(seconds: bar.seconds))
            }
            .chartXAxis {
                AxisMarks { value in
                    AxisValueLabel {
                        if let key = value.as(String.self), let label = labels[key] { Text(label) }
                    }
                }
            }
            // Each bar says its own hours.
            .chartYAxis(.hidden)
            .frame(height: 160)
            .frame(maxWidth: CGFloat(bars.count) * Self.barSlot + 40, alignment: .leading)
            .accessibilityIdentifier("statistics.timeSpent")
        }
    }

    // MARK: Lists

    @ViewBuilder private func lists(_ figures: ReadingFigures) -> some View {
        let groups: [(String, String, [Counted])] = [
            ("genre", "Genre", figures.byGenre), ("author", "Author", figures.byAuthor),
            ("narrator", "Narrator", figures.byNarrator), ("form", "Form", figures.byForm),
        ]
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), alignment: .top)], alignment: .leading, spacing: 24) {
            ForEach(groups.filter { !$0.2.isEmpty }, id: \.0) { group in
                countedList(group.0, title: group.1, rows: group.2)
            }
        }
    }

    private func countedList(_ id: String, title: String, rows: [Counted]) -> some View {
        let open = expanded.contains(id)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            ForEach(open ? rows : Array(rows.prefix(5)), id: \.name) { counted in
                countedRow(counted)
            }
            if rows.count > 5 {
                Button(open ? "Show Fewer" : "Show All") {
                    if open { expanded.remove(id) } else { expanded.insert(id) }
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("statistics.showAll.\(id)")
            }
        }
    }

    private func countedRow(_ counted: Counted) -> some View {
        Button { stats.show(counted) } label: {
            HStack {
                Text(counted.name).lineLimit(1)
                Spacer(minLength: 8)
                Text("\(counted.books)").foregroundStyle(.secondary).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("statistics.row.\(counted.name)")
    }

    // MARK: Single books

    @ViewBuilder private func highlights(_ figures: ReadingFigures) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let id = figures.longest { bookRow("Longest", id) }
            if let id = figures.shortest { bookRow("Shortest", id) }
            if let id = figures.highestRated.first { bookRow("Highest rated", id) }
            if figures.fiveStar > 0 {
                Button { stats.showFiveStars() } label: {
                    HStack {
                        Text("Five stars")
                        Spacer(minLength: 8)
                        Text("\(figures.fiveStar)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("statistics.fiveStars")
            }
        }
    }

    private func bookRow(_ label: String, _ id: Int64) -> some View {
        Button { stats.show(book: id) } label: {
            HStack {
                Text(label)
                Spacer(minLength: 8)
                Text(stats.title(ofBook: id)).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("statistics.book.\(label)")
    }

    // MARK: The library

    @ViewBuilder private var librarySection: some View {
        let library = stats.library
        VStack(alignment: .leading, spacing: 12) {
            if library.books > 0 {
                Text(StatisticsText.yourLibrary).font(.title2.weight(.semibold))
                HStack(alignment: .top, spacing: 32) {
                    listed("\(library.books)", library.books == 1 ? "book" : "books", .allBooks)
                    if library.audiobooks > 0 { listed("\(library.audiobooks)", "audiobooks", .audiobooks) }
                    if library.ebooks > 0 { listed("\(library.ebooks)", "ebooks", .ebooks) }
                    if library.comics > 0 { listed("\(library.comics)", "comics", .comics) }
                }
                HStack(alignment: .top, spacing: 32) {
                    if library.series > 0 { plain("\(library.series)", "series") }
                    if library.authors > 0 { plain("\(library.authors)", "authors") }
                    if library.hours > 0 { plain(Self.number(library.hours), "hours") }
                    if library.bytes > 0 { plain(StatisticsText.diskSize(library.bytes), "on disk") }
                    if library.unread > 0 { listed("\(library.unread)", "unread", .unread) }
                    if library.notFinished > 0 { plain("\(library.notFinished)", "not finished") }
                    if let since = library.since { plain(String(since), "since") }
                }
                if let id = library.longest { bookRow("Longest", id) }
                if let author = library.mostHeldAuthor {
                    Button { stats.show(author) } label: {
                        HStack {
                            Text("Most books by")
                            Spacer(minLength: 8)
                            Text("\(author.name), \(author.books)").foregroundStyle(.secondary).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("statistics.mostHeldAuthor")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), alignment: .top)], alignment: .leading, spacing: 24) {
                    if !library.byGenre.isEmpty { countedList("libraryGenre", title: "Genre", rows: library.byGenre) }
                    if !library.byFormat.isEmpty { countedList("libraryFormat", title: "Format", rows: library.byFormat) }
                    if !model.sidebar.tidy.isEmpty { tidyList }
                }
            }
        }
        .accessibilityIdentifier("statistics.library")
    }

    private var tidyList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tidy").font(.headline)
            ForEach(model.sidebar.tidy.filter { $0.count > 0 }) { line in
                Button { model.sidebarSelection = line.item } label: {
                    HStack {
                        Text(line.check.title).lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(line.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// A figure of the library that is one of the sidebar's own lists: it opens that list.
    private func listed(_ value: String, _ label: String, _ item: SidebarItem) -> some View {
        Button { stats.showList(item) } label: { plain(value, label) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("statistics.library.\(label)")
    }

    private func plain(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 28, weight: .semibold)).monospacedDigit()
            Text(label).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    /// Where the system lets a scrolled page show through under the title bar, it is cut
    /// off at the bar's edge instead.
    @ViewBuilder func hardTopEdge() -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
    }
}
