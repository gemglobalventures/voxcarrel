import Foundation
import Testing
@testable import VoxCarrelCore

@Suite struct FileCopyTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voxcarrel-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func attribute(_ name: String, of url: URL) -> String? {
        var value = [UInt8](repeating: 0, count: 64)
        let length = getxattr(url.path, name, &value, value.count, 0, 0)
        return length >= 0 ? String(decoding: value.prefix(length), as: UTF8.self) : nil
    }

    @Test func aCopyRefusedForWantOfPermissionIsMadeOfWhatIsTaken() throws {
        let fm = FileManager.default
        let folder = try folder()
        defer { try? fm.removeItem(at: folder) }
        let from = folder.appendingPathComponent("a.mp3"), to = folder.appendingPathComponent("b.mp3")
        try Data(repeating: 7, count: 5000).write(to: from)
        #expect(setxattr(from.path, "com.example.kept", "yes", 3, 0, 0) == 0)
        let date = Date(timeIntervalSince1970: 1_500_000_000)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: from.path)

        // As a share that refuses an attribute does: something is begun, then refused.
        try fm.copyFile(at: from, to: to) { _, to in
            try Data(repeating: 1, count: 10).write(to: to)
            throw CocoaError(.fileWriteNoPermission)
        }

        #expect(try Data(contentsOf: to) == Data(repeating: 7, count: 5000))
        #expect(try fm.attributesOfItem(atPath: to.path)[.modificationDate] as? Date == date)
        #expect(attribute("com.example.kept", of: to) == "yes")
        #expect(try Data(contentsOf: from) == Data(repeating: 7, count: 5000))
    }

    @Test func anyOtherFailureIsGivenBackAndNothingIsMade() throws {
        let fm = FileManager.default
        let folder = try folder()
        defer { try? fm.removeItem(at: folder) }
        let from = folder.appendingPathComponent("a.mp3"), to = folder.appendingPathComponent("b.mp3")
        try Data(repeating: 7, count: 5000).write(to: from)

        #expect(throws: CocoaError.self) {
            try fm.copyFile(at: from, to: to) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(!fm.fileExists(atPath: to.path))
        // A destination that is there already is never written over.
        try Data("mine".utf8).write(to: to)
        #expect(throws: (any Error).self) { try fm.copyFile(at: from, to: to) }
        #expect(try Data(contentsOf: to) == Data("mine".utf8))
    }
}
