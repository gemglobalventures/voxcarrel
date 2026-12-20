import Foundation
import VoxCarrelCore

/// Every sentence said about signing in to Readwise and bringing in Readwise Books.
public enum ReadwiseText {
    // MARK: Settings

    public static let sectionTitle = "Readwise"
    public static let intro = "Sign in to bring in your Readwise highlights, and what you read in Readwise Books."
    public static let signInTitle = "Sign in with Readwise…"
    public static let explanation =
        "You sign in on Readwise's own page, in your browser. VoxCarrel never sees your password, and asks only to read. "
        + "The sign-in is kept in this Mac's Keychain."
    /// For a build no developer signed, which keeps it in a private file.
    public static let explanationFile =
        "You sign in on Readwise's own page, in your browser. VoxCarrel never sees your password, and asks only to read. "
        + "The sign-in is kept on this Mac, in a file only you can read."
    public static let useTokenTitle = "Use an access token instead…"
    public static let waiting = "Waiting for you to approve on Readwise's page, in your browser…"
    public static let cancelTitle = "Cancel"
    public static let connected = "Connected"
    public static let connectedByToken = "Connected with an access token"
    public static let disconnectTitle = "Disconnect"
    public static let highlightsTitle = "Highlights"
    public static let importTitle = "Import…"
    public static let booksTitle = "Readwise Books"
    public static let bringInTitle = "Bring In…"
    static let highlightsLine = "What you marked on a Kindle or in Readwise's apps."
    static let notBroughtInYet = "Not brought in yet."

    /// "Last brought in today at 9:12".
    static func lastBroughtIn(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        formatter.formattingContext = .middleOfSentence
        return "Last brought in \(formatter.string(from: date))"
    }

    // MARK: Why it was not connected

    static let cannotListen = "VoxCarrel could not wait on this Mac for Readwise's answer. Try again."
    static let cannotKeep = "The sign-in could not be kept on this Mac, so Readwise was not connected."
    static let renewedNotKept =
        "The renewed Readwise sign-in could not be kept on this Mac. It works until you quit VoxCarrel; after that, sign in again."
    static let notToldOfTheEnd =
        "VoxCarrel has forgotten the sign-in, but Readwise could not be told. To end it there too, remove VoxCarrel in your Readwise account."
    static let timedOut = "Nothing came back from Readwise's page. Sign in again when you are ready."
    public static let ended = "Signed out by Readwise. Sign in again. What you brought in stays here."

    static func problem(_ error: any Error) -> String {
        switch error as? ReadwiseLinkError {
        case .denied: "Readwise was not connected: the request was declined on Readwise's page."
        case .notThisSignIn: "What came back was not the answer to this sign-in, so it was not used. Try again."
        case .refused: "Readwise refused the sign-in. Try again."
        case .signedOut: ended
        case .notReachable: "Readwise could not be reached. Check the network and try again."
        case .busy: "Readwise cannot answer just now. Try again in a little while."
        case .unreadable, .none: "Readwise answered in a way VoxCarrel does not know. Nothing was connected."
        }
    }

    // MARK: Bring In

    public static let menuTitle = "Readwise Books…"
    public static let heading = "Bring In From Readwise Books"
    public static let reading = "Reading from Readwise Books…"
    public static let working = "Bringing in Readwise Books…"
    public static let chooseGroupTitle = "Needs you to choose"
    public static let chooseTitle = "Choose…"
    public static let changeTitle = "Change…"
    /// Said when a book that is taken as one here is asked about again.
    public static let changeNote =
        "Its sessions go with your choice. A reading or rating already brought in to another book stays there."
    public static let useBookTitle = "Use This Book"
    public static let neither = "Neither: leave it out"
    public static let leaveOutTitle = "Leave It Out"
    /// The books the owner said to leave out, who may think again.
    public static let answeredOutTitle = "Left out by you"
    public static let none = "None of these: leave it out"
    public static func whichBook(_ title: String) -> String { "Which book is “\(title)”?" }
    public static let nothingNew = "Everything in Readwise Books is already here."
    /// Said when nothing is added, and some books are not here or wait for an answer.
    public static let nothingToAdd = "Nothing in Readwise Books adds to a book you have."
    public static let noBooksRead = "There are no books in your Readwise Books yet."

