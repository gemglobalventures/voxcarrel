import SwiftUI
import VoxCarrelAppCore

/// The Book Passport: one work's history and everything recorded of it, to read.
struct PassportSheet: View {
    @Environment(AppModel.self) private var model
    let passport: Passport

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    history
                    information
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
            }
            .frame(height: 420)

            HStack {
                Spacer()
                Button(PassportText.done) {
                    model.closePassport()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("passport.done")
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(PassportText.heading.uppercased())
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("passport.heading")
            Text(passport.title)
                .font(.title2)
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("passport.title")
            if let byline = passport.byline {
                Text(byline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("passport.byline")
            }
            Text("\(passport.number) · \(passport.summary)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
                .accessibilityIdentifier("passport.summary")
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading(PassportText.historyHeading)
            if passport.history.isEmpty {
                Text(PassportText.noHistory)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("passport.noHistory")
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                    ForEach(passport.history) { event in
                        GridRow {
                            Text(event.day)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(width: 150, alignment: .leading)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(event.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let small = [event.edition, event.note].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                                    Text(small)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("passport.event.\(event.id)")
                    }
                }
                .textSelection(.enabled)
            }
        }
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(PassportText.informationHeading)
            ForEach(passport.sections) { section in
                VStack(alignment: .leading, spacing: 5) {
                    Text(section.title)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(.secondary)
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 4) {
                        ForEach(section.rows) { row in
                            GridRow {
                                Text(row.label)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 150, alignment: .leading)
                                Text(row.value)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .textSelection(.enabled)
                }
                .accessibilityIdentifier("passport.section.\(section.title)")
            }
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
