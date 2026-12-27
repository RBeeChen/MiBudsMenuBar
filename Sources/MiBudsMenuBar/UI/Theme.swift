import SwiftUI

/// Local UI state stored in an ObservableObject (avoids SwiftUIMacros.StateMacro,
/// which is unavailable in standalone macOS Command Line Tools).
@MainActor
final class MenuBarUIState: ObservableObject {
    @Published var showingSettings = false
    @Published var showingHistory = false
    @Published var historyRange: HistoryRange = .sixHours
    @Published var draftEqBands: [EqBand] = []
    @Published var showBandEditor = false
    @Published var gesturesExpanded = false
    @Published var launchAtLogin = LoginItemManager.isEnabled
    @Published var loginError: String?
    @Published var showLogs = false
    @Published var noiseSliderPreviewIndex: Double?
    @Published var noiseSliderPreviewMode: NoiseMode?
    @Published var mainContentHeight: CGFloat = 420
    @Published var settingsContentHeight: CGFloat = 460
}

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

enum MiTheme {
    static let popoverWidth: CGFloat = 356
    static let minimalPopoverWidth: CGFloat = 300
    static var maxScrollHeight: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 800
        return min(560, max(320, screenHeight * 0.72))
    }
    static let cornerRadius: CGFloat = 12
    static let accent = Color.accentColor
    static let batteryGood = Color.green
    static let batteryMid = Color.orange
    static let batteryLow = Color.red

    static func batteryColor(for percent: Int?) -> Color {
        guard let p = percent else { return .secondary }
        if p <= 20 { return batteryLow }
        if p <= 40 { return batteryMid }
        return batteryGood
    }
}

struct MiCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: MiTheme.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MiTheme.cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

struct SectionHeader: View {
    let title: String
    let icon: String
    var isBusy: Bool = false
    var onRefresh: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.accentColor)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            Spacer()
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
            } else if let onRefresh {
                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("重新讀取裝置設定")
            }
        }
    }
}

struct StatusDot: View {
    let phase: ConnectionPhase

    var color: Color {
        switch phase {
        case .ready: return .green
        case .resolvingSDP, .openingChannel, .authenticating: return .orange
        case .failed: return .red
        case .disconnected: return .secondary.opacity(0.6)
        }
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
    }
}
