import AppKit
import SwiftUI
import VoxCarrelAppCore
import VoxCarrelCore

/// Quill's and the medals' pictures, Gleeman's own, from the app's Resources/Quill. A
/// copy run without them (from the package) draws a symbol in their place.
@MainActor
enum QuillArt {
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        if let image = cache[name] { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Quill"),
            let image = NSImage(contentsOf: url)
        else { return nil }
        cache[name] = image
        return image
    }

    @ViewBuilder static func quill(_ pose: String) -> some View {
        if let image = image("quill-\(pose)") {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
        } else {
            Image(systemName: "bird.fill").resizable().scaledToFit().padding(12).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder static func medal(_ badge: Badge, earned: Bool = true) -> some View {
        if let image = image(earned ? badge.rawValue : "\(badge.rawValue)-grey") {
            // The border is white, so it is lifted off a light page.
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
        } else {
            Image(systemName: "medal.fill").resizable().scaledToFit().padding(6)
                .foregroundStyle(earned ? Color.accentColor : Color.secondary.opacity(0.4))
        }
    }
}

/// The dark green of Gleeman's stats cards, lit from the top right.
private struct QuillCardBackground: View {
    var body: some View {
        GeometryReader { geo in
            RadialGradient(
                stops: [
                    .init(color: Color(red: 0.184, green: 0.353, blue: 0.333), location: 0),
                    .init(color: Color(red: 0.106, green: 0.188, blue: 0.176), location: 0.55),
                    .init(color: Color(red: 0.071, green: 0.106, blue: 0.102), location: 1),
                ],
                center: UnitPoint(x: 0.85, y: 0), startRadius: 0, endRadius: max(geo.size.width, geo.size.height) * 1.1)
        }
    }
}

/// A ring of how far towards a number.
struct GoalRingView: View {
    let fraction: Double
    var line: CGFloat = 9
    var track = Color.white.opacity(0.14)
    var fill: AnyShapeStyle = AnyShapeStyle(Color(red: 0.89, green: 0.94, blue: 0.91))

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: line)
            Circle().trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(fill, style: .init(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(line / 2)
    }
}

/// Quill's card at the top of the Statistics page: the year's fact, the goal and the
/// medals of the person picked.
struct QuillCard: View {
    @Environment(AppModel.self) private var model
    let stats: StatisticsModel

    private var earned: [Badge] { Badge.allCases.filter { stats.badges[$0] != nil } }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            QuillArt.quill("listen").frame(width: 96, height: 96).accessibilityLabel("Quill, a small raven")
            VStack(alignment: .leading, spacing: 10) {
                Text(stats.year.map { "Quill on \(String($0))" } ?? "Quill on every year")
                    .font(.caption).textCase(.uppercase).opacity(0.65)
                Text(stats.fact)
                    .font(.title3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quill.fact")
                if stats.showsBadges {
                    HStack(spacing: 6) {
                        ForEach(earned, id: \.self) { badge in
                            QuillArt.medal(badge).frame(width: 34, height: 34).help(badge.name)
                        }
                        Button(earned.isEmpty ? "Badges ›" : "All badges ›") { model.sidebarSelection = .badges }
                            .buttonStyle(.link)
                            .foregroundStyle(Color(red: 0.81, green: 0.89, blue: 0.86))
                            .accessibilityIdentifier("quill.allBadges")
                    }
                }
            }
            Spacer(minLength: 0)
            if stats.showsBadges, let year = stats.year { goal(year) }
        }
        .foregroundStyle(.white)
        .padding(18)
        .background(QuillCardBackground())
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quill.card")
    }

    @ViewBuilder private func goal(_ year: Int) -> some View {
        if let goal = stats.goal, year >= goal.since {
            ZStack {
                GoalRingView(fraction: Double(stats.reading.books) / Double(goal.books))
                VStack(spacing: 2) {
                    Text("\(stats.reading.books)").font(.title).bold()
                    Text(goal.books == 1 ? "of 1 book" : "of \(goal.books) books").font(.caption2).opacity(0.75)
                }
            }
            .frame(width: 104, height: 104)
            .accessibilityIdentifier("quill.goal")
        } else if stats.goal == nil {
            Button("Set a Goal…") { model.sidebarSelection = .badges }
                .accessibilityIdentifier("quill.setGoal")
        }
    }
}

/// The Badges page: Quill, the goal of the person picked and every badge.
struct BadgesView: View {
    @Environment(AppModel.self) private var model
    let stats: StatisticsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if stats.isLoaded {
                    if stats.patrons.count > 1 { personPicker }
                    HStack(spacing: 16) {
                        QuillArt.quill("cheer").frame(width: 84, height: 84).accessibilityLabel("Quill, a small raven")
                        Text(stats.badgesSummary).font(.title3).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("badges.summary")
                    }
                    goalRow
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                        ForEach(Badge.allCases, id: \.self) { badge in cell(badge) }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            // Badges are each person's own: everyone together has none.
            if stats.who == .everyone { stats.who = .owner }
            await stats.reload()
        }
        .accessibilityIdentifier("badges.page")
    }

