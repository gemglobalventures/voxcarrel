import Foundation
import VoxCarrelCore

/// Every sentence of Quick Look.
public enum QuickLookText {
    public static let commandTitle = "Quick Look"
    public static let help = "Shows the book’s file without opening it in another app"
    public static let nothing = "There is no file of this book in the library to look at."
}

extension AppModel {
    /// How many books are looked at in one go: more than this and the first are shown.
    static let quickLookLimit = 50

    /// Whether Quick Look has something to show for these books: one of them has a file here.
    public func canQuickLook(_ ids: Set<Int64>) -> Bool {
        guard isLibraryOpen, !ids.isEmpty, !holdsMissing(ids) else { return false }
        return quickLookURL != nil || rows.contains { ids.contains($0.id) && $0.hasFiles }
    }

    /// Shows the files of these books in the system's Quick Look, in the order the books
    /// are listed: of each book its ebook when it has one, else its audio. Asked again
    /// while it is showing, it closes. Nothing is opened, changed or sent.
    public func toggleQuickLook(for ids: Set<Int64>) async {
        if quickLookURL != nil {
            closeQuickLook()
            return
        }
        guard canQuickLook(ids), let worker else { return }
        var urls: [URL] = []
        for id in ordered(ids).prefix(Self.quickLookLimit) {
            guard let detail = try? await worker.detail(bookId: id) else { continue }
            let here = detail.files.filter { !$0.isMissing }
            if let file = here.first(where: { $0.file.role == .ebook }) ?? here.first(where: { $0.file.role == .audio }) {
                urls.append(file.url)
            }
        }
        guard let first = urls.first else {
            alert = QuickLookText.nothing
            return
        }
        quickLookURLs = urls
        quickLookURL = first
    }

    public func closeQuickLook() {
        quickLookURL = nil
        quickLookURLs = []
    }
}
