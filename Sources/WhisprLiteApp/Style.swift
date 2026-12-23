import AppKit
import SwiftUI

/// Colours from the app icon; see scripts/make-icon.swift.
enum Brand {
    static let indigo = Color(red: 0.263, green: 0.220, blue: 0.792)
    static let violet = Color(red: 0.427, green: 0.157, blue: 0.851)
    static let orchid = Color(red: 0.616, green: 0.231, blue: 0.851)
    /// Speech, running from the voice towards the caret. Lighter on dark backgrounds.
    static func speech(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: scheme == .dark
            ? [Color(red: 0.506, green: 0.549, blue: 0.973), Color(red: 0.655, green: 0.545, blue: 0.980), Color(red: 0.847, green: 0.576, blue: 0.976)]
            : [indigo, violet, orchid], startPoint: .leading, endPoint: .trailing)
    }
    static func caret(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.647, green: 0.953, blue: 0.988) : Color(red: 0.031, green: 0.569, blue: 0.698)
    }
}

extension SetupReadiness {
    var symbolName: String {
        switch self {
        case .ready: "checkmark.circle.fill"
        case .preparing: "hourglass.circle.fill"
        case .needsAttention: "exclamationmark.circle.fill"
        }
    }
    var color: Color { self == .ready ? .green : .orange }
}

extension View {
    /// The rounded group every settings section sits in.
    func settingsCard() -> some View {
        background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }
    func settingsCaption() -> some View {
        font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The app icon with the current readiness in its corner.
struct StatusBadge: View {
    let readiness: SetupReadiness
    static let size: CGFloat = 44
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
            .frame(width: Self.size, height: Self.size)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: readiness.symbolName).font(.system(size: 15, weight: .semibold))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, readiness.color)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(-1.5))
                    .offset(x: 1, y: 1)
            }
            .accessibilityHidden(true)
    }
}

/// A shortcut drawn as the keys to press, from `ShortcutLabel.name`.
struct Keycaps: View {
    let shortcut: String
    var body: some View {
        HStack(spacing: 3) {
            ForEach(shortcut.components(separatedBy: " + "), id: \.self) { key in
                HStack(spacing: 3) {
                    if let symbol = Self.symbol(key) { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
                    Text(key).font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18)))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel(shortcut)
    }
    private static func symbol(_ key: String) -> String? {
        [("Control", "control"), ("Option", "option"), ("Shift", "shift"), ("Command", "command"), ("Fn", "globe")]
            .first { key.hasSuffix($0.0) }?.1
    }
}