    private var personPicker: some View {
        @Bindable var stats = stats
        return Picker("Read by", selection: $stats.who) {
            ForEach(stats.patrons) { patron in Text(patron.name).tag(patron.readingsOf) }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .accessibilityIdentifier("badges.person")
    }

    private var goalRow: some View {
        let year = Calendar.current.component(.year, from: .now)
        return HStack(spacing: 20) {
            if let goal = stats.goal {
                ZStack {
                    GoalRingView(
                        fraction: Double(stats.booksThisYear) / Double(goal.books), line: 8,
                        track: Color.secondary.opacity(0.15), fill: AnyShapeStyle(Color(red: 0.12, green: 0.44, blue: 0.39)))
                    Text("\(Int((min(1, Double(stats.booksThisYear) / Double(goal.books)) * 100).rounded()))%")
                        .font(.headline)
                }
                .frame(width: 84, height: 84)
                VStack(alignment: .leading, spacing: 4) {
                    Text(BadgeText.goalLine(done: stats.booksThisYear, goal: goal.books, year: year)).font(.headline)
                    Text("Counted from the books finished this year.").foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No goal for \(String(year)) yet").font(.headline)
                    Text("Set a number of books a year, and Quill keeps count.").foregroundStyle(.secondary)
                }
            }
            Spacer()
            GoalField(stats: stats)
        }
        .padding(16)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
    }

    @ViewBuilder private func cell(_ badge: Badge) -> some View {
        let got = stats.badges[badge]
        let hiddenStill = got == nil && badge.hidden
        HStack(spacing: 12) {
            ZStack {
                if hiddenStill {
                    Circle().fill(.quaternary)
                    Text("?").font(.title).foregroundStyle(.tertiary)
                } else {
                    QuillArt.medal(badge, earned: got != nil)
                    if got == nil, let progress = stats.progress[badge] {
                        // On the medal's white border.
                        GoalRingView(fraction: progress.fraction, line: 2.7, track: .black.opacity(0.08),
                                     fill: AnyShapeStyle(Color(red: 0.373, green: 0.58, blue: 0.533)))
                            .padding(0.7)
                    }
                }
            }
            .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(hiddenStill ? "Hidden" : badge.name).font(.headline)
                Text(hiddenStill ? "Shown once earned" : badge.line).font(.caption).foregroundStyle(.secondary)
                if let detail = detail(badge, got) {
                    Text(detail).font(.caption).foregroundStyle(got == nil ? Color.secondary : Color.accentColor)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("badges.\(badge.rawValue)")
    }

    /// Under an earned badge, what earned it; under one not earned, how far.
    private func detail(_ badge: Badge, _ got: EarnedBadge?) -> String? {
        if let got {
            if let series = got.series { return series }
            if badge == .longHaul || badge == .reReader, let id = got.bookId, let title = stats.title(of: id) { return title }
            return got.on?.formatted(date: .long, time: .omitted)
        }
        guard !badge.hidden, let progress = stats.progress[badge], badge != .firstBook else { return nil }
        return "\(Int(progress.done)) of \(Int(progress.needed))"
    }
}

/// The number of books a year, set when Return is pressed or Set is clicked: not on every
/// keystroke, so that typing 24 does not pass through a goal of 2 already met.
private struct GoalField: View {
    let stats: StatisticsModel
    @State private var draft: Int?

    var body: some View {
        HStack(spacing: 8) {
            Text("Goal")
            TextField("Books", value: $draft, format: .number)
                .frame(width: 56)
                .multilineTextAlignment(.trailing)
                .onSubmit(save)
                .accessibilityIdentifier("badges.goal")
            Text(draft == 1 ? "book a year" : "books a year").fixedSize()
            Button("Set", action: save)
                .disabled((draft ?? 0) < 1 || draft == stats.goal?.books)
                .accessibilityIdentifier("badges.setGoal")
            if stats.goal != nil {
                Button("Remove") { Task { await stats.setGoal(books: nil) } }
                    .accessibilityIdentifier("badges.removeGoal")
            }
        }
        .fixedSize()
        .onAppear { draft = stats.goal?.books }
        .onChange(of: stats.goal) { _, goal in draft = goal?.books }
    }

    private func save() {
        guard let books = draft, books > 0, books != stats.goal?.books else { return }
        Task { await stats.setGoal(books: books) }
    }
}

/// The strip that says a badge was just earned, once.
struct NewBadgeStrip: View {
    let model: AppModel
    let notice: NewBadges

    var body: some View {
        HStack(spacing: 12) {
            if let first = notice.badges.first { QuillArt.medal(first).frame(width: 24, height: 24) }
            Text(notice.message).accessibilityIdentifier("newBadges.message")
            Spacer(minLength: 12)
            Button("See Badges") { model.showNewBadges() }.accessibilityIdentifier("newBadges.see")
            Button {
                model.dismissNewBadges()
            } label: {
                Image(systemName: "xmark").accessibilityLabel("Close")
            }
            .buttonStyle(.borderless)
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(.tint.opacity(0.12))
    }
}
