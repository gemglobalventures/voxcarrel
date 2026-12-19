import BookMend
import Foundation
import Testing
@testable import VoxCarrelCore

/// BookMend's faults as Check Files keeps them.
@Suite struct AudioFaultsTests {
    typealias Finding = BookMend.Finding

    @Test func AM1_eachBookMendFaultMapsToAFileFault() {
        for fault in BookMend.Fault.allCases where fault != .notHandled {
            #expect(FileFault(rawValue: fault.rawValue) != nil)
        }
    }

    @Test func AM2_spansAndWorthReplacingAreCarried() {
        let span = Span(start: 25598.5, end: 25598.8, packets: 1102439..<1102450)
        let out = AudioFaults.fileFindings([Finding(fault: .soundDamaged, detail: nil, spans: [span])])
        #expect(out == [FileFinding(fault: .soundDamaged, detail: nil, spans: [FileSpan(start: 25598.5, end: 25598.8)], worthReplacing: false)])
    }

    @Test func AM2b_aLongStretchIsWorthReplacing() {
        let span = Span(start: 0, end: 100, packets: 0..<10)
        let out = AudioFaults.fileFindings([Finding(fault: .soundDamaged, detail: nil, spans: [span])])
        #expect(out.first?.worthReplacing == true)
    }

    @Test func AM2c_aFaultWithNoTimesHasNoSpansOrVerdict() {
        let out = AudioFaults.fileFindings([Finding(fault: .indexAtEnd, detail: "at the end", spans: [])])
        #expect(out == [FileFinding(fault: .indexAtEnd, detail: "at the end", spans: nil, worthReplacing: nil)])
    }

    @Test func AM3_notHandledIsDropped() {
        #expect(AudioFaults.fileFindings([Finding(fault: .notHandled, detail: "x", spans: [])]).isEmpty)
    }

    @Test func AM4_anOlderStampStillReads() throws {
        let json = #"{"size":1,"modified":2,"findings":[{"fault":"cutShort"}]}"#
        let checked = try JSONDecoder().decode(FileChecked.self, from: Data(json.utf8))
        #expect(checked.findings == [FileFinding(.cutShort)])
        #expect(checked.audioChecks == nil)
    }

    @Test func AM4b_aFindingWithSpansRoundTrips() throws {
        let finding = FileFinding(fault: .soundDamaged, detail: nil, spans: [FileSpan(start: 1, end: 2)], worthReplacing: true)
        let checked = FileChecked(size: 1, modified: 2, findings: [finding])
        let back = try JSONDecoder().decode(FileChecked.self, from: JSONEncoder().encode(checked))
        #expect(back == checked)
    }

    @Test func AM4c_unreadableSpansAreNilNotAnError() throws {
        let json = #"{"size":1,"modified":2,"findings":[{"fault":"soundDamaged","spans":"x","worthReplacing":3}]}"#
        let checked = try JSONDecoder().decode(FileChecked.self, from: Data(json.utf8))
        #expect(checked.findings == [FileFinding(.soundDamaged)])
    }

    @Test func AM4d_theFaultGroups() {
        #expect(FileFault.indexAtEnd.isOnlyNoted)
        #expect(!FileFault.wrongLength.isOnlyNoted)
        for f: FileFault in [.indexAtEnd, .wrongLength, .chaptersDisagree, .chaptersBroken] { #expect(f.isAudioStructure) }
        for f: FileFault in [.partMissing, .partDuplicated, .partsOrder] { #expect(f.isPartsFault) }
        #expect(!FileFault.soundDamaged.isAudioStructure && !FileFault.soundDamaged.isPartsFault)
        #expect(FileFault.partMissing.isMendable == false)
        #expect(FileFault.partsOrder.isMendable && FileFault.soundDamaged.isMendable && FileFault.mixedFormats.isMendable)
        #expect(!FileFault.cutShort.isMendable && !FileFault.packaging.isMendable)
        #expect(FileFault.allCases.filter(\.isMendable).allSatisfy { !$0.isGrave })
    }
}
