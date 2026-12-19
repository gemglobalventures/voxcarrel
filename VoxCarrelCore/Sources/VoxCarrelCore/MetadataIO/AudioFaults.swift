import BookMend
import Foundation

/// BookMend's findings as Check Files keeps them.
public enum AudioFaults {
    /// What BookMend found, as findings of a file. A fault is matched by name; what
    /// BookMend does not handle is left out, as it says nothing of the file.
    public static func fileFindings(_ findings: [BookMend.Finding]) -> [FileFinding] {
        findings.compactMap { finding in
            guard finding.fault != .notHandled, let fault = FileFault(rawValue: finding.fault.rawValue) else { return nil }
            return FileFinding(
                fault: fault,
                detail: finding.detail,
                spans: finding.spans.isEmpty ? nil : finding.spans.map { FileSpan(start: $0.start, end: $0.end) },
                worthReplacing: finding.severity.map { $0 == .worthReplacing })
        }
    }
}
