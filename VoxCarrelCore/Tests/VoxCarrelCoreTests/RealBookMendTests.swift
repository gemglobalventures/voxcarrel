import BookMend
import CryptoKit
import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// A real damaged audiobook, found, mended and put back. It is run by hand, in release, with
/// VOXCARREL_REAL_BOOKS naming a folder that holds a copy of "The Housemaid.m4b" (never a library):
///
///     VOXCARREL_REAL_BOOKS=<folder> swift test --package-path VoxCarrelCore -c release \
///         -Xswiftc -enable-testing --filter RealBookMendTests
///
/// The copy is cloned and the clone is worked on, so the copy is only read. Without the folder
/// the same steps are still taken, on a small file made in code.
@Suite(.serialized) struct RealBookMendTests {
    typealias F = LibraryFixture
    typealias M = MediaFixtures

    static let folder = ProcessInfo.processInfo.environment["VOXCARREL_REAL_BOOKS"]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

    @Test(.enabled(if: folder != nil, "set VOXCARREL_REAL_BOOKS to a folder with a copy of The Housemaid.m4b"))
    func AM42c_theHousemaidIsMendedAndPutBack() throws {
        let folder = try #require(Self.folder)
        // Not a folder that holds a library's catalogue, or the note that it is kept on the Mac.
        // A folder further down in a library is not told from any other: it is for whoever runs this.
        try #require(!CatalogueHome.isLibraryFolder(folder))
        try mendAndPutBack(folder.appendingPathComponent("The Housemaid.m4b"), damagedAt: 7 * 3600 + 6 * 60 + 38, packets: 11)
    }

    @Test func AM42d_theSameStepsHoldForAFileMadeInCode() throws {
        let f = try F()
        let file = f.inbox.appendingPathComponent("Made.m4b")
        try M.makeAAC(at: file, seconds: 20)
        try M.moveIndexToEnd(file)
        let first = 400
        try ListenThroughBookTests.damage(file, packets: Array(first..<(first + 11)))
        try mendAndPutBack(file, damagedAt: Double(first) * 1024 / 44_100, packets: 11)
    }

    /// Imports a clone of `source`, listens, mends its sound and index, and takes that back.
    private func mendAndPutBack(_ source: URL, damagedAt: Double, packets: Int) throws {
        let given = try #require(QuickFileStamp(of: source))
        let f = try F()
        defer { try? FileManager.default.removeItem(at: f.base) }
        let clone = f.inbox.appendingPathComponent(source.lastPathComponent)
        // On one APFS volume this is a clone: it takes no room and no time.
        try FileManager.default.copyItem(at: source, to: clone)

        let id = try f.importNew([clone], F.meta("Real Book", "Ann Author"))
        func row() throws -> BookFile { try #require(try f.store.files(bookId: id).first) }
        let file = f.store.url(for: try row())
        // The import writes the tags, so this is the file as the mend meets it.
        let before = try sha(file)
        try f.service.checkFiles()
        #expect(try row().checked?.findings.contains { $0.fault == .indexAtEnd } == true)

        let heard = try f.service.listenThrough(bookId: id)
        #expect(heard.damaged == [try row().id] && heard.notListened.isEmpty && !heard.stopped)
        let spans = try #require(try row().checked?.listen?.findings.first { $0.fault == .soundDamaged }?.spans)
        #expect(spans.count == 1 && spans.first?.packets?.count == packets)
        #expect(abs(try #require(spans.first).start - damagedAt) <= 1)
        #expect(try f.service.tidyFindings()[.audioDamaged] == [id])
        #expect(try f.service.tidyFindings()[.audioWorthReplacing] == nil)

        let report = try f.service.mendAudio(fileIds: [try #require(try row().id)], kinds: [.silence, .index])
        #expect(report.mended.first.map { Set($0.kinds) } == [.silence, .index] && report.refused.isEmpty)
        #expect(try sha(file) != before && MP4Audio(file).indexAtEnd == false)
        #expect(try ListenThrough.findings(for: file).findings.isEmpty)

        #expect(try f.service.undoLastReporting().leftMended.isEmpty)
        #expect(try sha(file) == before)
        // What was given was only read.
        #expect(QuickFileStamp(of: source) == given)
    }

    /// Read a piece at a time: a real book is hundreds of megabytes.
    private func sha(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let piece = try handle.read(upToCount: 1 << 22), !piece.isEmpty { hash.update(data: piece) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
