import SwiftUI
import WebKit

/// Embedded MixStudio director console inside MixCam iOS (runs over the live camera session without stopping capture/SRT/fMP4).
struct StudioSheetView: View {
    let serverHost: String
    let port: Int
    let useTls: Bool
    let token: String
    @Environment(\.dismiss) private var dismiss

    private var studioURL: URL? {
        let scheme = useTls ? "https" : "http"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        comps.port = port
        comps.path = "/studio"
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            comps.queryItems = [URLQueryItem(name: "token", value: trimmed)]
        }
        return comps.url
    }

    var body: some View {
        NavigationStack {
            Group {
                if let url = studioURL {
                    StudioWebViewContainer(url: url)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    Text("Неверный адрес пульта MixStudio")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("🎛 Пульт MixStudio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Камера") { dismiss() }
                }
            }
        }
    }
}

private struct StudioWebViewContainer: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