    public static func read(books: Int, sessions: Int) -> String {
        "\(count(books, "book")) and \(count(sessions, "session")) read. Nothing changes until you press Bring In."
    }

    /// Said under the counts when some of what Readwise answered was of no use; nil when all was.
    public static func notRead(_ count: Int) -> String? {
        count == 0 ? nil : "\(count.formatted()) \(count == 1 ? "entry or date" : "entries or dates") in Readwise Books could not be read."
    }

    /// What is said in place of the counts when there is nothing to bring in; nil when there is.
    public static func nothingToBringIn(_ report: ReadwiseBooksReport) -> String? {
        guard report.changesNothing else { return nil }
        if report.books == 0 { return noBooksRead }
        let others = report.notInLibrary.count + report.leftOut.count + report.toChoose.count + report.answeredOut.count
        return others == 0 ? nothingNew : nothingToAdd
    }

    public static func count(_ count: Int, _ word: String) -> String {
        count == 1 ? "1 \(word)" : "\(count.formatted()) \(word)s"
    }

    // MARK: Time spent

    public static let timeSpentTitle = "Time Spent"

    /// "7 h 40 min in 11 sessions".
    public static func timeSpent(seconds: Int, sessions: Int) -> String {
        "\(TimeSpent.text(seconds: seconds)) in \(count(sessions, "session"))"
    }

    /// "9 h", or "40 min" for less than an hour: what stands on a bar.
    public static func short(seconds: Int) -> String {
        seconds < 3600 ? TimeSpent.text(seconds: seconds) : "\(Int((Double(seconds) / 3600).rounded())) h"
    }

    /// "18 hours in 28 sessions, from Readwise Books. Sessions begin in October."
    public static func timeSpent(_ spent: TimeSpent) -> String {
        let hours = Int((Double(spent.seconds) / 3600).rounded())
        let time = spent.seconds < 3600 ? TimeSpent.text(seconds: spent.seconds) : count(hours, "hour")
        let names = Calendar.current.standaloneMonthSymbols
        let begins = spent.beginsIn.flatMap { names.indices.contains($0 - 1) ? " Sessions begin in \(names[$0 - 1])." : nil } ?? ""
        return "\(time) in \(count(spent.sessions, "session")), from Readwise Books.\(begins)"
    }
}

/// Why Readwise Books could not be brought in, with what can be done about it.
public enum ReadwiseBooksProblem: Equatable, Sendable {
    case notConnected, noBooks, signedOut, tokenRefused, notReachable, busy, unreadable
    case other(String)

    public var title: String {
        switch self {
        case .notConnected: "Not connected to Readwise"
        case .noBooks: "No Readwise Books on the account"
        case .signedOut: "Signed out by Readwise"
        case .tokenRefused: "Readwise did not accept the token"
        case .notReachable: "Readwise could not be reached"
        case .busy: "Readwise is busy"
        case .unreadable: "Readwise's answer could not be read"
        case .other: "Nothing was brought in"
        }
    }

    public var message: String {
        switch self {
        case .notConnected: "Sign in to bring in what you read in Readwise Books."
        case .noBooks: "Your highlights come in as before. Open Readwise Books once, then try again."
        case .signedOut: "The sign-in has ended. What you brought in stays here."
        case .tokenRefused: "Nothing was changed. Check it in Settings, under Accounts."
        case .notReachable: "Nothing was changed. Check the network and try again."
        case .busy: "Nothing was changed. Try again in a few minutes."
        case .unreadable: "Nothing was changed. Try again later."
        case .other(let why): why
        }
    }

    public enum Remedy: Equatable, Sendable { case signIn, openBooks, tryAgain }

    /// The button that helps; nil when only Settings, or nothing, does.
    public var remedy: Remedy? {
        switch self {
        case .notConnected, .signedOut: .signIn
        case .noBooks: .openBooks
        case .notReachable, .busy, .unreadable: .tryAgain
        case .tokenRefused, .other: nil
        }
    }

    public var remedyTitle: String? {
        switch self {
        case .notConnected: ReadwiseText.signInTitle
        case .signedOut: "Sign in Again…"
        case .noBooks: "Open Readwise Books"
        default: remedy == .tryAgain ? "Try Again" : nil
        }
    }
}
