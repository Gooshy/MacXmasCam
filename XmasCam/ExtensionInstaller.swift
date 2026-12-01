import Foundation
import SystemExtensions

/// Installs / removes the camera system extension embedded in the app bundle, and keeps
/// track of its real state so the UI can show live progress.
final class ExtensionInstaller: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    enum State: Equatable {
        case unknown, notInstalled, awaitingApproval, enabled
    }

    @Published private(set) var state: State = .unknown
    @Published private(set) var status = ""
    @Published private(set) var busy = false

    private var identifier: String { (Bundle.main.bundleIdentifier ?? "XmasCam") + ".Extension" }
    private var pollTimer: Timer?
    private var propertiesRequest: OSSystemExtensionRequest?

    override init() {
        super.init()
        refresh()
        // Keep checking until it's enabled, so approving it in System Settings is picked up automatically.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, self.state != .enabled || self.busy else { return }
            self.refresh()
        }
    }

    func refresh() {
        guard propertiesRequest == nil else { return }
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: identifier, queue: .main)
        request.delegate = self
        propertiesRequest = request
        OSSystemExtensionManager.shared.submitRequest(request)
    }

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

    // MARK: OSSystemExtensionRequestDelegate

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        let live = properties.filter { !$0.isUninstalling }
        if live.contains(where: \.isEnabled) {
            state = .enabled
            if !busy { status = "" }
        } else if live.contains(where: \.isAwaitingUserApproval) {
            state = .awaitingApproval
        } else {
            state = .notInstalled
        }
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        state = .awaitingApproval
        status = "Now allow it in System Settings. Click Open."
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if request === propertiesRequest { propertiesRequest = nil; return }
        busy = false
        switch result {
        case .completed: status = ""
        case .willCompleteAfterReboot: status = "Finishes after a restart."
        @unknown default: status = ""
        }
        refresh()
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if request === propertiesRequest { propertiesRequest = nil; return }
        busy = false
        status = "Failed: \(error.localizedDescription)"
        refresh()
    }
}
