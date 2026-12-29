import Foundation
import Network
#if canImport(SRTHaishinKit)
import HaishinKit
import SRTHaishinKit
#endif

public struct SrtStatsSnapshot: Sendable {
    public let connected: Bool
    public let sentBytes: Int64
    public let sentPackets: Int64
    public let droppedChunks: Int
    public let endpointDescription: String
    public let networkPathLabel: String
    public let handoffReconnects: Int
}

/// Transport adapter conforming to `ITransport` for SRT ingest into MediaMTX (:8890/udp).
/// Muxes Annex-B `EncodedVideoChunk`s into 188-byte MPEG-TS packets and chunks them
/// into 1316-byte (7x188) SRT payloads.
public actor SrtTransportAdapter: ITransport {
    private static let srtPayloadBytes = 1316 // 7 * 188-byte MPEG-TS packets

    private var endpoint: URL?
    private var connected = false
    private let backoff = BackoffPolicy()
    private var attempt = 0
    private var muxer = MpegTsMuxer(isHevc: false)
    private var udpConnection: NWConnection?
    private var pathMonitor: NWPathMonitor?
    private var activePathLabel: String = "LAN"
    private var lastInterfaceSignature: String = ""
    public private(set) var handoffReconnects: Int = 0
    public private(set) var droppedChunks: Int = 0
    public private(set) var sentBytes: Int64 = 0
    public private(set) var sentPackets: Int64 = 0

    #if canImport(SRTHaishinKit)
    private var srtConnection: SRTConnection?
    #endif

    public init() {}

    public func configureCodec(isHevc: Bool) {
        muxer = MpegTsMuxer(isHevc: isHevc)
    }

    public func connect(url: URL) async throws {
        endpoint = url
        muxer.reset()
        udpConnection?.cancel()
        udpConnection = nil
        #if canImport(SRTHaishinKit)
        let conn = SRTConnection()
        try? await conn.connect(url)
        srtConnection = conn
        #endif
        if let host = url.host, !host.isEmpty {
            let portVal = UInt16(url.port ?? 8890)
            if let nwPort = NWEndpoint.Port(rawValue: portVal) {
                let udp = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
                udp.start(queue: DispatchQueue(label: "com.mixcam.udp.ts", qos: .userInitiated))
                udpConnection = udp
            }
        }
        connected = true
        attempt = 0
        startPathMonitor()
    }

    private func startPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let label: String
            if path.usesInterfaceType(.wifi) { label = "Wi-Fi" }
            else if path.usesInterfaceType(.cellular) { label = "5G/LTE" }
            else if path.usesInterfaceType(.wiredEthernet) { label = "LAN" }
            else { label = path.status == .satisfied ? "NET" : "OFFLINE" }
            let sig = "\(label):\(path.status == .satisfied)"
            Task { await self.handlePathChange(label: label, signature: sig, satisfied: path.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "com.mixcam.path.monitor"))
        pathMonitor = monitor
    }

    private func handlePathChange(label: String, signature: String, satisfied: Bool) {
        activePathLabel = label
        guard connected, satisfied, let url = endpoint else {
            lastInterfaceSignature = signature
            return
        }
        if !lastInterfaceSignature.isEmpty && lastInterfaceSignature != signature {
            handoffReconnects += 1
            udpConnection?.cancel()
            if let host = url.host, !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: UInt16(url.port ?? 8890)) {
                let udp = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
                udp.start(queue: DispatchQueue(label: "com.mixcam.udp.ts", qos: .userInitiated))
                udpConnection = udp
            }
            #if canImport(SRTHaishinKit)
            Task {
                await srtConnection?.close()
                let conn = SRTConnection()
                try? await conn.connect(url)
                srtConnection = conn
            }
            #endif
        }
        lastInterfaceSignature = signature
    }

    public func sendVideoChunk(_ chunk: EncodedVideoChunk) async throws {
        guard connected else {
            droppedChunks += 1
            return
        }
        let tsData = muxer.muxVideoChunk(chunk)
        guard !tsData.isEmpty else { return }

        var offset = 0
        while offset < tsData.count {
            let end = min(offset + Self.srtPayloadBytes, tsData.count)
            let slice = tsData.subdata(in: offset..<end)
            udpConnection?.send(content: slice, completion: .contentProcessed { _ in })
            sentBytes += Int64(slice.count)
            sentPackets += Int64(slice.count / MpegTsMuxer.packetSize)
            offset = end
        }
    }

    public func nextReconnectDelay() -> Double {
        let d = backoff.delay(forAttempt: attempt)
        attempt += 1
        return d
    }

    public func statsSnapshot() -> SrtStatsSnapshot {
        SrtStatsSnapshot(
            connected: connected,
            sentBytes: sentBytes,
            sentPackets: sentPackets,
            droppedChunks: droppedChunks,
            endpointDescription: endpoint?.absoluteString ?? "",
            networkPathLabel: activePathLabel,
            handoffReconnects: handoffReconnects
        )
    }

    public func disconnect() async {
        pathMonitor?.cancel()
        pathMonitor = nil
        udpConnection?.cancel()
        udpConnection = nil
        #if canImport(SRTHaishinKit)
        await srtConnection?.close()
        srtConnection = nil
        #endif
        connected = false
        endpoint = nil
        attempt = 0
    }
}
