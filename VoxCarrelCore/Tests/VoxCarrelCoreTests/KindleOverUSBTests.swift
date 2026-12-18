import Foundation
import Testing
@testable import VoxCarrelCore

/// A Kindle that speaks MTP only, as a few files under one storage. It answers each command
/// the way the owner's Paperwhite did on 15 Dec, and records what it was sent.
final class FakeMTPKindle: MTPTransport, @unchecked Sendable {
    struct Object { var parent: UInt32; var name: String; var isFolder: Bool; var data = Data() }
    var storages: [UInt32] = [0x0001_0001]
    var objects: [UInt32: Object] = [:]
    /// Each command as sent: its operation code and transaction id.
    var sent: [(op: UInt16, transaction: UInt32)] = []
    /// The largest piece one read hands back, so long data comes in several reads.
    var readSize = 64
    /// A command that is answered with this code instead.
    var refuse: [UInt16: UInt16] = [:]
    /// Reads fail from this command on, as when the cable is pulled.
    var stopAnsweringAt: UInt16?
    var isOpen = false
    /// What the device has still to send, a USB read at a time: a read never runs on
    /// from one container into the next, as on the wire.
    private var pending: [Data] = []

    func send(_ command: Data) throws {
        let op = command.mtp16(6), transaction = command.mtp32(8)
        sent.append((op, transaction))
        if op == stopAnsweringAt { throw MTPTransportError.stoppedAnswering }
        let params = stride(from: 12, to: command.count, by: 4).map { command.mtp32($0) }
        if let code = refuse[op] { return reply(code, transaction) }
        switch op {
        case 0x1001: data(Data("Amazon Kindle".utf8), op, transaction); reply(0x2001, transaction)
        case 0x1002:
            if isOpen { return reply(0x201E, transaction) }
            guard transaction == 0 else { return reply(0x201D, transaction) }
            isOpen = true; reply(0x2001, transaction)
        case 0x1003: isOpen = false; reply(0x2001, transaction)
        case 0x1004:
            var d = Data(); d.mtpAppend(UInt32(storages.count)); storages.forEach { d.mtpAppend($0) }
            data(d, op, transaction); reply(0x2001, transaction)
        case 0x1007:
            let parent = params[2] == 0xFFFF_FFFF ? 0 : params[2]
            let found = objects.filter { $0.value.parent == parent }.keys.sorted()
            var d = Data(); d.mtpAppend(UInt32(found.count)); found.forEach { d.mtpAppend($0) }
            data(d, op, transaction); reply(0x2001, transaction)
        case 0x1008:
            guard let o = objects[params[0]] else { return reply(0x2009, transaction) }
            var d = Data(count: 52)
            d.replaceSubrange(4..<6, with: withUnsafeBytes(of: (o.isFolder ? UInt16(0x3001) : 0x3000).littleEndian) { Data($0) })
            d.replaceSubrange(8..<12, with: withUnsafeBytes(of: UInt32(o.data.count).littleEndian) { Data($0) })
            let units = Array(o.name.utf16) + [0]
            d.append(UInt8(units.count)); units.forEach { d.mtpAppend($0) }
            data(d, op, transaction); reply(0x2001, transaction)
        case 0x1009:
            guard let o = objects[params[0]] else { return reply(0x2009, transaction) }
            data(o.data, op, transaction); reply(0x2001, transaction)
        default: reply(0x2005, transaction)
        }
    }

    func receive() throws -> Data {
        if let stop = stopAnsweringAt, sent.contains(where: { $0.op == stop }) { throw MTPTransportError.stoppedAnswering }
        guard !pending.isEmpty else { throw MTPTransportError.stoppedAnswering }
        return pending.removeFirst()
    }

    private func container(_ type: UInt16, _ code: UInt16, _ transaction: UInt32, _ payload: Data) -> Data {
        var d = Data(); d.mtpAppend(UInt32(12 + payload.count)); d.mtpAppend(type); d.mtpAppend(code); d.mtpAppend(transaction)
        return d + payload
    }
    private func queue(_ whole: Data) {
        var rest = whole
        while !rest.isEmpty { pending.append(Data(rest.prefix(readSize))); rest = Data(rest.dropFirst(readSize)) }
    }
    private func data(_ payload: Data, _ op: UInt16, _ transaction: UInt32) { queue(container(2, op, transaction, payload)) }
    private func reply(_ code: UInt16, _ transaction: UInt32) { queue(container(3, code, transaction, Data())) }

    /// A Kindle as the owner's was: a documents folder holding the clippings file, among others.
    static func withClippings(_ text: String, folder: String = "documents") -> FakeMTPKindle {
        let k = FakeMTPKindle()
        k.objects = [
            1: Object(parent: 0, name: "fonts", isFolder: true),
            2: Object(parent: 0, name: folder, isFolder: true),
            3: Object(parent: 0, name: "metadata.calibre", isFolder: false),
            4: Object(parent: 2, name: "Dune.azw3", isFolder: false, data: Data(count: 300)),
            5: Object(parent: 2, name: "My Clippings.txt", isFolder: false, data: Data(text.utf8)),
        ]
        return k
    }
}

@Suite struct KindleOverUSBTests {
    static let clippings = "\u{FEFF}Dune (Frank Herbert)\r\n- Your Highlight on page 4 | Location 61-62 | Added on Monday, 1 December 2026 10:00:00\r\n\r\nFear is the mind-killer.\r\n==========\r\n"

