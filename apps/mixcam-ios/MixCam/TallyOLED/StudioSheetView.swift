import SwiftUI
import WebKit

/// Embedded MixStudio director console inside MixCam iOS (runs over the live camera session without stopping capture/SRT/fMP4).
struct StudioSheetView: View {
    let serverHost: String
    let port: Int
    let useTls: Bool
    let token: String
    @Environment(\.dismiss) private var dismiss

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var reloadTrigger = 0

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
            ZStack {
                Color(red: 0.02, green: 0.04, blue: 0.09).ignoresSafeArea()

                if let url = studioURL {
                    StudioWebViewContainer(
                        url: url,
                        reloadTrigger: reloadTrigger,
                        isLoading: $isLoading,
                        errorMessage: $errorMessage
                    )
                    .opacity(errorMessage == nil ? 1 : 0)
                    .ignoresSafeArea(edges: .bottom)

                    if isLoading && errorMessage == nil {
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(.cyan)
                                .scaleEffect(1.2)
                            Text("Подключение к пульту...")
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                            Text(url.absoluteString)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.white.opacity(0.6))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal)
                        }
                        .padding(20)
                        .background(.black.opacity(0.75))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }

                    if let err = errorMessage {
                        VStack(spacing: 12) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.largeTitle)
                                .foregroundStyle(.orange)
                            Text("Не удалось открыть пульт")
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text(url.absoluteString)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.cyan)
                                .multilineTextAlignment(.center)
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                                .multilineTextAlignment(.center)
                            Text("Проверьте в «Настройки», что указан реальный Wi-Fi IP вашего ПК, порт 8080 и ВЫКЛЮЧЕН тумблер TLS (для локального http://).")
                                .font(.caption2)
                                .foregroundStyle(.yellow.opacity(0.9))
                                .multilineTextAlignment(.center)
                            Button("↻ Повторить") {
                                errorMessage = nil
                                isLoading = true
                                reloadTrigger += 1
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(20)
                        .frame(maxWidth: 340)
                        .background(Color(red: 0.07, green: 0.1, blue: 0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .padding()
                    }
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
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        errorMessage = nil
                        isLoading = true
                        reloadTrigger += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
    }
}

private struct StudioWebViewContainer: UIViewRepresentable {
    let url: URL
    let reloadTrigger: Int
    @Binding var isLoading: Bool
    @Binding var errorMessage: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, errorMessage: $errorMessage)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.02, green: 0.04, blue: 0.09, alpha: 1.0)
        webView.scrollView.backgroundColor = webView.backgroundColor
        webView.navigationDelegate = context.coordinator
        context.coordinator.lastReload = reloadTrigger
        webView.load(URLRequest(url: url, timeoutInterval: 8))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.lastReload != reloadTrigger {
            context.coordinator.lastReload = reloadTrigger
            uiView.load(URLRequest(url: url, timeoutInterval: 8))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var isLoading: Bool
        @Binding var errorMessage: String?
        var lastReload = 0

        init(isLoading: Binding<Bool>, errorMessage: Binding<String?>) {
            _isLoading = isLoading
            _errorMessage = errorMessage
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isLoading = true
            errorMessage = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            isLoading = false
            errorMessage = error.localizedDescription
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }
}
