import SwiftUI

enum Theme {
    static let accent = Color(red: 0.93, green: 0.25, blue: 0.36)
    static let violet = Color(red: 0.53, green: 0.36, blue: 0.98)
    static let accentGradient = LinearGradient(colors: [accent, violet], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// The remote screen is always dark, like a real remote.
    static let remoteBackground = LinearGradient(
        colors: [Color(red: 0.13, green: 0.12, blue: 0.19), Color(red: 0.04, green: 0.04, blue: 0.07)],
        startPoint: .top, endPoint: .bottom)
    static let keyFill = Color.white.opacity(0.09)
    static let keyStroke = Color.white.opacity(0.12)

    static func colors(for category: DeviceCategory) -> [Color] {
        switch category {
        case .tv: return [Color(red: 0.31, green: 0.45, blue: 1.0), Color(red: 0.53, green: 0.36, blue: 0.98)]
        case .projector: return [Color(red: 0.0, green: 0.68, blue: 0.85), Color(red: 0.2, green: 0.42, blue: 0.95)]
        case .soundbar, .speaker: return [Color(red: 1.0, green: 0.55, blue: 0.2), Color(red: 0.93, green: 0.25, blue: 0.36)]
        case .receiver: return [Color(red: 0.95, green: 0.4, blue: 0.6), Color(red: 0.6, green: 0.3, blue: 0.9)]
        case .settop: return [Color(red: 0.2, green: 0.75, blue: 0.55), Color(red: 0.1, green: 0.5, blue: 0.75)]
        case .player: return [Color(red: 0.45, green: 0.5, blue: 0.6), Color(red: 0.25, green: 0.3, blue: 0.42)]
        case .fan, .climate: return [Color(red: 0.25, green: 0.8, blue: 0.9), Color(red: 0.2, green: 0.55, blue: 0.95)]
        case .lighting: return [Color(red: 1.0, green: 0.78, blue: 0.2), Color(red: 1.0, green: 0.5, blue: 0.2)]
        case .camera, .toy, .other: return [Color(red: 0.55, green: 0.55, blue: 0.62), Color(red: 0.35, green: 0.35, blue: 0.45)]
        }
    }

    static func gradient(for category: DeviceCategory) -> LinearGradient {
        LinearGradient(colors: colors(for: category), startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - Building blocks

extension View {
    /// A rounded card on the grouped background.
    func card(padding: CGFloat = 16, radius: CGFloat = 20) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct IconBadge: View {
    let symbol: String
    var gradient: LinearGradient = Theme.accentGradient
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(gradient, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var gradient: LinearGradient = Theme.accentGradient
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

struct SoftButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(tint.opacity(configuration.isPressed ? 0.22 : 0.13),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

struct ProgressRing<Content: View>: View {
    let progress: Double
    var lineWidth: CGFloat = 14
    var size: CGFloat = 190
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, progress)))
                .stroke(AngularGradient(colors: [Theme.violet, Theme.accent, Theme.violet], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.25), value: progress)
            content
        }
        .frame(width: size, height: size)
    }
}

/// Shows whether the dongle is plugged in; tapping it opens Settings.
struct DongleStatusPill: View {
    @Environment(IRTransmitter.self) private var tx
    @Environment(AppModel.self) private var app

    var body: some View {
        Button { app.selectedTab = .settings } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(tx.dongleConnected ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                    .shadow(color: tx.dongleConnected ? .green : .orange, radius: 4)
                Text(tx.dongleConnected ? (tx.volume < 0.99 ? "Volume low" : "Ready") : "No dongle")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.thinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A tappable category capsule for horizontal pickers.
struct CategoryChip: View {
    let category: DeviceCategory
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(category.title, systemImage: category.symbol)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background {
                    if selected {
                        Capsule().fill(Theme.gradient(for: category))
                    } else {
                        Capsule().fill(Color(.secondarySystemGroupedBackground))
                    }
                }
        }
        .buttonStyle(.plain)
    }
}

struct SectionHeader: View {
    let title: String
    var trailing: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack {
            Text(title).font(.title3.bold())
            Spacer()
            if let trailing, let action {
                Button(trailing, action: action).font(.subheadline.weight(.semibold))
            }
        }
        .padding(.top, 8)
    }
}
