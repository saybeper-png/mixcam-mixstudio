import Foundation

/// Architectural seam (ADR-006): Camera-to-Cloud progressive upload queue
/// for closed 1-second fMP4 recording segments with retry backoff.
public struct ChunkUploadItem: Sendable, Equatable {
    public let id: UUID
    public let matchId: String
    public let slot: Int
    public let fileURL: URL
    public let sha256Hex: String
    public let bytes: Int64
    public var attempts: Int

    public init(
        id: UUID = UUID(),
        matchId: String,
        slot: Int,
        fileURL: URL,
        sha256Hex: String,
        bytes: Int64,
        attempts: Int = 0
    ) {
        self.id = id
        self.matchId = matchId
        self.slot = slot
        self.fileURL = fileURL
        self.sha256Hex = sha256Hex
        self.bytes = bytes
        self.attempts = attempts
    }
}

public protocol IChunkUploadTransport: Sendable {
    func upload(_ item: ChunkUploadItem) async throws
}

public actor ProgressiveChunkUploader {
    private var queue: [ChunkUploadItem] = []
    private let backoff: BackoffPolicy
    private let maxAttempts: Int
    public private(set) var uploadedCount: Int = 0
    public private(set) var failedCount: Int = 0

    public init(backoff: BackoffPolicy = BackoffPolicy(), maxAttempts: Int = 3) {
        self.backoff = backoff
        self.maxAttempts = maxAttempts
    }

    public func enqueue(_ item: ChunkUploadItem) {
        queue.append(item)
    }

    public func pendingCount() -> Int {
        queue.count
    }

    public func flush(using transport: any IChunkUploadTransport) async {
        var remaining: [ChunkUploadItem] = []
        for var item in queue {
            item.attempts += 1
            do {
                try await transport.upload(item)
                uploadedCount += 1
            } catch {
                if item.attempts >= maxAttempts {
                    failedCount += 1
                } else {
                    remaining.append(item)
                }
            }
        }
        queue = remaining
    }

    public func nextDelaySeconds(forAttempt attempt: Int) -> Double {
        backoff.delay(forAttempt: attempt)
    }
}
