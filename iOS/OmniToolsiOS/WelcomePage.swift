import SwiftUI
import UIKit
import UtilityCore

/// Pagina iniziale di una sezione: titolo, spiegazione, pulsante grande, spazio del dispositivo e
/// riquadri con quello che si può fare. Riempie anche lo schermo di iPad e scorre se i testi sono grandi.
struct WelcomePage: View {
    struct Point: Identifiable {
        let icon: String
        let title: String
        let text: String
        let color: Color
        var id: String { title }
    }

    let icon: String
    let title: String
    let text: String
    var note: String?
    let actionTitle: String
    let actionIcon: String
    let points: [Point]
    let action: () -> Void

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 20) {
                    hero
                    StorageCard()
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    LazyVGrid(columns: columns(for: geo.size.width), alignment: .leading, spacing: 14) {
                        ForEach(points) { card($0) }
                    }
                }
                .frame(maxWidth: 900)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                // Centrata quando c'è posto, scorrevole quando non basta.
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        .background(Theme.background.ignoresSafeArea())
    }

    private func columns(for width: CGFloat) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: width >= 700 ? min(3, max(1, points.count)) : 1)
    }

    private var hero: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(.largeTitle, weight: .semibold))
                .imageScale(.large)
                .foregroundStyle(.white)
                .padding(24)
                .background(LinearGradient(colors: [Color(light: 0x14B8A6, dark: 0x14B8A6), Color(light: 0x0F766E, dark: 0x0F766E)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .shadow(color: Theme.accent.opacity(0.3), radius: 14, y: 6)
                .accessibilityHidden(true)
            Text(title)
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560)
            Button(action: action) {
                Label(actionTitle, systemImage: actionIcon)
                    .font(.headline)
                    .foregroundStyle(Color(light: 0xFFFFFF, dark: 0x04201D))
                    .frame(maxWidth: 340)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            if let note {
                Text(note)
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 560)
            }
        }
        .padding(.vertical, 8)
    }

    private func card(_ point: Point) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: point.icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(point.color)
                .frame(width: 44, height: 44)
                .background(point.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(point.title).font(.headline)
                Text(point.text)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    static let blue = Color(light: 0x2563EB, dark: 0x60A5FA)
    static let purple = Color(light: 0x7C3AED, dark: 0xA78BFA)
    static let orange = Color(light: 0xC2410C, dark: 0xFB923C)

    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

/// Quanto spazio è usato e quanto resta sul dispositivo.
struct StorageCard: View {
    private struct Usage {
        let total: Int64
        let used: Int64
    }
    @State private var usage: Usage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("Spazio sul dispositivo", systemImage: "internaldrive").font(.headline)
                Spacer(minLength: 8)
                Text(freeText).font(.headline.monospacedDigit()).foregroundStyle(Theme.accent)
            }
            ProgressView(value: fraction).tint(Theme.accent).scaleEffect(y: 2)
                .accessibilityHidden(true)
            Text(usedText).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .task {
            usage = await Task.detached {
                SpaceScanner.volumeUsage(of: URL(fileURLWithPath: NSHomeDirectory())).map { Usage(total: $0.total, used: $0.used) }
            }.value
        }
    }

    private var fraction: Double {
        guard let usage, usage.total > 0 else { return 0 }
        return min(1, Double(usage.used) / Double(usage.total))
    }
    private var freeText: String {
        guard let usage else { return "–" }
        return L("\(Self.size(usage.total - usage.used)) liberi")
    }
    private var usedText: String {
        guard let usage else { return " " }
        return L("\(Self.size(usage.used)) usati su \(Self.size(usage.total))")
    }
    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// Risultato vuoto, con icona e spiegazione: dentro un elenco o in un riquadro.
struct EmptyCard: View {
    let icon: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(.largeTitle, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .padding(18)
                .background(Theme.accent.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            Text(title).font(.title3.bold())
            Text(text)
                .font(.subheadline).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Elenchi con lo stesso sfondo delle pagine iniziali.
    func brandBackground() -> some View {
        scrollContentBackground(.hidden).background(Theme.background.ignoresSafeArea())
    }
}

/// Opzioni di avvio usate solo dalle prove sul simulatore (scripts/test-ios-sim.sh).
enum TestOption {
    static func isOn(_ name: String) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        return UserDefaults.standard.bool(forKey: name)
        #else
        return false
        #endif
    }
}
