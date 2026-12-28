import Foundation
import Network

struct DiscoveredStudio: Identifiable, Equatable {
    let id: String
    let name: String
    let host: String
    let port: Int
}

/// Discovers MixStudio Control Plane instances on the local Wi-Fi via Bonjour/mDNS (`_mixcam._tcp`).
@MainActor
final class BonjourDiscovery: ObservableObject {
    @Published var services: [DiscoveredStudio] = []
    @Published var isSearching = false
    private var browser: NWBrowser?

    func start() {
        stop()
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: "_mixcam._tcp", domain: nil), using: params)
        browser = b
        isSearching = true
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [DiscoveredStudio] = []
            for r in results {
                if case .service(let name, _, _, _) = r.endpoint {
                    found.append(DiscoveredStudio(
                        id: "\(name)",
                        name: name,
                        host: "\(name).local",
                        port: 8080
                    ))
                }
            }
            Task { @MainActor [weak self] in
                self?.services = found
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                Task { @MainActor [weak self] in self?.isSearching = false }
            }
        }
        b.start(queue: .main)
    }

    func stop() {
        browser?.cancel()
        browser = nil
        isSearching = false
    }
}
