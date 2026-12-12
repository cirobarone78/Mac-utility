import SwiftUI
import AppKit
import Photos
import UserNotifications
import CoreLocation
import UtilityCore

// MARK: - Controllo della presentazione

/// Decide se mostrare il «Primo avvio guidato». La prima volta si apre da solo;
/// dalle Impostazioni si può riaprire con «Rivedi la presentazione».
@MainActor
final class OnboardingController: ObservableObject {
    static let shared = OnboardingController()
    static let doneKey = "omnitools.onboarding.done"

    @Published var isPresented = false

    /// true quando la presentazione è già stata vista almeno una volta.
    var done: Bool {
        get { UserDefaults.standard.bool(forKey: Self.doneKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.doneKey) }
    }

    /// Apre la presentazione solo al primissimo avvio.
    func presentIfFirstLaunch() {
        if !done { isPresented = true }
    }

    /// Riapre la presentazione (dalle Impostazioni).
    static func reopen() {
        shared.isPresented = true
    }
}

/// Presenta la presentazione come foglio, una sola volta. Da attaccare al contenuto della finestra principale.
struct OnboardingModifier: ViewModifier {
    @ObservedObject private var controller = OnboardingController.shared

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $controller.isPresented) { OnboardingView() }
            .onAppear { controller.presentIfFirstLaunch() }
    }
}

extension View {
    /// Mostra il «Primo avvio guidato» al primo avvio (e quando riaperto dalle Impostazioni).
    func omniOnboarding() -> some View { modifier(OnboardingModifier()) }
}

// MARK: - Stato dei permessi facoltativi

/// Legge e richiede i permessi facoltativi usati dalle varie schermate.
@MainActor
final class OnboardingPermissions: ObservableObject {
    @Published var fullDisk = false
    @Published var photoStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var notifStatus: UNAuthorizationStatus = .notDetermined

    var photosGranted: Bool { photoStatus == .authorized }
    var notifGranted: Bool { notifStatus == .authorized }

