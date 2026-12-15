import Foundation

/// What carries MTP to a device and back: a command sent, and whatever the device has to
/// say read a piece at a time. The real one is the USB interface (`USBKindleTransport`);
/// tests use a made-up device.
public protocol MTPTransport: AnyObject {
    func send(_ command: Data) throws
    /// The next piece the device sends. Throws rather than waits for ever.
    func receive() throws -> Data
}

public enum MTPTransportError: Error, Equatable {
    /// Nothing came back in time, or the device went away.
    case stoppedAnswering
}

public enum MTPError: Error, Equatable {
    /// The device answered an operation with this code instead of OK.
    case refused(operation: UInt16, code: UInt16)
    /// What came back was not MTP.
    case garbled
}

/// A reading session with an MTP device, as a Kindle that shows no disk speaks it. Only
/// operations that read are offered here: nothing is ever written to the device.
public final class MTPSession {
    public struct ObjectInfo: Equatable {
        public var name: String
        public var isFolder: Bool
        public var size: UInt32
    }

    static let ok: UInt16 = 0x2001
    static let sessionAlreadyOpen: UInt16 = 0x201E

    private let transport: any MTPTransport
    private var transaction: UInt32 = 0

    /// Asks the device who it is, then opens a session (both with transaction 0, as MTP
    /// has it). A session the device already has open is used as it is.
    public init(transport: any MTPTransport) throws {
        self.transport = transport
        _ = try operation(0x1001, beforeSession: true)
        do {
            _ = try operation(0x1002, [1], beforeSession: true)
        } catch MTPError.refused(_, Self.sessionAlreadyOpen) {}
    }

    /// Closes the session. A device that does not answer is let go all the same.
    public func close() {
        _ = try? operation(0x1003)
    }

    public func storageIDs() throws -> [UInt32] {
        try Self.list(operation(0x1004))
    }

    /// The objects in a folder, or at the top of the storage when `parent` is nil.
    public func handles(storage: UInt32, parent: UInt32?) throws -> [UInt32] {
        try Self.list(operation(0x1007, [storage, 0, parent ?? 0xFFFF_FFFF]))
    }

    public func objectInfo(_ handle: UInt32) throws -> ObjectInfo {
        let d = try operation(0x1008, [handle])
        guard d.count >= 53 else { throw MTPError.garbled }
        return ObjectInfo(name: try Self.string(d, at: 52), isFolder: d.mtp16(4) == 0x3001, size: d.mtp32(8))
    }

    public func object(_ handle: UInt32) throws -> Data {
        try operation(0x1009, [handle])
    }

    /// One operation: the command, then the data the device sends, if any, then its
    /// answer. Returns the data, without its header.
    private func operation(_ code: UInt16, _ params: [UInt32] = [], beforeSession: Bool = false) throws -> Data {
        let id: UInt32
        if beforeSession { id = 0 } else { transaction += 1; id = transaction }
        var command = Data()
        command.mtpAppend(UInt32(12 + 4 * params.count)); command.mtpAppend(UInt16(1))
        command.mtpAppend(code); command.mtpAppend(id)
        params.forEach { command.mtpAppend($0) }
        try transport.send(command)

        var payload = Data()
        while true {
            var piece = try transport.receive()
            guard piece.count >= 12 else { continue }  // a zero-length packet closing the data
            let length = Int(piece.mtp32(0)), type = piece.mtp16(4)
            switch type {
            case 2:
                payload = piece.subdata(in: 12..<piece.count)
                while payload.count + 12 < length {
                    piece = try transport.receive()
                    payload.append(piece)
                }
                if payload.count + 12 > length { payload = payload.prefix(length - 12) }
            case 3:
                let answer = piece.mtp16(6)
                guard answer == Self.ok else { throw MTPError.refused(operation: code, code: answer) }
                return payload
            default:
                throw MTPError.garbled
            }
        }
    }

    private static func list(_ d: Data) throws -> [UInt32] {
        guard d.count >= 4 else { throw MTPError.garbled }
        let count = Int(d.mtp32(0))
        guard d.count >= 4 + 4 * count else { throw MTPError.garbled }
        return (0..<count).map { d.mtp32(4 + 4 * $0) }
    }

    /// An MTP string: a count of UTF-16 units, the closing nul among them, then the units.
    private static func string(_ d: Data, at offset: Int) throws -> String {
        let count = Int(d[d.startIndex + offset])
        guard count > 0 else { return "" }
        guard d.count >= offset + 1 + 2 * count else { throw MTPError.garbled }
        let units = (0..<(count - 1)).map { d.mtp16(offset + 1 + 2 * $0) }
        return String(decoding: units, as: UTF16.self)
    }
}

/// Little-endian numbers, as MTP carries them.
extension Data {
    func mtp16(_ offset: Int) -> UInt16 {
        let i = startIndex + offset
        return UInt16(self[i]) | UInt16(self[i + 1]) << 8
    }

    func mtp32(_ offset: Int) -> UInt32 {
        UInt32(mtp16(offset)) | UInt32(mtp16(offset + 2)) << 16
    }

    mutating func mtpAppend(_ value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func mtpAppend(_ value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
