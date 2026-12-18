import Foundation
import IOKit
import IOUSBHost

/// Why the clippings file of a Kindle on USB could not be read.
public enum KindleOverUSBError: Error, Equatable {
    /// Another program holds the Kindle's MTP interface (calibre, say).
    case busy
    /// The Kindle shows no storage, as it does while it is locked.
    case showsNoFiles
    /// No `documents/My Clippings.txt`: the Kindle makes it with its first highlight.
    case noClippingsFile
    /// The Kindle stopped answering, or went away, part way.
    case stoppedAnswering
    /// The Kindle answered an operation with this MTP code instead of OK.
    case refused(UInt16)
}

/// Reads the clippings file off a Kindle that speaks MTP only (a Kindle Scribe, or a Kindle
/// from 2024 on), which shows no disk. Nothing is written to it.
public enum KindleOverUSB {
    public static let folder = "documents"

    /// The bytes of `documents/My Clippings.txt` on the Kindle at the other end of `transport`.
    /// The folder and the file are found in any case. The session is closed after.
    public static func clippings(over transport: any MTPTransport) throws -> Data {
        do {
            let session = try MTPSession(transport: transport)
            defer { session.close() }
            let storages = try session.storageIDs()
            guard !storages.isEmpty else { throw KindleOverUSBError.showsNoFiles }
            for storage in storages {
                for top in try session.handles(storage: storage, parent: nil) {
                    let info = try session.objectInfo(top)
                    guard info.isFolder, info.name.caseInsensitiveCompare(folder) == .orderedSame else { continue }
                    for inside in try session.handles(storage: storage, parent: top) {
                        let file = try session.objectInfo(inside)
                        if !file.isFolder, file.name.caseInsensitiveCompare(KindleClippings.fileName) == .orderedSame {
                            return try session.object(inside)
                        }
                    }
                }
            }
            throw KindleOverUSBError.noClippingsFile
        } catch let error as KindleOverUSBError {
            throw error
        } catch MTPError.refused(_, let code) {
            throw KindleOverUSBError.refused(code)
        } catch {
            throw KindleOverUSBError.stoppedAnswering
        }
    }
}

/// A Kindle on USB that speaks MTP: the registry's id for its interface, and the name it
/// is shown by (numbered when another has the same).
public struct USBKindle: Equatable, Sendable, Identifiable {
    public var id: UInt64
    public var name: String

    public init(id: UInt64, name: String) {
        self.id = id
        self.name = name
    }
}

/// Kindles on USB, as Import Highlights looks for them and reads one. Made-up ones stand in
/// for them in tests.
public protocol USBKindleReading: Sendable {
    /// The Kindles connected by USB that speak MTP, in the order macOS lists them.
    func connectedKindles() -> [USBKindle]
    func readClippings(from kindle: USBKindle) throws -> Data
}

/// The Kindles on this Mac's USB ports, found and read through Apple's IOUSBHost: no
/// driver, no outside library, and no rights beyond an ordinary program's.
public struct USBKindleReader: USBKindleReading {
    /// Amazon's USB vendor id.
    static let amazon = 0x1949

    public init() {}

    public func connectedKindles() -> [USBKindle] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, Self.matching(), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [USBKindle] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS {
                found.append(USBKindle(id: id, name: Self.name(of: service)))
            }
            IOObjectRelease(service)
        }
        return Self.numbered(found)
    }

    public func readClippings(from kindle: USBKindle) throws -> Data {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(kindle.id))
        guard service != 0 else { throw KindleOverUSBError.stoppedAnswering }
        defer { IOObjectRelease(service) }
        let transport: USBKindleTransport
        do { transport = try USBKindleTransport(service: service) } catch { throw KindleOverUSBError.busy }
        defer { transport.close() }
        return try KindleOverUSB.clippings(over: transport)
    }

    /// Kindles that share a name get "(1)", "(2)" and so on after it, in the order found;
    /// the rest keep theirs.
    public static func numbered(_ kindles: [USBKindle]) -> [USBKindle] {
        var counts: [String: Int] = [:]
        kindles.forEach { counts[$0.name, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return kindles.map { kindle in
            guard counts[kindle.name, default: 0] > 1 else { return kindle }
            seen[kindle.name, default: 0] += 1
            return USBKindle(id: kindle.id, name: "\(kindle.name) (\(seen[kindle.name]!))")
        }
    }

    /// The product name of the device the interface belongs to, or "Kindle".
    private static func name(of service: io_service_t) -> String {
        var device: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &device) == KERN_SUCCESS else { return "Kindle" }
        defer { IOObjectRelease(device) }
        let name = IORegistryEntryCreateCFProperty(device, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        return name?.isEmpty == false ? name! : "Kindle"
    }

    /// A Kindle's MTP interface: Amazon's, of the vendor's own class and subclass (255;
    /// matching on the class alone finds nothing).
    private static func matching() -> CFMutableDictionary {
        IOUSBHostInterface.__createMatchingDictionary(
            withVendorID: NSNumber(value: amazon), productID: nil, bcdDevice: nil, interfaceNumber: nil,
            configurationValue: nil, interfaceClass: 255, interfaceSubclass: 255, interfaceProtocol: nil,
            speed: nil, productIDArray: nil
        ).takeRetainedValue()
    }
}

/// MTP over a Kindle's USB interface: commands out on the bulk pipe out, everything back on
/// the bulk pipe in. Every read gives up after a while, so a Kindle that stops answering
/// cannot hold the app.
final class USBKindleTransport: MTPTransport {
    private let interface: IOUSBHostInterface
    private let bulkIn: IOUSBHostPipe
    private let bulkOut: IOUSBHostPipe
    static let readSize = 512 * 1024
    static let timeout: TimeInterval = 10

    init(service: io_service_t) throws {
        interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
        var found: (in: IOUSBHostPipe?, out: IOUSBHostPipe?) = (nil, nil)
        for address in 1..<16 {
            if found.in == nil, let pipe = try? interface.copyPipe(withAddress: address | 0x80), Self.isBulk(pipe) { found.in = pipe }
            if found.out == nil, let pipe = try? interface.copyPipe(withAddress: address), Self.isBulk(pipe) { found.out = pipe }
        }
        guard let bulkIn = found.in, let bulkOut = found.out else {
            interface.destroy()
            throw MTPTransportError.stoppedAnswering
        }
        self.bulkIn = bulkIn
        self.bulkOut = bulkOut
    }

    func close() { interface.destroy() }

    func send(_ command: Data) throws {
        var sent = 0
        do {
            try bulkOut.__sendIORequest(with: NSMutableData(data: command), bytesTransferred: &sent, completionTimeout: Self.timeout)
        } catch { throw MTPTransportError.stoppedAnswering }
    }

    func receive() throws -> Data {
        guard let buffer = NSMutableData(length: Self.readSize) else { throw MTPTransportError.stoppedAnswering }
        var read = 0
        do {
            try bulkIn.__sendIORequest(with: buffer, bytesTransferred: &read, completionTimeout: Self.timeout)
        } catch { throw MTPTransportError.stoppedAnswering }
        return Data(bytes: buffer.bytes, count: read)
    }

    private static func isBulk(_ pipe: IOUSBHostPipe) -> Bool {
        pipe.originalDescriptors.pointee.descriptor.bmAttributes & 3 == 2
    }
}
