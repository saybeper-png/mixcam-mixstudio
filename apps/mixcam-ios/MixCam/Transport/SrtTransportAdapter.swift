import Foundation
#if canImport(SRTHaishinKit)
import SRTHaishinKit
#endif

public struct SrtStatsSnapshot: Sendable {
    public let connected: Bool
    public let sentBytes: Int64
    public let sentPackets: Int64
    public let droppedChunks: Int
    public let endpointDescription: String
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
    public private(set) var droppedChunks: Int = 0
    public private(set) var sentBytes: Int64 = 0
    public private(set) var sentPackets: Int64 = 0

    #if canImport(SRTHaishinKit)
    private var srtSocket: SRTSocket?
    #endif

    public init() {}

    public func configureCodec(isHevc: Bool) {
        muxer = MpegTsMuxer(isHevc: isHevc)
    }

    public func connect(url: URL) async throws {
        endpoint = url
        muxer.reset()
        #if canImport(SRTHaishinKit)
        let socket = SRTSocket()
        try await socket.open(url)
        srtSocket = socket
        #endif
        connected = true
        attempt = 0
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
            #if canImport(SRTHaishinKit)
            try await srtSocket?.send(slice)
            #endif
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
            endpointDescription: endpoint?.absoluteString ?? ""
        )
    }

    public func disconnect() async {
        #if canImport(SRTHaishinKit)
        await srtSocket?.close()
        srtSocket = nil
        #endif
        connected = false
        endpoint = nil
        attempt = 0
    }
}
