import SwiftUI
import VoxCarrelAppCore

/// The library card as it will be saved: the picture itself, drawn by
/// `LibraryCardPicture` at its own size and shown scaled to the room it is given. It is
/// always the light paper, whatever the appearance of the Mac.
struct LibraryCardView: View {
    let picture: CGImage?
    /// What the card says, read out in place of the picture.
    let description: String

    var body: some View {
        Group {
            if let picture {
                Image(decorative: picture, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Color.clear.aspectRatio(16.0 / 9.0, contentMode: .fit)
            }
        }
        .overlay(Rectangle().strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
        .accessibilityElement()
        .accessibilityLabel(description)
    }
}
