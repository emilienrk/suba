import AVFoundation
import SubaCore
import SubaUI
import SwiftUI
import VisionKit

/// The camera, which only sees the codes of `suba pair`.
struct ScannerSheet: View {
    let onLink: (PairingLink) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if DataScannerViewController.isSupported, DataScannerViewController.isAvailable {
                    VStack(spacing: 36) {
                        Logo(size: 56)
                        Scanner(onLink: onLink)
                            .aspectRatio(1, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 36))
                            .frame(maxWidth: 400)
                            .accessibilityLabel("Scanner le QR code")
                    }
                    .padding(24)
                } else {
                    ViewThatFits(in: .vertical) {
                        unavailable
                        ScrollView { unavailable }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Palette.background.ignoresSafeArea() }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer", systemImage: "xmark") { dismiss() } } }
        }
    }

    private var unavailable: some View {
        ContentUnavailableView {
            Label("L’appareil photo n’est pas disponible", systemImage: "camera")
        } description: {
            Text("Autorise-le dans les réglages de ton iPhone, ou scanne le code avec l’app Appareil photo : il ouvrira Suba.")
        } actions: {
            if AVCaptureDevice.authorizationStatus(for: .video) == .denied, let settings = URL(string: UIApplication.openSettingsURLString) {
                Link("Ouvrir les réglages", destination: settings)
            }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let onLink: (PairingLink) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onLink) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    @MainActor final class Coordinator: DataScannerViewControllerDelegate {
        private let onLink: (PairingLink) -> Void

        init(_ onLink: @escaping (PairingLink) -> Void) {
            self.onLink = onLink
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard let url = code.payloadStringValue.flatMap(URL.init), let link = PairingLink(url) else { continue }
                scanner.stopScanning()
                return onLink(link)
            }
        }
    }
}
