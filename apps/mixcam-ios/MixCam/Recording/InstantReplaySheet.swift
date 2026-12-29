import AVKit
import SwiftUI

/// Instant local replay viewer (zero PC required): opens the latest recorded MP4/MOV
/// from `Documents/recordings/**`, seeks to `duration - windowSec` (5 / 12 / 20s),
/// and plays back at 1.0× or 0.5× slow-motion.
struct InstantReplaySheet: View {
    @Environment(\.dismiss) private var dismiss
    var initialWindowSec: Double = 12.0

    @State private var player: AVPlayer?
    @State private var fileName: String = ""
    @State private var totalDuration: Double = 0
    @State private var windowSec: Double = 12.0
    @State private var playbackRate: Float = 1.0
    @State private var emptyMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let player {
                    VideoPlayer(player: player)
                        .frame(maxWidth: .infinity)
                        .frame(height: 250)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.horizontal)

                    Text("\(fileName) · последние \(Int(windowSec))с · \(playbackRate == 0.5 ? "0.5× замедл." : "1.0× норма")")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        ForEach([5.0, 12.0, 20.0], id: \.self) { sec in
                            Button("-\(Int(sec))с") {
                                windowSec = sec
                                seekAndPlay()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(windowSec == sec ? .purple : .gray.opacity(0.35))
                        }
                    }

                    HStack(spacing: 10) {
                        Button(playbackRate == 0.5 ? "1.0× Скорость" : "0.5× Замедление") {
                            playbackRate = (playbackRate == 0.5) ? 1.0 : 0.5
                            player.rate = playbackRate
                        }
                        .buttonStyle(.bordered)

                        Button {
                            seekAndPlay()
                        } label: {
                            Label("Ещё раз", systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                    }
                } else {
                    Spacer()
                    Image(systemName: "arrow.counterclockwise.circle")
                        .font(.system(size: 46))
                        .foregroundStyle(.secondary)
                    Text(emptyMessage ?? "Нет свежей записи для повтора")
                        .font(.headline)
                    Text("Нажмите REC на камере, чтобы MixCam сохранял локальный fMP4 для мгновенного повтора без ПК.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Spacer()
                }
                Spacer()
            }
            .padding(.top, 12)
            .navigationTitle("Мгновенный повтор")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Закрыть") {
                        player?.pause()
                        dismiss()
                    }
                }
            }
            .onAppear {
                windowSec = initialWindowSec
                loadLatestRecording()
            }
            .onDisappear {
                player?.pause()
            }
        }
    }

    private func loadLatestRecording() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            emptyMessage = "Папка recordings недоступна"
            return
        }
        let recRoot = docs.appendingPathComponent("recordings", isDirectory: true)
        guard let enumerator = fm.enumerator(
            at: recRoot,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            emptyMessage = "Записей пока нет"
            return
        }
        var newest: (url: URL, date: Date)?
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            guard ext == "mp4" || ext == "mov" else { continue }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            guard (vals?.fileSize ?? 0) > 10_000 else { continue }
            let d = vals?.contentModificationDate ?? .distantPast
            if newest == nil || d > newest!.date {
                newest = (url, d)
            }
        }
        guard let found = newest else {
            emptyMessage = "Записей пока нет"
            return
        }
        fileName = found.url.lastPathComponent
        let asset = AVURLAsset(url: found.url)
        let p = AVPlayer(url: found.url)
        player = p
        Task {
            if let dur = try? await asset.load(.duration) {
                let sec = CMTimeGetSeconds(dur)
                if sec.isFinite && sec > 0 {
                    await MainActor.run {
                        totalDuration = sec
                        seekAndPlay()
                    }
                    return
                }
            }
            await MainActor.run { p.play() }
        }
    }

    private func seekAndPlay() {
        guard let player else { return }
        let start = max(0, totalDuration - windowSec)
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) { _ in
            DispatchQueue.main.async {
                player.playImmediately(atRate: playbackRate)
            }
        }
    }
}
