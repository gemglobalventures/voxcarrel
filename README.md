# VoxCarrel

A native Mac app for managing a personal library of audiobooks, ebooks and comics: a modern replacement for Calibre that treats audiobooks and ebooks as equals, with comics and manga beside them, and one entry per book whatever forms you own it in.

VoxCarrel files your books into a tidy folder layout, writes details and covers into the files themselves, and looks books up online. It manages files you already own; it is not a store or a downloader.

**Status:** public beta. It does everything described below today, and new versions come out often: the downloaded app updates itself. It is checked by about 3,700 automated tests and has been timed on a library of 10,000 books. It is new, so start with the demo library, and import your own books by copy, with undo, until you trust it with them.

![The library as a cover grid, with series shown as stacks of covers and one book open in the inspector](Screenshots/library-grid.png)

| | |
|---|---|
| ![The library as a list, with a series opened to show its books in order](Screenshots/library-list.png) | ![Missing Books, listing the books each series lacks](Screenshots/missing-books.png) |
| The same library as a list, with a series opened. | The books your series lack, shown in their place. |
| ![Up Next, with books in progress and the next book of a series](Screenshots/up-next.png) | ![A book's details in the inspector, with genres, tags, rating and publisher](Screenshots/book-details.png) |
| Up Next: what you are reading, and what follows it. | A book's details, written into its files when you save. |
| ![The import sheet, reviewing books before anything moves](Screenshots/import-review.png) | ![The import sheet offering to add audio to a book already in the library](Screenshots/import-joins.png) |
| Nothing moves until you have reviewed it. | Audio for a book you already have joins it. |

The books in these pictures are real ones in the public domain: [Standard Ebooks](https://standardebooks.org)' editions, with recordings from [LibriVox](https://librivox.org).

## Download

Beta releases need macOS 15 or later; every one, with its notes, is on the [releases page](https://github.com/gemglobalventures/voxcarrel/releases). The website, [voxcarrel.com](https://voxcarrel.com), has the same steps with more about what to try first, and the roadmap.

1. [Download VoxCarrel](https://github.com/gemglobalventures/voxcarrel/releases/download/updates/VoxCarrel.dmg), the newest release as a disk image. Open it and drag VoxCarrel onto the Applications folder beside it.
2. Open it. From version 0.1.20 the app is signed with an Apple Developer ID and notarised by Apple, so macOS asks once whether you meant to open an app downloaded from the internet, and opens it.

With [Homebrew](https://brew.sh), one line does the same:

```
brew install --cask gemglobalventures/tap/voxcarrel
```

Earlier releases were not signed, and needed **Open Anyway** in System Settings under Privacy & Security. An installed copy of one updates itself to the signed version, and keeps the accounts you linked.

To look round without touching your own books, choose **Try a Demo Library** on the welcome screen. A line above its books says it is the demo, and its button takes you back to your own library, or starts one.

To hear when a new version is out: on this repository's page choose **Watch**, then **Custom**, then **Releases**; or follow the [releases feed](https://github.com/gemglobalventures/voxcarrel/releases.atom) in a feed reader. An installed copy also offers each new version by itself.

The download is the official build: the code in this repository, plus an updater that offers newer versions and some additions that are not in this repository. A build you make yourself from this source has neither, and is never replaced by the official one.

Found a problem? Open an [issue](https://github.com/gemglobalventures/voxcarrel/issues). **Help > Export Diagnostics** saves a zip to attach.

## At a glance

- **One entry per book.** The audiobook, the ebook, a companion PDF, and "I own this on Audible" or "on Kindle" are one book, not four.
- **Your files, kept tidy.** Books are filed into folders arranged the way you choose, with details and covers written into the files themselves.
- **Nothing moves until you have reviewed it.** Every import goes through a review sheet, and the last twenty operations can be undone.
- **Everything you own, in one list.** Your files, your Audible library and your Kindle library, side by side, with what you bought from Libro.fm or hold on Libby, Kobo and other places.
- **Your highlights, on the books.** From Readwise, from a Kindle's own clippings file, from a Kobo, from marks made while listening on Audible, and your own.
- **What to read next.** Up Next, smart shelves, and series that show what is missing.
- **Local and private.** The library is a folder and a database on your Mac. Nothing is sent anywhere until you ask.

## What it does

### Bringing books in

- **Import** audiobooks (M4B, M4A, MP3, including a folder of parts as one book) and ebooks (EPUB, PDF), by move or copy, through a review sheet. MOBI, AZW3, AZW, PRC, DjVu, FB2, LIT and CHM are filed, and VoxCarrel itself never opens or modifies them; Convert to EPUB hands one to calibre's converter, which reads it and leaves it as it was.
- **Comics and manga:** CBZ, CBR and CB7 are taken in, each file a book, with its first page as its cover and the series, number and writer the file says of itself (its `ComicInfo.xml`), or failing that its name. They have a list of their own beside Audiobooks and Ebooks, and are filed as comic tools file them, whatever layout your books have: the issues of a series together in one folder (`Comics/Saga (2012)/Saga (2012) #003.cbz`), a collected volume as `v02`. Filed and organised, not read: opening one hands it to your usual reader, and nothing inside an archive is ever changed.
- **A messy folder is read sensibly.** Copies are set aside, the same book in several formats is one entry, and an audiobook kept in disc folders is one book.
- **A calibre library comes across in one step.** Its books are copied in with their details, series, covers, tags, ratings and dates. The calibre library is left exactly as it was.
- **calibre's custom columns come too.** The review lists the columns you made in calibre, and for each you choose: a field of its own here, one of the fields you already have, your tags, the book's rating, finished for a yes-or-no column, or left out. Columns calibre works out from others (composite columns) keep no values and are not brought across.
- **Watch folders**, such as Downloads: books that arrive wait in an Inbox, and are filed only when you review them.
- **Books you own elsewhere.** Link your Audible account to list every book you own there, and your Kindle library with the same link. They appear as entries marked "on Audible" or "on Kindle"; books you already have are marked, not added twice.
- **Books you hold in other places.** A book can be marked as held on Apple Books, Google Play Books, Kobo, Nook, Libro.fm, Chirp, Everand or Spotify, in a library app such as Libby, Hoopla, BorrowBox or cloudLibrary, or in a place you name: bought, had with a subscription, borrowed until a day, or saved, as audio or as an ebook. Also Held On…, in the inspector, is where you say so. The book says where it is held, with or without files of its own. This is yours to say: VoxCarrel signs in to none of these places.
- **Libro.fm.** Library ▸ Books from a Libro.fm File… reads the list saved from your Library page there: books you already have are marked as bought on Libro.fm, each with its ISBN, and the rest are added as entries with no files, after you have been shown how many of each. Audio downloaded from Libro.fm has no protection and is imported like any other; it says in its tags where it was bought, and the book is marked so.

<details>
<summary>More about importing</summary>

- A file is known as a copy by its sound or its text, whatever its tags say, including a copy of a book the library already has.
- When a file's tags say too little, its name is read (either way round, with an Audible ID if the name has one). The review says what was guessed, and asks before adding files to a book that only might be the same one.
- Titles a program left in a PDF ("Microsoft Word - draft.doc") are passed over for the file's name.
- The details and cover calibre keeps beside a book are used even in an ordinary folder import.
- Files still in iCloud are not fetched until you import.
- Two entries of the same book in a calibre library come in as one.
- The Kindle list is read from Amazon's Kindle web reader, which is not an official interface and could stop working. Nothing is changed at Amazon and no Kindle file is touched.

</details>

### Keeping them in order

- **Folders your way:** `Author/Series/Title` to begin with, or another layout or a pattern of your own. Changing it shows what will move, then re-files the whole library in one step.
- **Merge** entries that are really one book (an audiobook, its ebook and a companion PDF imported separately).
- **Editions kept apart and linked:** the same book in another language, read by another narrator, or as a dramatisation stays an entry of its own, with its own folder and files. At import, a book that matches one you have can be kept as another edition of it, and Book ▸ Link as Editions of One Book links books already in the library; each then names the others. Linked editions are one row of the list that opens to show each, inside a series' row as well, and one stack of covers in the grid. Where two editions share a title, each folder says what sets it apart: `Dune (German)`, `Dune (read by Scott Brick)`, `Dune (dramatisation)`.
- **Genres from a short list** you can rename, merge and add to. Whatever a file or a lookup says is mapped onto it.
- **Read status, tags, ratings and collections.**
- **Hide books** you choose: they leave every list, count and search, and come back into view only after Touch ID or your Mac's password.
- **An author's or a narrator's own page:** choosing one under Browse says how many of their books you have, how long they are together, how much you have finished and what is only on Audible. Rename… writes their name another way on every book that names them, which also makes two spellings one person.
- **Tidy:** the sidebar lists what is untidy across the whole library, each kind with its count: books with no author, year, description or cover, or with a small cover; a series with a gap, a missing number, or one number on two books; a name spelled two ways; titles carrying "(Unabridged)" or the series; the same book twice, an audiobook and its ebook filed apart, and editions not yet linked. Choosing one lists its books, where every command applies to them, and a book that is fine as it is can be let off, and listed again later.
- **A better copy swapped in:** when audio arrives for a book that already has audio, the import review sets the two copies side by side (kind, number of files, about how many kbps) and offers to put the new one in place of the old. The book keeps its entry, so its highlights, series, tags and read status stay; the old audio goes to the Trash once the new is in. A copy much shorter than what you have is refused. An ebook is swapped the same way: where an EPUB arrives for a book you had as a MOBI, the review offers to put it in place of the old, with a switch that is off until you turn it on.
- **Add now, consolidate later:** at import you can leave the files where they are. The book is added to the catalogue and nothing is moved, copied or written; its details are kept in VoxCarrel alone. A calibre library can be tried this way with nothing of calibre's touched. Tidy lists what is outside the library folder, and Book ▸ Bring into the Library copies or moves those books in, filed and tagged like any other, as one step that Undo takes back.
- **Books on a NAS or an external drive:** Settings ▸ Catalogue can keep a library's catalogue and covers on your Mac, apart from the books. The library then opens and can be looked through while the drive is away; nothing is reported missing, and edits you make are kept and written into the files when the drive is back. Imports, merges and anything else that moves files wait for the drive. The move is yours to make and to take back, and a backup is made first.
- **Backups of the catalogue:** a dated copy of every book's details, series, shelves, highlights and history is kept on your Mac each day the library is opened and before a change of folder layout, a merge or a large import, with the last fourteen kept. Settings ▸ Catalogue restores one, keeping the catalogue it replaces. The books' own files are not in a backup.
- **A check of the library at launch**, and whenever you ask (Library > Check Library Now), and **undo** for the last twenty operations: Undo again goes a step further back, files and all.
- **Leave as cleanly as you came:** every filed book has a standard `metadata.opf` beside it, kept in step with what you edit, as well as the details inside its files. Another library manager can pick the library up as it stands. An audiobook also has the `metadata.json` that Audiobookshelf reads, so the library folder can be added to an Audiobookshelf server with its titles, authors, narrators and series as they are here.

<details>
<summary>More about organising</summary>

- Update files writes the library's genres into the files' tags when you ask, after showing what will change. Fill in Genres looks up the books that have none and shows what it found before anything is applied.
- Hiding keeps books out of sight in the app. Their files stay in the library folder under their own names.
- A status bar under the list shows how many books are listed or selected and how long they run, and the library's totals (books, audiobooks, ebooks, hours of audio, unread, size on disk).

</details>

### Details and covers

- **Edit details and covers** for one book or many. They are written into the files, and checked before they replace the originals.
- **Chapters listed:** an audiobook's chapters are shown in the inspector, each with where it starts.
- **Fields of your own:** add a field for anything the library does not have one for, such as a translator, where a book came from or the date you read it. A field is text, several names, a longer note, a number, yes or no, a rating, a date, one of a list you set, or a series with its number. Fields are made and ordered in Settings ▸ Fields and filled in on each book in the inspector. Each can be a column of the list, chosen from the menu on the column headers, and an order to sort by. Their values are kept in the catalogue, not written into the files. They are not yet rules of a smart shelf.
- **Look books up** on Open Library, the Audible catalogue (several countries' stores at once) and, if you turn it on, the Library of Congress. You choose which fields to take, from one result or several.
- **Look comics up** by series and number: in the [Grand Comics Database](https://www.comics.org), which needs no account, once you turn it on; and in [Metron](https://metron.cloud), with an API token from your own Metron account. A comic is asked of these alone, and a book never is.
- **Editions are told apart:** results that are your exact edition are marked, and an audiobook is recognised as unabridged, abridged or a dramatisation.
- **Convert to EPUB:** for a book whose ebook is MOBI, AZW3 or another older format, an EPUB is made and added beside the original, which is left as it is. This uses calibre's own converter, so it needs calibre installed.
- **MP3 lengths are measured,** and a header that states the wrong length can be repaired so the file plays in full everywhere.
- **Words and pages:** an EPUB's words are counted from its text, and its pages worked out from them at 300 words to a page. A PDF shows its own pages. Pages can be a rule of a smart shelf (ebooks under 300 pages, say) and an order to sort by.
- **A cover for every book:** a book with no cover is shown with one made for it, its title and author on a colour of its own, until it has a real one. If you like it, Save Made Cover into Book makes it the book's own cover, written into its files so it goes wherever the book goes.

### Series and what to read next

- **Series in order,** grouped as one row in the list or a stack of covers in the grid.
- **A series from everything you own:** files on this Mac, books on Audible and books on Kindle all count towards it, so a series shows complete however you own its books.
- **What is missing:** a series is checked against a list of it, and the books you do not have are shown in their place. The list is Audible's, or Wikidata's when Audible has none or you prefer it: Wikidata is open data, and knows series that were never audiobooks.
- **Up Next:** what you are reading, the next book of each series you have begun, whether you own it or not, and books you add yourself.
- **Smart shelves:** sets of conditions you save (unread audiobooks under six hours, say), worked out fresh each time you look.

### Highlights

- **On the book they belong to:** brought in from Readwise (which holds Kindle highlights), from the marks you make while listening on Audible, and your own, added to any book.
- **Straight from the device:** Library > Import Highlights from a Kindle or Kobo… reads a Kindle's `My Clippings.txt` or a Kobo's own database, with no account and nothing sent anywhere. Choose the file or the device itself. Highlights land on the books you already have, by title and author; a highlight that is already here from Readwise is not added twice.
- **Out as a note:** a book's highlights sheet has Export as Markdown…, which saves them as one note, with the book's title, author and series at the top and each highlight as a quotation with its note, place and source. It is a plain file, for [Obsidian](https://obsidian.md) or any other notes app. Where [Bear](https://bear.app) is installed, Send to Bear makes them a new Bear note instead.
- **Search** can find books by the words of their highlights too, when you turn that on in Settings. It is off to begin with, so a search stays about titles and names.
- **Kept once:** the same highlight arriving from two places is one highlight. Looking again brings in only what changed.
- Books you have highlighted on Kindle and do not have as files are added as entries marked "on Kindle".

### Hardcover

- **Kept in step with [Hardcover](https://hardcover.app):** connect your Hardcover account in Settings ▸ Accounts, and Library ▸ Keep in Step with Hardcover… reads both sides and shows what would change. A status or rating you set here goes there, and one you set there comes here. Nothing changes on either side until you press Apply.
- **Which books is yours to say:** only the books you tick, to begin with; or all books but hidden ones; or all books. Books added to Hardcover are added as private unless you turn that off.
- **Found by name when a number fails:** a book Hardcover does not know by its ISBN or Audible ID is searched for by title and author, and you say which of the results it is. A finished book is added with the days you began and finished it; an audiobook you are part-way through on Audible is added with how far you have got.
- **On each book:** the inspector says what Hardcover has of it: its status, your rating and how far you have read.

### Your phone and your Kindle

- **Send an audiobook to your phone** by AirDrop, or by a QR code that makes [BookPlayer](https://github.com/TortugaPower/BookPlayer) download it from your Mac. A book in several parts goes as one zip.
- **Send the rest with it:** the Send to Phone sheet can tick the book's ebook and any companion PDFs to go with the audiobook through AirDrop and Share, as files of their own. The QR link for BookPlayer carries the audiobook alone.
- **Send an ebook to your Kindle:** the book's EPUB or PDF is handed to Amazon's own Send to Kindle app, or, without it, attached to a new message to your Kindle's address for you to send. VoxCarrel signs in to nothing and uploads nothing itself.

## What it does not do

- It does not play or read books; opening one hands it to your usual player or reader.
- It does not handle protected files such as Audible downloads (`.aax`, `.aaxc`) or protected Kindle books, and it does not remove protection. Books you own on Audible or Kindle are listed alongside your files instead.
- It does not download books, and it never sees a password. You are asked for one in two places, neither of them VoxCarrel's: Amazon's own sign-in page in your browser when you link an Audible account, and macOS itself (Touch ID or your Mac's password) when you show hidden books, which tells VoxCarrel only whether the check passed. A Hardcover account is the same: you sign in on Hardcover's own page. What it keeps to act for an account, an Audible device registration, a Readwise token or a Hardcover sign-in, stays on your Mac.

## What's next

What is planned, roughly in order. This is a direction, not a promise: things move as real libraries show what matters.

- Your own fields as rules of a smart shelf, and in search.
- Import from an Audiobookshelf server, with its progress and bookmarks.
- Finding books scattered across the Mac and network drives.

Ideas and reports from real libraries are welcome in the issues.

## Requirements

macOS 15 or later, on a Mac with Apple silicon or Intel (the releases are built for both from version 0.1.21; the Intel half has been run only on an Apple silicon Mac, under Rosetta). Building needs the Swift 6 toolchain (Xcode 16 or later). There is no Xcode project; Xcode can open either `Package.swift` directly.

## Layout

- `VoxCarrelCore/` — the engine: scanning, filing, tags, the catalogue database, online lookup. No user interface.
- `VoxCarrelApp/` — the app: `VoxCarrelAppCore` holds everything the window shows and does (tested without a window); `VoxCarrelUI` holds the SwiftUI views, which contain no logic; `VoxCarrel` is the executable that starts them.

## Build

```bash
VoxCarrelApp/Scripts/build-app.sh
```

This produces `VoxCarrelApp/build/VoxCarrel.app`, a release build signed for this Mac only. Pass `debug` for a debug build.

## Try it on a demo library

Nothing here touches real books. The demo tool generates sample audiobooks and ebooks. Run these from `VoxCarrelApp/`:

The quickest way is in the app: **Help > Open Demo Library** (or **Try a Demo Library** on the welcome screen) makes a library in a temporary folder and shows it. Its books are twelve real ones in the public domain, in [Standard Ebooks](https://standardebooks.org)' editions, fetched as one file of about 8 MB; with no connection, the library is made of made-up books instead. Your own library is not touched, and opens again the next time you start VoxCarrel.

From the command line, for a demo you keep, or a large one:

```bash
swift run voxcarrel-demo library ~/VoxCarrelDemo/Library
swift run voxcarrel-demo inbox ~/VoxCarrelDemo/Inbox
open build/VoxCarrel.app --args -libraryPath ~/VoxCarrelDemo/Library
```

- `library <folder>` makes a library of sample books already imported. Add `--count 10000` for a large one, to see how the app behaves at that size.
- `inbox <folder>` makes a folder of loose files to drag onto the window.
- `-libraryPath <folder>` opens that library for this launch without changing the remembered one.

## First run on real books

Create a new, empty folder for the library, outside any synced folder such as iCloud Drive: the catalogue database lives in the library folder and should not be synced while in use. If you do choose a folder in iCloud Drive, Dropbox or the like, VoxCarrel says so, and it leaves books that are kept in the cloud and not on your Mac alone until you open them: they are not flagged as missing, and nothing is downloaded behind your back. Do not open one library on two Macs at once. Import a handful of books with "Copy files, leave originals in place" ticked, and check the result before importing more.

Book folders are arranged as `Author/Series/Title` unless you choose otherwise in Settings ▸ General ▸ Folder Layout. Changing the layout shows what will move, then re-files the whole library in one step; only folders move, and Edit ▸ Undo puts them back.

Watch folders are set in Settings ▸ Watch Folders. They are watched only while VoxCarrel is open; books that arrived while it was closed appear in the Inbox shortly after it opens.

Editing a book changes nothing until you press Save. Edit ▸ Undo (⌥⌘Z) reverses the last import, save, repair, merge or change of folder layout, and pressed again the one before it, back through the last twenty. Removing a book, or changing the folder layout, cannot be stepped back past: earlier operations that touched those books can then no longer be undone. Operations that keep whole copies of files to undo them (a merge does) are let go sooner when together they would hold more than about 2 GB.

## Tests

```bash
VoxCarrelApp/Scripts/test-all.sh
VoxCarrelApp/Scripts/smoke-launch.sh
```

`test-all.sh` runs both packages' tests as debug and as optimised builds. `smoke-launch.sh` builds the app, opens it on a fresh temporary demo library, checks it stays running, and quits it. Tests never use the outside network: lookup tests run on recorded answers, and the Send to Phone link is tested on this Mac's own loopback address. Everything a test run creates goes into one temporary folder that is removed when the run ends.

## Online lookup and privacy

Nothing is sent anywhere until you press Look Up (or Check Edition, Check Series, or search in Add Audible Book). Then the title, author, narrator, ISBN or Audible ID you search for is sent to the sources that are switched on, and cover images are downloaded from Open Library and Audible.

Open Demo Library downloads its sample books as one file from this project's releases on GitHub. Nothing about you or your library is sent with the request, and the file is used only if it is exactly the one this version of the app expects.

Check Series sends the Audible IDs, or the titles and authors, of a few books of that series to the Audible stores that are switched on, and then asks for the series' list. When Audible has no list for the series, or is switched off, or when you choose Check on Wikidata, the series' name (or failing that the title of one of its books) is sent to Wikidata, the open data project, which is asked what books the series holds. Wikidata can be switched off in Settings > Lookup, and is then never contacted.

Each source can be switched on or off in Settings ▸ Lookup. A source that is off is never contacted.

- **Open Library** and **Audible** are on by default and use encrypted connections. The Audible catalogue search is an unofficial interface and may change.
- **The Grand Comics Database** is off by default and is asked only about comics: the series' name and the issue's number are sent, with no account. No cover is taken from it.
- **Metron** is asked only about comics, and only while a token of your own is saved in Settings ▸ Accounts: the series' name, the number and the year its run began are sent with that token, and cover images are downloaded from Metron. Remove the token and it is never contacted.
- **The Library of Congress** is off by default. Its catalogue search is only offered over an unencrypted connection, so the title, author or ISBN you look up there can be seen on your network. It is the one outside service the app contacts without encryption. (Send to Phone's link, below, is also unencrypted, but stays on your own network.)

Send to Phone's link serves only the one book you chose, only to your local network, for at most ten minutes or one download, and it is not encrypted, so use it on a network you trust. Nothing is sent to any outside service.

Linking an Audible account (Settings ▸ Accounts) is the one time VoxCarrel acts for an account, and only when you ask. You sign in on Amazon's own page, in your browser; VoxCarrel never sees your password. Amazon then registers a device with your account, named like "Your name's Audible for iPhone", and VoxCarrel keeps that device's keys on this Mac, where only your account can read them (in the Keychain for a signed build of the app, in a private file under Application Support/VoxCarrel for one you built yourself), nowhere else. With them, Import Audible Library reads the list of books you own, and downloads their covers from Amazon's image servers. Beyond registering that device, it only reads: nothing is bought, changed or removed at Audible. Unlink removes the device from your Amazon account and the keys from the Keychain; you can also remove the device yourself in your Amazon account, under Content & Devices. This is not an official Amazon interface and may stop working if Amazon changes it.

Import Kindle Library uses the same link. Each time you run it, VoxCarrel asks Amazon for a signed-in web session for your account, sends it only to Amazon's Kindle web reader to read the list of books you own, and keeps it nowhere. A web session can do more on an Amazon account than read a list; VoxCarrel uses it for that one address and nothing else. Covers are downloaded from Amazon's image servers.

Import Highlights reads Readwise with an access token you paste in from your Readwise account. The token is kept on this Mac only, and is sent only to Readwise. Import Highlights only reads from Readwise: it writes nothing to it.

Connecting a Hardcover account (Settings ▸ Accounts) opens Hardcover's own sign-in page in your browser; VoxCarrel never sees your password, and keeps what Hardcover gives it on this Mac (in the Keychain for a signed build of the app, in a private file under Application Support/VoxCarrel for one you built yourself). Connected, it reads your Hardcover library when you ask. It writes to Hardcover only from Keep in Step with Hardcover, only the changes that sheet lists, and only when you press Apply: a book's status, your rating, the days of a read and how far you have got, for the books you have chosen to keep in step. To find a book there, its ISBN or Audible ID is sent to Hardcover, or its title and author when you search by name. With "All books" chosen, hidden books are sent too, and Settings says so. Disconnect removes the sign-in from this Mac. A build you make yourself has no Hardcover app ID of its own: register an app in your Hardcover account and paste its client ID into Settings ▸ Accounts.

Showing hidden books asks macOS to check Touch ID or your Mac's password. VoxCarrel sees only whether the check passed.

## Contributing

Bug reports and ideas are welcome as issues.

When a file or a library trips the app up, **Help > Export Diagnostics** saves a zip of text files to attach: the app's version, which settings are set, how many books and files of each kind there are, and what is the matter with the books that need attention. It names no book, author, file or folder unless you tick the box to include them, and VoxCarrel sends nothing anywhere itself.

Code contributions need a signed [contributor licence agreement](https://gist.github.com/gemglobalventures/b4a6b846ea644b32fcfccd23dd57ee3e). You keep the copyright in your work; the agreement lets Gem Global Ventures Pte Ltd publish it under the AGPL and also under other licences, and commits the company to publishing every release of VoxCarrel that includes your work in full under the AGPL. When you open your first pull request, a check asks you to sign by posting a comment. For anything larger than a small fix, please open an issue first.

## Acknowledgements

VoxCarrel builds on these open-source libraries, each under its own licence:

- [TagLib](https://taglib.org), through the [CXXTagLib](https://github.com/sbooth/CXXTagLib) package, for reading and writing audio tags: LGPL 2.1 or MPL 1.1.
- [GRDB.swift](https://github.com/groue/GRDB.swift) for the catalogue database: MIT.
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) for reading and writing EPUB files and for zipping a book in several parts: MIT.

Their licence notices are in the app, under Help ▸ Acknowledgements.

It also owes a debt to [calibre](https://calibre-ebook.com) by Kovid Goyal, which has looked after people's ebook libraries for many years. VoxCarrel contains none of calibre's code, but it reads calibre libraries, writes the `metadata.opf` details file in the form calibre established, and, when calibre is installed, asks calibre's own converter to make an EPUB.

## Support

If VoxCarrel is useful to you, you can support its development:

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/K7Q12B3BHJ)

## Licence

VoxCarrel is free software, released under the [GNU Affero General Public License, version 3](LICENSE). You may use, study, change and share it; anything built from it must be shared under the same licence, including when it is offered to others over a network.

Copyright © 2026 Gem Global Ventures.
