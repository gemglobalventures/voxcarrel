# VoxCarrel

**A native Mac app for managing your personal library of audiobooks, ebooks, and comics.**

A modern replacement for Calibre that treats audiobooks and ebooks as equals, with comics and manga beside them, and **one entry per book** regardless of how many formats you own it in.

[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple)](https://github.com/gemglobalventures/voxcarrel/releases)
[![Latest Release](https://img.shields.io/github/v/release/gemglobalventures/voxcarrel?label=release)](https://github.com/gemglobalventures/voxcarrel/releases)
[![Licence: AGPL v3](https://img.shields.io/badge/licence-AGPL--3.0-blue.svg)](LICENSE)
[![Website](https://img.shields.io/badge/web-voxcarrel.com-4c1)](https://voxcarrel.com)

[Install](#install) · [Features](#features) · [What It Doesn't Do](#what-it-does-not-do) · [Privacy](#online-lookup-and-privacy) · [Build from Source](#building-from-source)

---

VoxCarrel organizes your files into a tidy folder layout, writes metadata and covers directly into the files, and looks books up online. It manages files you already own; it is not a store or a downloader.

> **Version 1.3:** Everything described below works today, verified by ~5,000 automated tests and benchmarked on a 10,000-book library. Signed and notarized by Apple, with built-in auto-updates. Start with the built-in **Demo Library**, then import your own books by copy (with 20-step undo) until you trust it.

[![A 30-second demo: a folder of 130 loose files is dropped on VoxCarrel, reviewed, and becomes a sorted library with covers](Screenshots/demo.jpg)](https://voxcarrel.com/)

**[Watch the 30-second demo](https://voxcarrel.com/)**: a folder of 130 loose files, dropped in, reviewed, and sorted with covers.

![The library as a cover grid, with series shown as stacks of covers, and the page of the book that is selected: its cover, rating, description and reading dates](Screenshots/library-grid.webp)

**A page for every book:** its cover, rating, description, files and highlights, with Listen and Read at the top.

| | |
|---|---|
| ![Audiobook Faults, listing three audiobooks whose files are put together wrongly, with the details of one saying its parts are out of order and a button to put them in order](Screenshots/check-files.webp) | ![Statistics for 2026: nine books, 51 hours, a chart of books by month, and the genres and authors read most](Screenshots/statistics.webp) |
| **Check Files:** finds audiobooks with faults, and says what is wrong. | **Statistics:** your year of reading and listening. |
| ![The library as a list, with a series opened to show its books in order](Screenshots/library-list.webp) | ![A book's details open for editing, with title, author, series, genres, tags and rating](Screenshots/edit-form.webp) |
| **List view:** series expand in reading order. | **Edit:** changes write straight into your files. |
| ![Up Next, with books in progress, the next book of a series, and one that is missing](Screenshots/up-next.webp) | ![Missing Books, listing the books each series lacks](Screenshots/missing-books.webp) |
| **Up Next:** what you're reading and what follows. | **Missing Books:** spot gaps in every series. |
| ![The import sheet, reviewing books before anything moves](Screenshots/import-review.webp) | ![The import sheet offering to add audio to a book already in the library](Screenshots/import-joins.webp) |
| **Review sheet:** nothing moves until you approve. | **Smart matching:** audio joins an existing ebook. |

*Screenshots show public domain editions from [Standard Ebooks](https://standardebooks.org) and recordings from [LibriVox](https://librivox.org).*

---

## Why VoxCarrel?

- **One entry per book.** Your audiobook, EPUB, companion PDF, and Audible/Kindle ownership live under a single book, not four duplicates.
- **Tidy files, no lock-in.** Organizes folders your way, embeds metadata and covers into files, and writes standard `metadata.opf` (Calibre) and `metadata.json` (Audiobookshelf) sidecars.
- **Safe by default.** Every import goes through a review sheet, and the last 20 operations (including file moves and merges) can be undone (`⌥⌘Z`).
- **Your whole library in one place.** Local files alongside what you own on Audible and Kindle, bought from Libro.fm, or hold on Libby, Kobo, Apple Books and other places.
- **Highlights attached to books.** Pull from Readwise, Kindle `My Clippings.txt`, Kobo, and Audible, then export to Markdown, [Obsidian](https://obsidian.md), or [Bear](https://bear.app).
- **Local and private.** Just a folder and SQLite database on your Mac. Nothing leaves your machine until you ask.

---

## Install

Requires **macOS 15 or later** (Apple silicon and Intel).

**Via Homebrew:**
```bash
brew install --cask gemglobalventures/tap/voxcarrel
```

**Or direct download:**
1. Download the latest **[VoxCarrel.dmg](https://github.com/gemglobalventures/voxcarrel/releases/download/updates/VoxCarrel.dmg)** (or browse all versions on [Releases](https://github.com/gemglobalventures/voxcarrel/releases)).
2. Drag **VoxCarrel** into **Applications** and open it.

**Try it risk-free:** Choose **Try a Demo Library** on the welcome screen (or **Help ▸ Open Demo Library**) to explore 12 public-domain books without touching your own files. A line above the demo's books has one button back to your own library, or to start one.

<details>
<summary>Release notes, updates &amp; troubleshooting</summary>

- **Code signing:** Version 0.1.20+ is signed with an Apple Developer ID and notarized by Apple. Earlier unsigned builds update themselves to the signed release automatically while keeping linked accounts.
- **Stay notified:** Click **Watch ▸ Custom ▸ Releases** on this repo, subscribe to the [Atom feed](https://github.com/gemglobalventures/voxcarrel/releases.atom), or rely on the app's built-in updater.
- **Official vs. self-built:** The official DMG/Homebrew build includes the auto-updater and a few additions not in this repository. Self-built binaries have neither and are never overwritten.
- **Found a bug?** Open an [issue](https://github.com/gemglobalventures/voxcarrel/issues) and attach the zip from **Help ▸ Export Diagnostics** (strips book/author/file names by default).
- **Roadmap &amp; guide:** Visit [voxcarrel.com](https://voxcarrel.com) for a walkthrough of what to try first.

</details>

---

## Features

### Importing & Library Migration
- **Audiobooks & ebooks:** Import M4B, M4A, MP3 (including multi-file folders as one book), EPUB, and PDF by move, copy, or reference-in-place. Older formats (MOBI, AZW3, AZW, PRC, DjVu, FB2, LIT, CHM) are filed untouched and can be converted to EPUB via Calibre's converter.
- **Comics & manga:** Imports CBZ, CBR, and CB7 using `ComicInfo.xml` (or filenames) with the first page as cover, filed in standard comic layout (`Comics/Saga (2012)/Saga (2012) #003.cbz`) without modifying archives.
- **One-step Calibre migration:** Copies books, covers, series, tags, ratings, dates, and custom columns (mapped to VoxCarrel custom fields, tags, ratings, or read status) without touching your original Calibre library.
- **Try your Calibre library first:** **Try Your Calibre Library…** on the welcome screen catalogues a Calibre library where it is, with nothing in it moved, copied or changed. Keep the result as your library in a folder you choose, or stop and nothing is left behind.
- **Watch folders:** Point at `Downloads` or any folder; new files wait in an Inbox until you review them.
- **Audible & Kindle libraries:** Link your Amazon account to see the books you own there alongside local files. Books you already have are marked, not added twice.
- **Libro.fm:** **File ▸ Import From ▸ Libro.fm File…** reads the list saved from your Libro.fm Library page: books you have are marked as bought there (with their ISBNs), the rest are added as entries, and you see the counts first. DRM-free audio downloaded from Libro.fm imports like any other file and is marked as bought there automatically.
- **Audiobookshelf:** **File ▸ Import From ▸ Audiobookshelf…** signs in to your own server, lists its books against your library, and brings in the ones you lack with their files, details and covers. What you have heard comes with them: started and finished status with their dates, your bookmarks, and where you had got to, kept as highlights at their times. Run it again any time: nothing is brought in twice, and nothing on the server is changed.
- **Books held anywhere else:** Use **Also Held On…** in the inspector to mark a book as held, or **Book ▸ Add Book Held Elsewhere…** to add one you have no files of, on Apple Books, Google Play Books, Kobo, Nook, Chirp, Everand, Spotify, Libby, Hoopla, BorrowBox, cloudLibrary, or a place you name: purchased, included with a subscription, borrowed until a date, or saved. VoxCarrel signs in to none of these; it records what you tell it.
- **Books from a list:** **File ▸ Import From ▸ List File…** reads any CSV with a `Title` column (optionally `Author`, `Series`, `Number`, `ISBN`, `Format`, `Place`, `How`), or a Goodreads export, asks where those books are held, and shows what would be marked and added before anything changes. Handy for completing a series from books you keep in other apps.

<details>
<summary>More importing details (deduplication, iCloud, upgrade swaps)</summary>

- **Smart deduplication:** Detects duplicates by audio/text content regardless of tags, merges multi-format books into one entry, and collapses disc subfolders automatically.
- **Better-copy swaps:** When higher-quality audio or an EPUB (replacing a MOBI) arrives, the review sheet compares them side-by-side and swaps files while preserving highlights, tags, series, and read status.
- **Messy metadata cleanup:** Falls back to filenames (including Audible IDs) when tags are sparse, and ignores junk PDF titles like `"Microsoft Word - draft.doc"`.
- **iCloud-aware:** Files offloaded to iCloud are not downloaded until you import them.
- **Add now, consolidate later:** Import in place without moving files, then use **Tidy** and **Book ▸ Bring into the Library** whenever you're ready.

</details>

### Organizing & Maintenance
- **Flexible folder layouts:** Defaults to `Author/Series/Title` or any custom pattern. Preview every move before re-filing the whole library in one undoable step.
- **Linked editions:** Keep translations, alternate narrators, or dramatisations as separate folders (`Dune (German)`, `Dune (read by Scott Brick)`) linked under one row or cover stack.
- **Tidy dashboard:** Automatically surfaces missing metadata, small covers, series gaps, duplicate numbering, author spelling variants, `(Unabridged)` title noise, unmerged formats, and unlinked editions.
- **Custom fields & curated genres:** Define your own fields (translator, source, date read, series, ratings) as sortable list columns, smart shelf rules and search terms, and map messy tags onto your own clean genre list.
- **NAS & external drive support:** Keep the catalogue and covers on your Mac while books live on an external drive or NAS. Browse and edit offline; file writes queue until the drive reconnects.
- **Hidden books:** Lock selected titles behind Touch ID or your Mac password.
- **Automatic backups & health checks:** Daily catalogue snapshots (14 retained, plus pre-merge/refile backups) and integrity checks at launch.
- **Command palette:** Press ⌘K and type: the commands that apply now, every place in the sidebar (shelves, series, authors, narrators, genres, Tidy lists) and every book by title or author. Return runs the command, goes to the place or selects the book.
- **Quick Look:** Press Space on a selected book, or choose **Book ▸ Quick Look** (⌘Y), to see its file without opening another app: an audiobook plays in the panel, a PDF shows its pages, and an EPUB shows its cover and details. With several books selected, the arrow keys move between them.
- **Book Passport:** **Book ▸ Passport…** shows everything the library knows of one book on one page: its number in your library, a dated history (when it was added, bought or borrowed, started and finished, merged), and its editions, formats, people, identifiers, series and the places you hold it. Editions linked as one work share a passport. It only reads your catalogue; nothing is sent anywhere.
- **Check Files:** **Library ▸ Check Files…** opens every audio file and EPUB and lists what is wrong: audio that is empty, cut short or will not open, a long audiobook with no chapters, a file whose sound or text has changed since it came in, and EPUBs packed or declared in ways other readers trip over. A file is read once and again only when it changes. **Repair** beside an EPUB mends what can be mended without changing anything a reader sees, and sends the file as it was to the Trash. It also says when an audiobook's index is at the end of its file, when the length it states is wrong, when its chapters are broken or its two chapter lists disagree, and when the parts of a book differ in format, are out of order, are missing or are there twice. Finding all of this is free. Check Files itself changes no file. It is built on [BookMend](https://github.com/gvdb-dev/bookmend), which is free and open source.
- **Mending audiobooks (VoxCarrel Pro):** Buttons in a book's details mend what Check Files found: the index, the length, the chapters and the order of the parts are put right, and Undo takes each of them back. M4B and M4A parts that differ in format can be re-encoded; that cannot be undone, so you are asked first, and the originals go to the Trash, or stay beside the new files on a drive that has none. An audiobook that freezes or skips at the same spot in every player usually has damaged sound, which only listening through it finds: **Book ▸ Listen Through for Damage** says where it is, and mending fills it with silence of the same length, so no chapter moves. The words are still lost, and the book's details go on saying where. Books damaged in many places, or for long, are listed under Tidy as Worth Replacing, and stay there after the mend until their file is replaced. Without Pro, the free `bookmend` command can listen and mend too.
- **Zero lock-in:** Maintains `metadata.opf` beside every book and `metadata.json` beside every audiobook for drop-in compatibility with Calibre and **Audiobookshelf**.

### Metadata, Series & Discovery
- **Online lookup:** Fetch metadata and covers from **Open Library**, **Audible** (multi-region), and optionally **Library of Congress**. Comics look up via **Grand Comics Database** and **Metron**.
- **Audio & ebook inspection:** View audiobook chapters, measure/repair inaccurate MP3 duration headers, count EPUB words/pages, and generate clean typographic covers for coverless books.
- **Series & missing books:** Group series in order across local files, Audible, and Kindle, and check **Audible**, **[Hardcover](https://hardcover.app)** (once connected) or **Wikidata** to reveal books you're missing. Books are matched to a series list by ISBN first, then by title and author.
- **Up Next & smart shelves:** Automatically queues in-progress reads and the next book in started series, plus live-updating smart shelves (e.g., *unread audiobooks under 6 hours*). A rule can say "not" (*genre is not Horror*), and one finds the books with no description for Look Up to fill in.
- **Author & narrator pages:** Totals, listening hours, completion stats, and one-click global renaming to merge spelling variants.

### Reading History, Statistics & People
- **Reading history:** **File ▸ Import From ▸ Reading History…** takes your Goodreads or StoryGraph export and adds the dates you read your books, your ratings and page counts, and puts the books you want to read that you own in Up Next. You see every change first, ratings and dates you already have are never replaced, and **Edit ▸ Undo** takes it all back. Books you don't have are listed, not added.
- **Readwise Books:** sign in to Readwise under **Settings ▸ Accounts**, then **File ▸ Import From ▸ Readwise Books…** brings back the dates you finished, your ratings, your shelves and your reading sessions. You see every change first, and **Edit ▸ Undo** takes it all back. The time you spent is then shown on each book and, month by month, in Statistics. Nothing is sent to Readwise Books.
- **Every reading kept:** Each book has a Read list in the inspector, so a book read twice counts twice. Dates can be changed or marked unknown.
- **Did not finish:** A fourth status beside Unread, In Progress and Finished. A book you gave up on leaves Up Next, and nothing after it in its series is suggested.
- **Statistics:** A year or all time at a glance: books read and listened to, the longest and shortest, five-star books, books by month, by genre, author, narrator and form, and your library as it stands. Every figure opens the books behind it. Worked out on your Mac, and can be turned off in Settings.
- **Library card:** **File ▸ Make a Library Card…** draws a 1600 × 900 PNG of your year or your library, with a few figures and five covers, to copy, save or share.
- **Quill, badges & a goal:** Quill, the raven from Gleeman, tells you an odd fact about your year. Eleven badges to earn, and a goal of books a year with a ring that counts toward it.
- **People:** **Settings ▸ People** adds everyone who reads or listens from the library. Each reading belongs to someone, a history can be imported for someone else without touching your own books, and Statistics, the card, badges and goal can be shown for each person or for everyone. Nothing about a person leaves your Mac.

### Highlights, Sync & Devices
- **Highlights hub:** Import from **Readwise**, **Audible**, **Kindle** (`My Clippings.txt`, read straight off a Kindle Scribe or a 2024-or-later Kindle over USB, which show no disk on a Mac), and **Kobo** (directly from the device, offline), deduplicated automatically. Optionally search inside highlights, and export to Markdown, **Obsidian**, or **Bear**.
- **Two-way [Hardcover](https://hardcover.app) sync:** Review a diff of status, ratings, dates, and progress before applying changes. Choose specific books, non-hidden books, or all books.
- **Send to Phone & Kindle:** Send audiobooks (plus optional EPUB/PDF companions) via AirDrop, generate a local QR code for **[BookPlayer](https://github.com/TortugaPower/BookPlayer)**, or hand ebooks to Amazon's Send to Kindle app/email.

---

## What It Does Not Do

- **No built-in reader or player:** Opening a book hands it to your preferred macOS reader or audio player.
- **No DRM handling:** Does not open or strip protection from `.aax`/`.aaxc` or protected Kindle files (instead, those libraries are listed alongside your local files).
- **No downloading & no stored passwords:** VoxCarrel never sees your passwords. Account links use Amazon's or Hardcover's own browser sign-in pages, and hidden-book unlocks use macOS Touch ID/password directly.

---

## First Run on Real Books

1. Create a new, empty library folder **outside** cloud-synced folders like iCloud Drive or Dropbox (the live SQLite database should not be synced while open, and one library should not be opened on two Macs simultaneously).
2. Import a small batch first with **"Copy files, leave originals in place"** checked.
3. Verify the folder layout (`Settings ▸ General ▸ Folder Layout`) and metadata. Remember **`⌥⌘Z` (Undo)** reverses up to 20 operations, files and all.

---

## Roadmap

What is planned, and in what order, is in [ROADMAP.md](ROADMAP.md).

Have a real-world library edge case or feature idea? [Open an issue](https://github.com/gemglobalventures/voxcarrel/issues).

---

## Online Lookup and Privacy

- **Zero telemetry:** Nothing is sent anywhere until you explicitly click Look Up, Check Series, or sync an account.
- **Per-source control:** Every lookup service can be toggled off in **Settings ▸ Lookup** and will never be contacted.
- **Local credentials:** Account tokens and device keys stay on your Mac (macOS Keychain for signed builds).
- **Encrypted by default:** All external services use HTTPS except Library of Congress (off by default) and local-network Send to Phone QR links.

<details>
<summary>Full per-service data &amp; privacy breakdown</summary>

| Service | Default | Data Sent | Notes |
|---|---|---|---|
| **Open Library & Audible** | On | Title, author, narrator, ISBN, or Audible ID | Encrypted. Audible search is unofficial and may change. |
| **Wikidata** | On (fallback) | Series name (or one book title) | Used for Check Series when Audible or Hardcover has no list, or you choose it. |
| **Grand Comics Database** | Off | Series name and issue number | Comics only; no account required; no covers fetched. |
| **Metron** | Off | Series name, issue number, start year + your API token | Comics only; fetches covers; never contacted if token is removed. |
| **Library of Congress** | Off | Title, author, or ISBN | **Unencrypted HTTP** (the only unencrypted external service). |
| **Demo Library** | On demand | None | Downloads one ~8 MB archive from GitHub Releases; verified against expected hash. |
| **Send to Phone (QR)** | On demand | Single chosen book over LAN | Unencrypted HTTP on your local network only; expires after 10 min or 1 download. |
| **Audible & Kindle Link** | Opt-in | Browser sign-in on Amazon; reads library lists & covers | Registers an Audible device (removable via Unlink or Amazon Content & Devices). Kindle uses a temporary web-reader session (not stored) and is unofficial. Read-only. |
| **Readwise** | Opt-in | Signing in on Readwise's page, or your access token (both kept on this Mac) | Read-only: your highlights, and your reading in Readwise Books. |
| **Hardcover** | Opt-in | Browser OAuth; ISBN/Audible ID or title/author; a series name for Check Series | Writes status, rating, dates, and progress only for chosen books after you click Apply. Check Series sends the series' name and nothing else of your library. Self-built apps require your own Hardcover client ID in Settings. |
| **Audiobookshelf import** | On demand | Your sign-in, to the server address you type | Read-only: nothing on the server is changed. The password is used once and not kept; no token or key is stored. A server reached by plain `http` on your own network gets the sign-in unencrypted. |
| **Reading history, Statistics & People** | Never contacted | None | The export is a file you save yourself and is only read; figures and the library card are worked out on your Mac. |
| **Libro.fm & other places a book is held** | Never contacted | None | The Libro.fm list is a file you save yourself and is only read; everything else is what you enter by hand. |

</details>

---

## Building from Source

Requires **macOS 15+** and **Swift 6** (Xcode 16+). No `.xcodeproj`: open `Package.swift` directly in Xcode.

### Project Layout
- `VoxCarrelCore/`: the UI-free engine for scanning, filing, tagging, the catalogue database, and online lookup.
- `VoxCarrelApp/`: `VoxCarrelAppCore` (headless view models/state), `VoxCarrelUI` (pure SwiftUI views), and `VoxCarrel` (executable).

### Build & Test
```bash
# Build release app -> VoxCarrelApp/build/VoxCarrel.app (pass `debug` for debug build)
VoxCarrelApp/Scripts/build-app.sh

# Run full test suite (debug + release; offline, uses recorded fixtures & loopback)
VoxCarrelApp/Scripts/test-all.sh

# Smoke test: builds, launches against a temp demo library, verifies stability, quits
VoxCarrelApp/Scripts/smoke-launch.sh
```

### Generate a Custom Demo Library (CLI)
Run from `VoxCarrelApp/` to test with synthetic libraries (e.g., 10,000 books):
```bash
swift run voxcarrel-demo library ~/VoxCarrelDemo/Library --count 10000
swift run voxcarrel-demo inbox ~/VoxCarrelDemo/Inbox
open build/VoxCarrel.app --args -libraryPath ~/VoxCarrelDemo/Library
```

---

## Contributing

Bug reports, real-library feedback, and PRs are welcome. Please open an issue before starting anything larger than a small fix.

Code contributions require signing the [Contributor Licence Agreement](https://gist.github.com/gemglobalventures/b4a6b846ea644b32fcfccd23dd57ee3e) (via a PR comment). You retain copyright; Gem Global Ventures Pte Ltd may distribute under AGPL and other licences and commits to publishing every release containing your work in full under the AGPL.

## Acknowledgements

Built with [TagLib](https://taglib.org) (via [CXXTagLib](https://github.com/sbooth/CXXTagLib), LGPL 2.1 / MPL 1.1), [GRDB.swift](https://github.com/groue/GRDB.swift) (MIT), [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) (MIT), and [BookMend](https://github.com/gvdb-dev/bookmend) (Apache 2.0). Full notices are under **Help ▸ Acknowledgements**.

Indebted to [calibre](https://calibre-ebook.com) by Kovid Goyal. VoxCarrel contains none of calibre's code, but reads calibre libraries, writes `metadata.opf`, and delegates optional format conversion to calibre when installed.

## Support & Licence

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/K7Q12B3BHJ)

<a href="https://alternativeto.net/software/voxcarrel/about/"><picture><source media="(prefers-color-scheme: dark)" srcset="https://voxcarrel.com/alternativeto-dark.svg"><img src="https://voxcarrel.com/alternativeto-light.svg" alt="VoxCarrel on AlternativeTo" width="171" height="58"></picture></a>

Released under the [GNU Affero General Public License v3.0](LICENSE). Copyright © 2026 Gem Global Ventures.
