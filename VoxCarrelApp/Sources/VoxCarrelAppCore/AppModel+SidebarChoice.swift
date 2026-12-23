import Foundation

// Which lists the sidebar's Library section shows is the owner's choice, made in
// Settings. A list that is turned off is only not shown: its books are where they were,
// and a list that is there only while it has books keeps that rule when it is turned on.

public enum SidebarChoiceText {
    public static let heading = "Library"
    public static let intro =
        "Choose the lists the sidebar shows under Library. A list that is turned off is only hidden: its books "
        + "stay in the library. Some lists are shown only while they have books in them."
    public static let allBooksNote = "All Books is always shown."
}

extension SidebarItem {
    /// The lists of the Library section the owner may turn off, in sidebar order. All
    /// Books is not one: the sidebar always has somewhere to go back to. Nor are Inbox
    /// and Hidden, which are there by settings of their own.
    public static let choices: [SidebarItem] = [
        .upNext, .missingFromSeries, .highlights, .audiobooks, .ebooks, .comics, .onAudible, .notDownloaded,
        .onKindle, .unread, .inProgress, .finished, .needsAttention, .statistics, .badges,
    ]

    /// The lists that start off: Badges, which the Statistics card leads to. Whoever
    /// wants one in the sidebar turns it on, and that is remembered instead.
    static let offToBeginWith: Set<SidebarItem> = [.badges]

    /// The name a turned-off list is remembered by; nil for one that cannot be turned off.
    var choiceKey: String? {
        SidebarItem.choices.contains(self) ? String(describing: self) : nil
    }
}

extension AppModel {
    static let sidebarOffKey = "sidebarListsOff"
    static let sidebarOnKey = "sidebarListsOn"

    /// Whether the owner has this list of the Library section turned on. True of
    /// everything that cannot be turned off.
    public func isInSidebar(_ item: SidebarItem) -> Bool {
        guard let key = item.choiceKey else { return true }
        if SidebarItem.offToBeginWith.contains(item) { return sidebarOn.contains(key) }
        return !sidebarOff.contains(key)
    }

    /// Turns a list of the Library section on or off, and remembers it. A list that is
    /// being looked at when it is turned off gives way to All Books.
    public func setInSidebar(_ item: SidebarItem, _ shown: Bool) {
        guard let key = item.choiceKey, isInSidebar(item) != shown else { return }
        if SidebarItem.offToBeginWith.contains(item) {
            if shown { sidebarOn.insert(key) } else { sidebarOn.remove(key) }
            defaults.set(sidebarOn.sorted(), forKey: Self.sidebarOnKey)
        } else {
            if shown { sidebarOff.remove(key) } else { sidebarOff.insert(key) }
            defaults.set(sidebarOff.sorted(), forKey: Self.sidebarOffKey)
        }
        let lookedAt = sidebarSelection == item || (item == .statistics && sidebarSelection == .statisticsBooks)
        if !shown, lookedAt { sidebarSelection = .allBooks }
    }

    /// Whether a list has something to show now, whatever the owner has chosen.
    private func hasSomething(_ item: SidebarItem) -> Bool {
        switch item {
        case .inbox: showsInbox
        case .missingFromSeries: showsMissingFromSeries
        case .comics: showsComics
        case .notDownloaded: sidebar.showsNotDownloaded
        case .onKindle: showsOnKindle
        case .hidden: showsHiddenBooks
        default: true
        }
    }

    /// The lists of the sidebar's Library section, in order: those that have something
    /// to show and that the owner has not turned off.
    public var libraryEntries: [SidebarItem] {
        let order: [SidebarItem] = [
            .inbox, .allBooks, .upNext, .missingFromSeries, .highlights, .audiobooks, .ebooks, .comics, .onAudible,
            .notDownloaded, .onKindle, .unread, .inProgress, .finished, .needsAttention, .hidden,
        ]
        return order.filter { hasSomething($0) && isInSidebar($0) }
    }

    /// The row the sidebar lights for what the window shows.
    /// The books of a figure light Statistics, and so does the Badges page while Badges
    /// is not in the sidebar and Statistics is; with both off, nothing is lit.
    public var sidebarHighlight: SidebarItem? {
        switch sidebarSelection {
        case .statisticsBooks: .statistics
        case .badges where !isInSidebar(.badges): isInSidebar(.statistics) ? .statistics : nil
        default: sidebarSelection
        }
    }

    /// Whether the Badges page has a bar back to Statistics: while Badges is off the
    /// sidebar and Statistics is on it.
    public var badgesLeadsBackToStatistics: Bool { !isInSidebar(.badges) && isInSidebar(.statistics) }

    /// The lines of the sidebar's Reading section, after the Library's lists: Statistics
    /// and Badges, those not turned off.
    public var readingEntries: [SidebarItem] {
        [SidebarItem.statistics, .badges].filter { hasSomething($0) && isInSidebar($0) }
    }
}
