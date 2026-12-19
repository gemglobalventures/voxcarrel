import Foundation
import Testing
@testable import VoxCarrelCore

/// DP1–DP6: a drive that does not answer is not waited for.
@Suite struct DriveProbeTests {
    /// Counts the questions asked, and holds each one until it is let go.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private let open = DispatchSemaphore(value: 0)
        var held = false
        var asked: Int { lock.withLock { count } }
        func ask() {
            lock.withLock { count += 1 }
            if held { open.wait() }
        }
        func letGo() { open.signal() }
    }

    @Test func DP1_theDriveOfAPath() {
        #expect(DriveProbe.drive(of: "/Volumes/Shelf/books/a.m4b") == "/Volumes/Shelf")
        #expect(DriveProbe.drive(of: "/Volumes/Shelf") == "/Volumes/Shelf")
        #expect(DriveProbe.drive(of: "/Users/someone/Books/a.m4b") == nil)
        #expect(DriveProbe.drive(of: "/Volumes") == nil)
    }

    @Test func DP2_thisMacsOwnDiskIsNeverAsked() {
        let gate = Gate()
        let probe = DriveProbe(ask: { _ in gate.ask() })
        #expect(probe.answers(path: "/Users/someone/Books/a.m4b"))
        #expect(gate.asked == 0)
    }

    @Test func DP3_aDriveThatAnswersIsAskedOnceWhileItsAnswerIsBelieved() {
        let gate = Gate()
        let probe = DriveProbe(ask: { _ in gate.ask() })
        for name in ["a", "b", "c"] { #expect(probe.answers(path: "/Volumes/Shelf/\(name).m4b")) }
        #expect(gate.asked == 1)
    }

    @Test func DP4_aDriveThatDoesNotAnswerIsWaitedForOnce() {
        let gate = Gate()
        gate.held = true
        let probe = DriveProbe(limit: 0.2, ask: { _ in gate.ask() })
        let began = Date()
        #expect(!probe.answers(path: "/Volumes/Shelf/a.m4b"))
        // Hundreds more files on the same drive cost nothing further.
        for index in 0..<500 { #expect(!probe.answers(path: "/Volumes/Shelf/\(index).m4b")) }
        #expect(Date().timeIntervalSince(began) < 2)
        #expect(gate.asked == 1)
        gate.letGo()
    }

    @Test func DP5_whenItsAnswerComesTheDriveIsAskedAgain() async throws {
        let gate = Gate()
        gate.held = true
        let probe = DriveProbe(limit: 0.1, ask: { _ in gate.ask() })
        #expect(!probe.answers(path: "/Volumes/Shelf/a.m4b"))
        gate.held = false
        gate.letGo()
        // The held question comes back on its own thread.
        for _ in 0..<100 where !probe.answers(path: "/Volumes/Shelf/a.m4b") {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(probe.answers(path: "/Volumes/Shelf/a.m4b"))
    }

    @Test func DP6_oneSilentDriveDoesNotSpeakForAnother() {
        let gate = Gate()
        let probe = DriveProbe(limit: 0.1, ask: { path in if path.hasPrefix("/Volumes/Shelf/") { gate.held = true; gate.ask() } })
        #expect(!probe.answers(path: "/Volumes/Shelf/a.m4b"))
        #expect(probe.answers(path: "/Volumes/Other/a.m4b"))
        gate.letGo()
    }

    @Test func DP7_anAnswerIsBelievedOnlyForAWhile() {
        let gate = Gate()
        let clock = Clock()
        let probe = DriveProbe(trust: 5, ask: { _ in gate.ask() }, now: { clock.time })
        #expect(probe.answers(path: "/Volumes/Shelf/a.m4b"))
        clock.advance(6)
        #expect(probe.answers(path: "/Volumes/Shelf/a.m4b"))
        #expect(gate.asked == 2)
    }

    /// The launch check and the look at the files' sizes ask at the same time. One that
    /// finds the other's question out waits for that answer: to be told at once that the
    /// drive is away would mark every book on it, though it answers in a moment.
    @Test func DP8_whoAsksWhileAQuestionIsOutWaitsForItsAnswer() async {
        let gate = Gate()
        gate.held = true
        // Far longer than a busy Mac holds up a test: what is measured is who waits, not how long.
        let probe = DriveProbe(limit: 600, ask: { _ in gate.ask() })
        let said = Said()
        for name in ["a", "b", "c", "d"] {
            Thread.detachNewThread { said.add(probe.answers(path: "/Volumes/Shelf/\(name).m4b")) }
        }
        while gate.asked == 0 { try? await Task.sleep(nanoseconds: 5_000_000) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        gate.letGo()
        while said.all.count < 4 { try? await Task.sleep(nanoseconds: 5_000_000) }
        #expect(said.all == [true, true, true, true])
        #expect(gate.asked == 1)
    }

    private final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Bool] = []
        var all: [Bool] { lock.withLock { list } }
        func add(_ answer: Bool) { lock.withLock { list.append(answer) } }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_000_000)
        var time: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }
}