    /// MT1: the device's information and the session itself are asked for with transaction
    /// 0, as MTP has it; the Paperwhite refused the session otherwise.
    @Test func theSessionOpensWithTransactionZeroAndCountsFromOne() throws {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        _ = try KindleOverUSB.clippings(over: k)
        #expect(k.sent.prefix(2).map(\.transaction) == [0, 0])
        #expect(k.sent.prefix(2).map(\.op) == [0x1001, 0x1002])
        #expect(k.sent.dropFirst(2).map(\.transaction) == Array(1...UInt32(k.sent.count - 2)))
    }

    /// MT2: the file is found in the documents folder and read whole, over many reads.
    @Test func theClippingsFileIsReadWhole() throws {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        k.readSize = 16  // the header always in the first read, as with any real packet size
        let data = try KindleOverUSB.clippings(over: k)
        #expect(data == Data(Self.clippings.utf8))
        #expect(KindleClippings.looksLikeClippings(try #require(String(data: data, encoding: .utf8))))
    }

    /// MT3: only reading operations are sent, and the session is closed after.
    @Test func onlyReadingOperationsAreSentAndTheSessionIsClosed() throws {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        _ = try KindleOverUSB.clippings(over: k)
        let reading: Set<UInt16> = [0x1001, 0x1002, 0x1003, 0x1004, 0x1007, 0x1008, 0x1009]
        #expect(Set(k.sent.map(\.op)).isSubset(of: reading))
        #expect(k.sent.last?.op == 0x1003)
        #expect(!k.isOpen)
    }

    @Test func theFolderIsFoundInAnyCase() throws {
        let k = FakeMTPKindle.withClippings(Self.clippings, folder: "Documents")
        #expect(try KindleOverUSB.clippings(over: k) == Data(Self.clippings.utf8))
    }

    /// MT4: a session left open by an earlier reader is used as it is.
    @Test func aSessionAlreadyOpenIsUsed() throws {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        k.isOpen = true
        #expect(try KindleOverUSB.clippings(over: k) == Data(Self.clippings.utf8))
    }

    /// MT5: a locked Kindle shows no storage.
    @Test func aKindleWithNoStorageIsSaidToShowNoFiles() {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        k.storages = []
        #expect(throws: KindleOverUSBError.showsNoFiles) { try KindleOverUSB.clippings(over: k) }
    }

    @Test func aKindleWithNoClippingsFileSaysSo() {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        k.objects[5] = nil
        #expect(throws: KindleOverUSBError.noClippingsFile) { try KindleOverUSB.clippings(over: k) }
        let none = FakeMTPKindle.withClippings(Self.clippings)
        none.objects = [:]
        #expect(throws: KindleOverUSBError.noClippingsFile) { try KindleOverUSB.clippings(over: none) }
    }

    /// MT6: a Kindle that stops answering, as when the cable is pulled, is said to have.
    @Test func aKindleThatStopsAnsweringIsSaidToHave() {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        k.stopAnsweringAt = 0x1009
        #expect(throws: KindleOverUSBError.stoppedAnswering) { try KindleOverUSB.clippings(over: k) }
    }

    @Test func aRefusedOperationIsSaidToBeRefused() {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        k.refuse[0x1009] = 0x2002
        #expect(throws: KindleOverUSBError.refused(0x2002)) { try KindleOverUSB.clippings(over: k) }
    }

    /// Names are UTF-16 in MTP, so a name outside ASCII is read as it is.
    @Test func aNameOutsideASCIIIsRead() throws {
        let k = FakeMTPKindle.withClippings(Self.clippings)
        k.objects[6] = .init(parent: 2, name: "Café — notes.txt", isFolder: false)
        let session = try MTPSession(transport: k)
        let names = try session.handles(storage: 0x0001_0001, parent: 2).map { try session.objectInfo($0).name }
        #expect(names.contains("Café — notes.txt"))
    }

    /// MT8: Kindles that share a name are numbered, so a chooser can tell them apart;
    /// a name of its own is left as it is.
    @Test func kindlesWithTheSameNameAreNumbered() {
        let found = USBKindleReader.numbered([
            USBKindle(id: 7, name: "Kindle Paperwhite"), USBKindle(id: 3, name: "Kindle Scribe"),
            USBKindle(id: 9, name: "Kindle Paperwhite"),
        ])
        #expect(found.map(\.name) == ["Kindle Paperwhite (1)", "Kindle Scribe", "Kindle Paperwhite (2)"])
        #expect(found.map(\.id) == [7, 3, 9])
    }

    /// MT7: a real Kindle on USB, read only. Runs only when asked
    /// (`VOXCARREL_REAL_KINDLE=1 swift test --filter aRealKindle`), with one plugged in and unlocked.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VOXCARREL_REAL_KINDLE"] == "1"))
    func aRealKindleOnUSBIsFoundAndItsClippingsRead() throws {
        let reader = USBKindleReader()
        let kindle = try #require(reader.connectedKindles().first)
        print("Kindle on USB:", kindle.name)
        let data = try reader.readClippings(from: kindle)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(KindleClippings.looksLikeClippings(text))
        print("clippings:", data.count, "bytes,", KindleClippings.books(from: text).count, "books")
    }
}
