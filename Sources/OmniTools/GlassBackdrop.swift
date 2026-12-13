import SwiftUI

// Nota: il file si chiama GlassBackdrop e non «Background» perché Background.swift è il servizio
// delle notifiche.

/// Sfondo «tecnologico» dietro il pannello di destra: il fondo di marca, due o tre macchie di luce
/// sfocate nel colore della schermata e un velo che tiene basso il contrasto.
/// - Nessun lavoro per fotogramma: un solo stato `phase` animato con repeatForever sposta e scala
///   le macchie (composizione GPU). Niente TimelineView.
/// - «Riduci movimento»: fermo. «Riduci trasparenza»: niente macchie, resta Brand.background pieno.
/// - Non intercetta mai i clic.
struct GlassBackdrop: View {
    var tint: Color = Brand.accent

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var phase = false

    // Init esplicito: le proprietà private qui sopra renderebbero privato quello sintetizzato.
    init(tint: Color = Brand.accent) {
        self.tint = tint
    }

    /// Sfondo fermo (nessuna animazione).
    private var still: Bool { reduceMotion || reduceTransparency }
    /// Intensità delle macchie: vivace, un po' più bassa sul fondo chiaro.
    private var intensity: Double { colorScheme == .dark ? 0.32 : 0.20 }
    /// Lo stato animato vale solo se lo sfondo può muoversi.
    private var moving: Bool { phase && !still }

    var body: some View {
        ZStack {
            Brand.background
            if !reduceTransparency {
                blobs
                    .offset(x: moving ? 40 : -30, y: moving ? -25 : 30)
                    .scaleEffect(moving ? 1.25 : 1.15)   // ingrandite: lo spostamento non scopre i bordi
                    .clipped()
                Brand.background.opacity(0.12)   // velo leggero: il testo sopra resta su fondo calmo
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: tint)
        .allowsHitTesting(false)
        .ignoresSafeArea(.container)
        .accessibilityHidden(true)
        .onAppear { startMotion() }
        .onChange(of: still) { _, isStill in
            if isStill {
                // Ferma subito l'animazione infinita, senza transizione.
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { phase = false }
            } else {
                startMotion()
            }
        }
    }

    private func startMotion() {
        guard !still, !phase else { return }
        withAnimation(.easeInOut(duration: 20).repeatForever(autoreverses: true)) {
            phase = true
        }
    }

    /// Le macchie di luce. MeshGradient esiste solo dall'SDK di Xcode 16 (Swift 6.0) e da macOS 15:
    /// serve sia la guardia di compilazione sia quella di esecuzione. Il ripiego è sempre compilato
    /// e autosufficiente: togliendo il blocco `#if` il fondo resta completo.
    @ViewBuilder
    private var blobs: some View {
        #if compiler(>=6.0)
        if #available(macOS 15.0, *) {
            mesh
        } else {
            radialBlobs
        }
        #else
        radialBlobs
        #endif
    }

    #if compiler(>=6.0)
    @available(macOS 15.0, *)
    private var mesh: some View {
        let a = intensity
        let points: [SIMD2<Float>] = [
            SIMD2<Float>(0, 0), SIMD2<Float>(0.5, 0), SIMD2<Float>(1, 0),
            SIMD2<Float>(0, 0.5), SIMD2<Float>(0.6, 0.45), SIMD2<Float>(1, 0.5),
            SIMD2<Float>(0, 1), SIMD2<Float>(0.5, 1), SIMD2<Float>(1, 1),
        ]
        let colors: [Color] = [
            tint.opacity(a), tint.opacity(a * 0.5), Color.clear,
            tint.opacity(a * 0.6), Color.dsIndigo.opacity(a * 0.5), Color.dsBlue.opacity(a * 0.7),
            Color.dsPurple.opacity(a * 0.6), Color.dsBlue.opacity(a * 0.7), Color.dsBlue.opacity(a),
        ]
        return MeshGradient(width: 3, height: 3, points: points, colors: colors)
            .blur(radius: 50)
    }
    #endif

    /// Ripiego (macOS 14 o Xcode 15): cerchi grandi sfocati in posizioni asimmetriche.
    /// (`.drawingGroup()` qui non serve: sono tre forme semplici, la sfocatura è già su GPU.)
    private var radialBlobs: some View {
        let a = intensity
        return ZStack {
            Circle()
                .fill(tint.opacity(a))
                .frame(width: 620, height: 620)
                .blur(radius: 70)
                .offset(x: -180, y: -200)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Circle()
                .fill(Color.dsBlue.opacity(a))
                .frame(width: 560, height: 560)
                .blur(radius: 70)
                .offset(x: 160, y: 180)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            Circle()
                .fill(Color.dsIndigo.opacity(a * 0.7))
                .frame(width: 380, height: 380)
                .blur(radius: 70)
                .offset(x: 120, y: -60)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }
}
