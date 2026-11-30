import Foundation
import VoxCarrelCore

/// Metron, the comic database comics are looked up in: the owner's own token for it.
extension AppModel {
    /// What the settings say while no token is saved.
    public var metronSettingsText: String {
        "Metron is a database of comics. To look comics up in it, paste an API token from your own account at "
            + "metron.cloud. It is kept on this Mac and sent only to Metron."
    }

    /// What the settings say while one is.
    public var metronSavedText: String {
        "A Metron token is saved on this Mac. Look Up asks Metron about comics, and about nothing else."
    }

    /// Whether what is typed could be a token.
    public var canSaveMetronToken: Bool {
        ReadwiseTokenFile.isPlausible(metronTokenDraft.trimmed)
    }

    /// Keeps the token that was typed, and empties the field: it is not shown again.
    public func saveMetronToken() {
        guard canSaveMetronToken else { return }
        do {
            try metronTokens.save(metronTokenDraft.trimmed)
            metronTokenDraft = ""
            hasMetronToken = true
            lookupSettingsChanged()
        } catch {
            alert = UserMessage.metronTokenNotKept
        }
    }

    /// Not while a lookup is open: it may be asking with the token.
    public var canRemoveMetronToken: Bool {
        hasMetronToken && lookup == nil
    }

    public func removeMetronToken() {
        guard canRemoveMetronToken else { return }
        metronTokens.remove()
        hasMetronToken = false
        lookupSettingsChanged()
    }

    /// The sources a lookup may ask as things stand: the ones that are on, and Metron
    /// while there is a token for it.
    var sourcesInUse: Set<LookupSource> {
        hasMetronToken ? lookupSources.union([.metron]) : lookupSources.subtracting([.metron])
    }

    /// Whether a comic with these details has anything to be looked up by: a source for
    /// comics that is in use, or an ISBN and a source that knows books.
    func canLookUpComic(isbn: String?) -> Bool {
        sourcesInUse.contains { $0.isForComics }
            || (!(isbn ?? "").trimmed.isEmpty && lookupSources.contains { !$0.isForComics })
    }
}
