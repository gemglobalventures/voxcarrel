import QuickLook
import SwiftUI
import VoxCarrelAppCore

/// The library window: sidebar, books, inspector, toolbar and search.
struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("inspectorShown") private var inspectorShown = true

    var body: some View {
        @Bindable var model = model
        // The Statistics page has no book to inspect. The inspector is closed there, and
        // the closing is not the person's: it is as they left it on the other lists.
        // So has the Badges page.
        let onStatistics = model.sidebarSelection == .statistics || model.sidebarSelection == .badges
        let inspectorIsOpen = Binding(
            get: { inspectorShown && !onStatistics },
            set: { if !onStatistics { inspectorShown = $0 } })

        NavigationSplitView {
            SidebarView()
                // The sidebar itself stays usable on Statistics; only the search is not.
                .environment(\.isEnabled, true)
                // The column's own minimum is not kept when the window first shows the
                // library after the welcome screen: the sidebar came up too narrow to
                // read. Its content's minimum is.
                .frame(minWidth: 220)
                .navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 360)
                // At the head of the sidebar, as in the system's own Books: in the
                // toolbar the field stood across the edge of the inspector.
                .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search")
                // The Statistics page has nothing to search.
                .disabled(onStatistics)
        } detail: {
            BooksView()
                .frame(minWidth: 320, minHeight: 300)
                .inspector(isPresented: inspectorIsOpen) {
                    InspectorView()
                        .inspectorColumnWidth(min: 240, ideal: 320, max: 420)
                }
                .quickLookPreview($model.quickLookURL, in: model.quickLookURLs)
                .navigationTitle(model.windowTitle)
                .navigationSubtitle(model.windowSubtitle)
                .toolbar {
                    LibraryToolbar(model: model, inspectorShown: $inspectorShown)
                }
        }
    }
}

/// V3
private struct LibraryToolbar: ToolbarContent {
    @Bindable var model: AppModel
    @Binding var inspectorShown: Bool

    /// The Statistics page has no books to show as a grid or a list, to sort, or to inspect.
    private var onStatistics: Bool { model.sidebarSelection == .statistics || model.sidebarSelection == .badges }

