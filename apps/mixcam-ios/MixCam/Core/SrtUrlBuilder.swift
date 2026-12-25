import Foundation

/// Builds MediaMTX-compatible SRT publish URLs with streamid authentication.
public enum SrtUrlBuilder {
    public static func makePublishURL(
        host: String,
        port: Int = 8890,
        slot: Int,
        passphrase: String,
        latencyUs: Int = 150_000
    ) -> URL? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, (1...9).contains(slot), port > 0 else {
            return nil
        }
        let cleanPass = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let streamId = cleanPass.isEmpty
            ? "publish:cam\(slot)"
            : "publish:cam\(slot):publisher:\(cleanPass)"

        var comps = URLComponents()
        comps.scheme = "srt"
        comps.host = trimmedHost
        comps.port = port
        comps.queryItems = [
            URLQueryItem(name: "streamid", value: streamId),
            URLQueryItem(name: "latency", value: String(latencyUs)),
            URLQueryItem(name: "transtype", value: "live")
        ]
        return comps.url
    }
}
