import Foundation
import Testing
@testable import VoxCarrelAppCore

@Suite struct ImportMenuTextTests {
    /// Inside File ▸ Import From a command is named without the words the submenu says.
    @Test func aTitleLosesWhatTheSubmenuAlreadySays() {
        #expect(ImportMenuText.short(AppModel.calibreImportMenuTitle) == "Calibre Library…")
        #expect(ImportMenuText.short("Import Audible Library…") == "Audible Library…")
        #expect(ImportMenuText.short("Import Kindle Library…") == "Kindle Library…")
        #expect(ImportMenuText.short(AudiobookshelfImportText.menuTitle) == "Audiobookshelf…")
        #expect(ImportMenuText.short(HeldText.libroFmMenuTitle) == "Libro.fm File…")
        #expect(ImportMenuText.short(HeldText.listMenuTitle) == "List File…")
    }

    /// Linking an account is not an import, and keeps its whole name.
    @Test func aTitleThatBeginsOtherwiseIsLeftAlone() {
        #expect(ImportMenuText.short("Link Audible Account…") == "Link Audible Account…")
    }

    @Test func theSentenceThatSendsSomeoneToAudibleNamesWhereItIs() {
        #expect(ImportMenuText.audiblePath == "File ▸ Import From ▸ Audible Library")
    }
}
