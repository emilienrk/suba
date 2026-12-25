import SubaCore
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// The camera of iOS, for a photo or a video. It gives a file of ours.
struct CameraView: UIViewControllerRepresentable {
    let onTaken: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isThere: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeHigh
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let view: CameraView

        init(_ view: CameraView) { self.view = view }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            view.dismiss()
            let name = "\(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash))) \(UUID().uuidString.prefix(4))"
            if let video = info[.mediaURL] as? URL {
                let url = URL.temporaryDirectory.appending(path: "Vidéo \(name).\(video.pathExtension)")
                if (try? FileManager.default.moveItem(at: video, to: url)) != nil { view.onTaken(url) }
            } else if let photo = info[.originalImage] as? UIImage {
                let url = URL.temporaryDirectory.appending(path: "Photo \(name).heic")
                if let data = photo.heicData(), (try? data.write(to: url)) != nil { view.onTaken(url) }
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { view.dismiss() }
    }
}

/// The scanner of iOS: it finds the edges of each page and straightens it.
struct ScannerView: UIViewControllerRepresentable {
    let onScan: (VNDocumentCameraScan) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isThere: Bool { VNDocumentCameraViewController.isSupported }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: VNDocumentCameraViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, @MainActor VNDocumentCameraViewControllerDelegate {
        private let view: ScannerView

        init(_ view: ScannerView) { self.view = view }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            view.dismiss()
            if scan.pageCount > 0 { view.onScan(scan) }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { view.dismiss() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: any Error) { view.dismiss() }
    }
}

extension Attachments {
    func add(_ scan: VNDocumentCameraScan) {
        let day = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))h\(minute: .twoDigits)", timeZone: .current, calendar: .current))
        let name = String(localized: "Document scanné \(day)") + ".pdf"
        add(name) { [drafts] _ in
            try await Preparation.scan(scan.pageCount, name: name, in: drafts.folder) { @MainActor number in scan.imageOfPage(at: number).cgImage }
        }
    }
}
