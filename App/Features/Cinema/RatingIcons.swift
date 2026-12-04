import SwiftUI
import PilothouseKit

/// A small mark for each rating source, drawn (no bundled logos), recognisable by shape and colour.
/// Rotten Tomatoes and the Popcornmeter switch between their "fresh" and "rotten" looks.
struct RatingSourceIcon: View {
    let source: RatingScore.Source
    var fraction: Double = 1
    var size: CGFloat = 22

    var body: some View {
        Group {
            switch source {
            case .tmdb:
                RoundedRectangle(cornerRadius: size * 0.22)
                    .fill(LinearGradient(colors: [Color(red: 0.56, green: 0.81, blue: 0.63), Color(red: 0.0, green: 0.71, blue: 0.89)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: size * 1.25, height: size * 0.62)
                    .overlay(Text("TMDB").font(.system(size: size * 0.3, weight: .black)).foregroundStyle(Color(red: 0.05, green: 0.15, blue: 0.25)))
            case .imdb:
                RoundedRectangle(cornerRadius: size * 0.16)
                    .fill(Color(red: 0.96, green: 0.77, blue: 0.09))
                    .frame(width: size * 1.25, height: size * 0.62)
                    .overlay(Text("IMDb").font(.system(size: size * 0.33, weight: .black)).foregroundStyle(.black))
            case .rottenCritics:
                if fraction >= 0.6 { Tomato(size: size) } else { Splat(size: size) }
            case .rottenAudience:
                Image(systemName: fraction >= 0.6 ? "popcorn.fill" : "popcorn")
                    .font(.system(size: size * 0.72, weight: .semibold))
                    .foregroundStyle(fraction >= 0.6 ? Color(red: 0.98, green: 0.22, blue: 0.15) : Color(red: 0.55, green: 0.75, blue: 0.25))
            case .metacritic:
                Circle().fill(.black)
                    .overlay(Circle().strokeBorder(.white.opacity(0.85), lineWidth: size * 0.06))
                    .overlay(Text("m").font(.system(size: size * 0.6, weight: .black, design: .rounded)).foregroundStyle(.white).offset(y: -size * 0.04))
                    .frame(width: size * 0.9, height: size * 0.9)
            case .letterboxd:
                HStack(spacing: -size * 0.12) {
                    Circle().fill(Color(red: 1.0, green: 0.5, blue: 0.0))
                    Circle().fill(Color(red: 0.0, green: 0.88, blue: 0.33)).blendMode(.screen)
                    Circle().fill(Color(red: 0.25, green: 0.74, blue: 0.96)).blendMode(.screen)
                }
                .frame(width: size * 1.2, height: size * 0.42)
            case .allocinePress, .allocineAudience:
                RoundedRectangle(cornerRadius: size * 0.18)
                    .fill(Color(red: 1.0, green: 0.8, blue: 0.0))
                    .frame(width: size * 0.82, height: size * 0.82)
                    .overlay(
                        Image(systemName: source == .allocinePress ? "newspaper.fill" : "person.2.fill")
                            .font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(.black))
            case .trakt:
                Circle().fill(Color(red: 0.93, green: 0.11, blue: 0.14))
                    .overlay(Circle().strokeBorder(.white, lineWidth: size * 0.06).padding(size * 0.14))
                    .overlay(Image(systemName: "checkmark").font(.system(size: size * 0.32, weight: .black)).foregroundStyle(.white))
                    .frame(width: size * 0.9, height: size * 0.9)
            }
        }
        .frame(width: size * 1.3, height: size)
        .accessibilityHidden(true)
    }
}

/// A ripe tomato: red fruit, green leaves.
private struct Tomato: View {
    let size: CGFloat
    var body: some View {
        ZStack(alignment: .top) {
            Ellipse()
                .fill(RadialGradient(colors: [Color(red: 1, green: 0.35, blue: 0.25), Color(red: 0.85, green: 0.1, blue: 0.08)],
                                     center: UnitPoint(x: 0.35, y: 0.35), startRadius: 0, endRadius: size * 0.5))
                .frame(width: size * 0.86, height: size * 0.76)
                .offset(y: size * 0.16)
            HStack(spacing: -size * 0.08) {
                Image(systemName: "leaf.fill").rotationEffect(.degrees(-40))
                Image(systemName: "leaf.fill").rotationEffect(.degrees(40)).scaleEffect(x: -1)
            }
            .font(.system(size: size * 0.3))
            .foregroundStyle(Color(red: 0.2, green: 0.65, blue: 0.2))
        }
        .frame(width: size, height: size)
    }
}

/// A rotten splat.
private struct Splat: View {
    let size: CGFloat
    var body: some View {
        Image(systemName: "burst.fill")
            .font(.system(size: size * 0.78))
            .foregroundStyle(Color(red: 0.45, green: 0.72, blue: 0.2))
            .rotationEffect(.degrees(12))
    }
}