    var body: some ToolbarContent {
        ToolbarItem {
            Picker("View", selection: $model.viewMode) {
                Label("Grid", systemImage: "square.grid.2x2").tag(ViewMode.grid)
                Label("List", systemImage: "list.bullet").tag(ViewMode.list)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .disabled(onStatistics)
            .help("Show books as a grid or as a list")
            .accessibilityIdentifier("toolbar.viewMode")
        }
        ToolbarItem {
            Menu {
                Picker("Sort By", selection: $model.sort.choice) {
                    ForEach(BookSortKey.allCases, id: \.self) { key in
                        Text(key.title).tag(BookSort.Choice.key(key))
                            .accessibilityIdentifier("toolbar.sort.\(key.rawValue)")
                    }
                    // The owner's own fields, after the library's.
                    ForEach(model.shownCustomFields, id: \.key) { field in
                        Text(field.name).tag(BookSort.Choice.field(field.key))
                            .accessibilityIdentifier("toolbar.sort.field.\(field.key)")
                    }
                }
                .pickerStyle(.inline)
                Picker("Order", selection: $model.sort.ascending) {
                    Text("Ascending").tag(true)
                        .accessibilityIdentifier("toolbar.sort.ascending")
                    Text("Descending").tag(false)
                        .accessibilityIdentifier("toolbar.sort.descending")
                }
                .pickerStyle(.inline)
                Divider()
                // Plan 10: each series as one row of the list, or one stack in the grid.
                Toggle("Group by Series", isOn: $model.groupsBySeries)
                    .accessibilityIdentifier("toolbar.sort.groupBySeries")
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .disabled(onStatistics)
            .help("Choose how books are sorted, and whether a series is shown as one")
            .accessibilityIdentifier("toolbar.sort")
        }
        ToolbarItem {
            Button {
                Panels.importFiles(into: model)
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .disabled(!model.canImport)
            .help("Import audiobooks and ebooks")
            .accessibilityIdentifier("toolbar.import")
        }
        ToolbarItem {
            Button {
                Task { await model.beginSendToPhone() }
            } label: {
                Label("Send to Phone", systemImage: "iphone")
            }
            .disabled(!model.canSendToPhone)
            .help("Send the selected audiobook to your phone")
            .accessibilityIdentifier("toolbar.sendToPhone")
        }
        ToolbarItem {
            Button {
                inspectorShown.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .disabled(onStatistics)
            .help("Show or hide the inspector")
            .accessibilityIdentifier("toolbar.inspector")
        }
    }
}

/// What is said above the books one check of the library's tidiness finds: what the
/// check means, and the button that lets the selected books off it.
/// Above the books of one author or narrator: who, how much of theirs there is, and
/// writing their name another way.
private struct PersonHeaderStrip: View {
    let model: AppModel
    let header: PersonHeader
    @State private var isRenaming = false
    @State private var newName = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(header.name) · \(header.kind)")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(header.facts)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("person.facts")
            }
            Spacer(minLength: 8)
            Button(header.renameTitle) {
                newName = header.name
                isRenaming = true
            }
            .disabled(!header.canRename)
            .accessibilityIdentifier("person.rename")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .alert(header.renamePrompt, isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Rename") {
                let name = newName
                Task { await model.renamePerson(to: name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(header.renameNote)
        }
    }
}

private struct TidyHeaderStrip: View {
    let model: AppModel
    let header: TidyHeader

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(header.title) · \(header.countText)")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(header.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tidy.explanation")
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(header.actions) { action in
                    Button(action.title) {
                        model.runTidyAction(action.id)
                    }
                    .fixedSize()
                    .disabled(!action.isEnabled)
                    .accessibilityIdentifier("tidy.action.\(action.id)")
                }
                ForEach(header.commands) { command in
                    Button(command.title) {
                        Task { await model.runTidyCommand(command.kind) }
                    }
                    .fixedSize()
                    .disabled(!command.isEnabled)
                    .help(command.help)
                    .accessibilityIdentifier("tidy.command.\(command.id)")
                }
                Button(header.markFineTitle) {
                    Task { await model.markSelectionFine() }
                }
                .fixedSize()
                .disabled(!header.canMarkFine)
                .help(header.markFineHelp)
                .accessibilityIdentifier("tidy.markFine")
                if let putBack = header.putBackTitle {
                    Button(putBack) {
                        Task { await model.putBackLetOff() }
                    }
                    .buttonStyle(.link)
                    .fixedSize()
                    .help(header.putBackHelp)
                    .accessibilityIdentifier("tidy.putBack")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The books: as covers or as a table, or a few words when there are none to show.
/// Above the books of a series, what is known of Audible's list of it (plan 9).
private struct BooksView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if let header = model.seriesHeader {
                SeriesHeaderStrip(model: model, header: header)
                Divider()
            }
            if let banner = model.demoBanner {
                DemoBannerStrip(model: model, banner: banner)
                Divider()
            }
            if let notice = model.newBadges {
                NewBadgeStrip(model: model, notice: notice)
                Divider()
            }
            if let message = model.calibreTrialBanner {
                CalibreTrialStrip(model: model, message: message)
                Divider()
            }
            if let header = model.tidyHeader {
                TidyHeaderStrip(model: model, header: header)
                Divider()
            }
            if let progress = model.audibleProgressText {
                Text(progress)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("books.audibleProgress")
                Divider()
            }
            if let header = model.personHeader {
                PersonHeaderStrip(model: model, header: header)
                Divider()
            }
            if model.sidebarSelection == .statisticsBooks, let pick = model.statisticsPick {
                StatisticsBackBar(title: pick.title) { model.sidebarSelection = .statistics }
                Divider()
            }
            // Badges off the sidebar is reached from Statistics, and goes back to it.
            if model.sidebarSelection == .badges, model.badgesLeadsBackToStatistics {
                StatisticsBackBar(title: "Badges") { model.sidebarSelection = .statistics }
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let bar = model.statusBar {
                Divider()
                StatusBarStrip(bar: bar, model: model)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.booksContent {
        case .notLoaded:
            // The library is being opened, under the progress sheet.
            Color.clear
        case .empty(let empty):
            // G7
            ContentUnavailableView {
                Label(empty.title, systemImage: empty.symbol)
            } description: {
                Text(empty.message)
            } actions: {
                // The words say "choose Import": it is here to be chosen.
                // The words name the ways highlights come in: two of them are here to be chosen.
                if empty == .noHighlights {
                    // One under the other: the second's name is long, and side by side it is cut short.
                    VStack(spacing: 8) {
                        Button("Import Highlights…") { model.beginHighlightsImport() }
                            .disabled(!model.canImportHighlights)
                            .accessibilityIdentifier("empty.importHighlights")
                        Button(AppModel.highlightsFileMenuTitle) { Panels.importHighlightsFile(into: model) }
                            .disabled(!model.canImportHighlights)
                            .accessibilityIdentifier("empty.importHighlightsFile")
                    }
                }
                if empty == .emptyLibrary {
                    VStack(spacing: 10) {
                        Button("Import…") { Panels.importFiles(into: model) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.canImport)
                            .accessibilityIdentifier("empty.import")
                        // The other ways to a first library: one kept in calibre, and the demo.
                        HStack(spacing: 8) {
                            Button(AppModel.calibreImportMenuTitle) { Panels.importCalibreLibrary(into: model) }
                                .disabled(!model.canImport)
                                .accessibilityIdentifier("empty.importCalibre")
                            if !model.isShowingDemoLibrary {
                                Button(DemoLibraryText.welcomeTitle) { Task { await model.openDemoLibrary() } }
                                    .disabled(!model.canOpenDemoLibrary)
                                    .accessibilityIdentifier("empty.openDemoLibrary")
                            }
                        }
                        Text(EmptyState.firstImportHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 380)
                            .padding(.top, 4)
                            .accessibilityIdentifier("empty.hint")
                    }
                }
            }
            .accessibilityIdentifier(empty.accessibilityIdentifier)
        case .books:
            switch model.viewMode {
            case .grid: BookGridView()
            case .list: BookListView()
            }
        case .inbox:
            InboxView()
        case .statistics:
            StatisticsView(stats: model.statistics)
        case .badges:
            BadgesView(stats: model.statistics)
        }
    }
}

/// The bar above the books a figure of the Statistics page opened: the way back, and what the books are.
private struct StatisticsBackBar: View {
    let title: String
    let back: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: back) {
                Label("Statistics", systemImage: "chevron.left")
            }
            .buttonStyle(.link)
            .accessibilityIdentifier("statistics.back")
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .accessibilityIdentifier("statistics.pickTitle")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The strip above the books during the trial of a calibre library: that nothing of
/// calibre's is touched, and the two ways the trial ends.
private struct CalibreTrialStrip: View {
    let model: AppModel
    let message: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("calibreTrial.message")
            Spacer(minLength: 12)
            Button(CalibreTrialText.stopTitle) {
                Task { await model.stopCalibreTrial() }
            }
            .help(CalibreTrialText.stopHelp)
            .accessibilityIdentifier("calibreTrial.stop")
            Button(CalibreTrialText.keepTitle) {
                Panels.keepCalibreTrial(for: model)
            }
            .help(CalibreTrialText.keepHelp)
            .accessibilityIdentifier("calibreTrial.keep")
        }
        .disabled(!model.canEndCalibreTrial)
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.tint.opacity(0.12))
    }
}

/// The strip above the books while the demo library is shown: what it is, and the way to
/// a library of one's own.
private struct DemoBannerStrip: View {
    let model: AppModel
    let banner: AppModel.DemoBanner

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(banner.message)
                .accessibilityIdentifier("demoBanner.message")
            Spacer(minLength: 12)
            Button(banner.actionTitle) {
                if banner.goesBack {
                    Task { await model.leaveDemoLibrary() }
                } else {
                    Panels.chooseLibrary(for: model)
                }
            }
            .help(banner.goesBack ? "" : DemoLibraryText.startMineHelp)
            .accessibilityIdentifier("demoBanner.action")
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.tint.opacity(0.12))
    }
}

/// The bar along the bottom of the list of books: what is listed, and the library's totals.
private struct StatusBarStrip: View {
    let bar: StatusBar
    let model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 12) {
            Text(bar.shown)
                .accessibilityIdentifier("statusBar.shown")
            Spacer(minLength: 12)
            // What extensions have going on: each opens its own tab of the Settings window.
            ForEach(model.statusItems) { item in
                Button {
                    if model.chooseStatusItem(item.id) { openSettings() }
                } label: {
                    Text(item.text)
                        .foregroundStyle(item.isWarning ? AnyShapeStyle(.warning) : AnyShapeStyle(.secondary))
                }
                .buttonStyle(.plain)
                .help(item.help)
                .accessibilityIdentifier("statusBar.item.\(item.id)")
                .layoutPriority(1)
            }
            Text(bar.library)
                .accessibilityIdentifier("statusBar.library")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}