    /// Ricontrolla lo stato di tutti i permessi (alla comparsa e quando l'app torna in primo piano).
    func refresh() {
        photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in self.notifStatus = status }
        }
        // La lettura del registro dei permessi riesce solo con «Accesso completo al disco»: la usiamo come prova.
        Task.detached(priority: .utility) { [weak self] in
            let granted = !PrivacyPermissions.list().needsFullDiskAccess
            await MainActor.run { self?.fullDisk = granted }
        }
    }

    func requestPhotos() {
        if photoStatus == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                Task { @MainActor in self.photoStatus = status }
            }
        } else {
            Finder.open("x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")
        }
    }

    func requestNotifications() {
        if notifStatus == .notDetermined {
            Notifier.requestPermission()
            // Il permesso arriva dopo la risposta dell'utente: ricontrolliamo tra poco.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refresh() }
        } else {
            Finder.open("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        }
    }

    func openFullDisk() {
        Finder.open(Finder.fullDiskAccessSettings)
    }
}

// MARK: - La presentazione

struct OnboardingView: View {
    @StateObject private var perms = OnboardingPermissions()
    @ObservedObject private var location = LocationPermission.shared
    @ObservedObject private var maint = Maintenance.shared
    @State private var step = 0

    private let stepCount = 4

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                content.padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .frame(width: 560, height: 560)
        .onAppear { perms.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            perms.refresh()
        }
        .onDisappear { OnboardingController.shared.done = true }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case 0: welcomeStep
        case 1: permissionsStep
        case 2: menuBarStep
        default: analysisStep
        }
    }

    // MARK: Chiusura e navigazione

    private func finish() {
        OnboardingController.shared.done = true
        OnboardingController.shared.isPresented = false
    }

    private func goToSmartCare() {
        AppState.shared.selection = .smartCare
        finish()
    }

    // MARK: Passo 1 — Benvenuto

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            stepTitle("hand.wave", L("Benvenuto in OmniTools"))
            VStack(alignment: .leading, spacing: 10) {
                bullet(L("Libera spazio e rimuove i file inutili, sempre con il tuo controllo."))
                bullet(L("Tiene d'occhio sicurezza, privacy, batteria e backup del Mac."))
                bullet(L("Ti aiuta a riordinare, rinominare e ritrovare i file."))
            }
            promiseBox
        }
    }

    private var promiseBox: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle")
                .font(.system(size: 20))
                .foregroundStyle(Brand.accent)
            Text("Niente si cancella senza conferma: tutto va nel Cestino e puoi rimettere a posto ogni operazione dalla Cronologia.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Brand.card))
    }

    // MARK: Passo 2 — Permessi

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepTitle("lock.shield", L("Permessi"))
            Text("OmniTools funziona anche senza, ma con questi permessi fa di più. Sono tutti facoltativi e puoi concederli anche più avanti.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                permissionRow(icon: "externaldrive",
                              name: L("Accesso completo al disco"),
                              why: L("Serve per analizzare a fondo lo spazio e trovare i file nascosti."),
                              granted: perms.fullDisk,
                              actionTitle: L("Apri Impostazioni"),
                              action: { perms.openFullDisk() })
                Divider()
                permissionRow(icon: "photo",
                              name: L("Foto"),
                              why: L("Serve per trovare le foto doppie o simili nella Libreria Foto."),
                              granted: perms.photosGranted,
                              actionTitle: perms.photoStatus == .notDetermined ? L("Concedi") : L("Apri Impostazioni"),
                              action: { perms.requestPhotos() })
                Divider()
                permissionRow(icon: "location",
                              name: L("Localizzazione"),
                              why: L("Serve per mostrare i nomi delle reti Wi-Fi."),
                              granted: location.granted,
                              actionTitle: location.status == .notDetermined ? L("Concedi") : L("Apri Impostazioni"),
                              action: { location.request() })
                Divider()
                permissionRow(icon: "bell",
                              name: L("Notifiche"),
                              why: L("Serve per avvisarti al termine dei controlli automatici."),
                              granted: perms.notifGranted,
                              actionTitle: perms.notifStatus == .notDetermined ? L("Concedi") : L("Apri Impostazioni"),
                              action: { perms.requestNotifications() })
            }
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 10).fill(Brand.card))
        }
    }

    private func permissionRow(icon: String, name: String, why: String, granted: Bool,
                               actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(Brand.accent)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(name).fontWeight(.semibold)
                    stateBadge(granted)
                }
                Text(why + L(" Facoltativo."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !granted {
                Button(actionTitle, action: action)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func stateBadge(_ granted: Bool) -> some View {
        Text(granted ? L("Concesso") : L("Non concesso"))
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((granted ? Color.green : Color.secondary).opacity(0.15))
            .foregroundStyle(granted ? Color.green : Color.secondary)
            .clipShape(Capsule())
    }

    // MARK: Passo 3 — Barra dei menu e avvio

    private var menuBarStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepTitle("menubar.rectangle", L("Barra dei menu e avvio"))
            Text("Quando è aperta, OmniTools resta anche come piccola icona nella barra dei menu in alto: da lì vedi lo stato del Mac e avvii i controlli senza aprire la finestra.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle(isOn: Binding(get: { maint.launchAtLogin }, set: { maint.launchAtLogin = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apri OmniTools all'accesso")
                    Text("All'accesso compare solo l'icona nella barra dei menu, senza finestra né icona nel Dock.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .tint(Brand.accent)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Brand.card))
        }
    }

    // MARK: Passo 4 — Prima analisi

    private var analysisStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepTitle("wand.and.stars", L("Prima analisi"))
            Text("La Pulizia intelligente controlla il Mac e ti propone cosa liberare o sistemare. Non cambia niente da sola: scegli tu che cosa confermare, e tutto resta nella Cronologia.")
                .fixedSize(horizontal: false, vertical: true)
            Button(action: goToSmartCare) {
                Label("Apri la Pulizia intelligente", systemImage: Module.smartCare.icon)
            }
            .buttonStyle(.borderedProminent)
            .tint(Brand.accent)
            .controlSize(.large)
        }
    }

    // MARK: Elementi comuni

    private func stepTitle(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(Brand.accent)
            Text(title).font(.title2).bold()
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Brand.accent)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(0..<stepCount, id: \.self) { i in
                Circle()
                    .fill(i == step ? Brand.accent : Color.secondary.opacity(0.3))
                    .frame(width: 8, height: 8)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button(step < stepCount - 1 ? L("Salta") : L("Più tardi")) { finish() }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            Spacer()
            dots
            Spacer()
            HStack(spacing: 10) {
                if step > 0 {
                    Button("Indietro") { step -= 1 }
                }
                if step < stepCount - 1 {
                    Button("Avanti") { step += 1 }
                        .buttonStyle(.borderedProminent)
                        .tint(Brand.accent)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding()
    }
}

// MARK: - Scheda nelle Impostazioni

/// Pannello delle Impostazioni per rivedere la presentazione iniziale.
struct OnboardingSettingsTab: View {
    var body: some View {
        Form {
            Section("Primo avvio") {
                Text("Rivedi la presentazione iniziale di OmniTools: cosa fa l'app, i permessi facoltativi e la prima analisi.")
                    .foregroundStyle(.secondary)
                Button("Rivedi la presentazione") { OnboardingController.reopen() }
            }
        }
        .formStyle(.grouped)
    }
}
