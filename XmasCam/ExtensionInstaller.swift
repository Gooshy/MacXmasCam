import Foundation
import SystemExtensions

/// Installs / removes the camera system extension embedded in the app bundle.
final class ExtensionInstaller: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published private(set) var status = ""
    @Published private(set) var busy = false

    private var identifier: String { (Bundle.main.bundleIdentifier ?? "XmasCam") + ".Extension" }

    func install() {
        guard Bundle.main.bundlePath.hasPrefix("/Applications/") else {
            status = "Move XmasCam to /Applications first (macOS only installs camera extensions from there)."
            return
        }
        submit(OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: identifier, queue: .main),
               message: "Installing…")
    }

    func uninstall() {
        submit(OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: identifier, queue: .main),
               message: "Removing…")
    }

    private func submit(_ request: OSSystemExtensionRequest, message: String) {
        busy = true
        status = message
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        status = "Approve it in System Settings → General → Login Items & Extensions → Camera Extensions."
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        busy = false
        switch result {
        case .completed: status = "Done. Pick “XmasCam” as the camera in your meeting app."
        case .willCompleteAfterReboot: status = "Done. Takes effect after a restart."
        @unknown default: status = "Finished."
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        busy = false
        status = "Failed: \(error.localizedDescription)"
    }
}
