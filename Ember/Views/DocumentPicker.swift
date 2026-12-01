import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit document picker. More reliable than SwiftUI's fileImporter, which can drop the "Open" tap
/// when it's presented from a toolbar menu.
struct DocumentPicker: UIViewControllerRepresentable {
    var types: [UTType]
    /// true: iOS copies the file into the app first (best for small files like cards).
    var asCopy: Bool
    var multiple = false
    var onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        vc.allowsMultipleSelection = multiple
        vc.shouldShowFileExtensions = true
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick([])
        }
    }
}
