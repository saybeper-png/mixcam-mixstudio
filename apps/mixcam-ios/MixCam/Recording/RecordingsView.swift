import AVKit
import Photos
import SwiftUI

struct RecordingFile: Identifiable, Equatable {
    let id: URL
    var url: URL { id }
    let name: String
    let date: Date
    let sizeBytes: Int64

    var sizeText: String {
        let mb = Double(sizeBytes) / (1024.0 * 1024.0)
        if mb >= 1024 {
            return String(format: "%.2f ГБ", mb / 1024.0)
        }
        return String(format: "%.1f МБ", max(0.1, mb))
    }
}

/// Native library for locally saved crash-safe fMP4 recordings (`Documents/recordings/**`).
/// Files are also exposed in the iOS Files app via `UIFileSharingEnabled`.
struct RecordingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var files: [RecordingFile] = []
    @State private var selectedFile: RecordingFile?
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if files.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 46))
                            .foregroundStyle(.secondary)
                        Text("Записей пока нет")
                            .font(.headline)
                        Text("Нажмите «REC» на экране камеры. Все файлы сохраняются локально и также видны в приложении «Файлы» → «На iPhone» → «MixCam» → «recordings».")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            Text("Файлы также доступны в приложении «Файлы» → «На iPhone» → «MixCam» → «recordings».")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if let playing = selectedFile {
                            Section("Просмотр: \(playing.name)") {
                                VideoPlayer(player: AVPlayer(url: playing.url))
                                    .frame(height: 220)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                HStack(spacing: 12) {
                                    Button {
                                        saveToPhotos(playing)
                                    } label: {
                                        Label("В Фото", systemImage: "square.and.arrow.down")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.blue)

                                    ShareLink(item: playing.url) {
                                        Label("Поделиться", systemImage: "square.and.arrow.up")
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }

                        Section("Сохранённые видео (\(files.count))") {
                            ForEach(files) { file in
                                Button {
                                    selectedFile = file
                                } label: {
                                    HStack {
                                        Image(systemName: selectedFile?.id == file.id ? "play.circle.fill" : "film")
                                            .font(.title3)
                                            .foregroundStyle(selectedFile?.id == file.id ? .green : .cyan)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(file.name)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("\(file.date.formatted(date: .abbreviated, time: .shortened)) · \(file.sizeText)")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        ShareLink(item: file.url) {
                                            Image(systemName: "square.and.arrow.up")
                                                .foregroundStyle(.cyan)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        deleteFile(file)
                                    } label: {
                                        Label("Удалить", systemImage: "trash")
                                    }
                                    Button {
                                        saveToPhotos(file)
                                    } label: {
                                        Label("В Фото", systemImage: "photo")
                                    }
                                    .tint(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("📁 Записи")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        loadFiles()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear { loadFiles() }
            .alert("Записи", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("ОК", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    private func loadFiles() {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let recRoot = docs.appendingPathComponent("recordings", isDirectory: true)
        guard let enumerator = fm.enumerator(
            at: recRoot,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            files = []
            return
        }
        var found: [RecordingFile] = []
        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "mp4",
                  let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { continue }
            found.append(RecordingFile(
                id: url,
                name: url.lastPathComponent,
                date: vals.contentModificationDate ?? Date(),
                sizeBytes: Int64(vals.fileSize ?? 0)
            ))
        }
        files = found.sorted { $0.date > $1.date }
        if selectedFile == nil, let first = files.first {
            selectedFile = first
        }
    }

    private func deleteFile(_ file: RecordingFile) {
        try? FileManager.default.removeItem(at: file.url)
        if selectedFile?.id == file.id { selectedFile = nil }
        loadFiles()
    }

    private func saveToPhotos(_ file: RecordingFile) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    alertMessage = "Разрешите доступ к «Фото» в Настройках iPhone, чтобы сохранять видео."
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file.url)
            }) { ok, err in
                Task { @MainActor in
                    if ok {
                        alertMessage = "✓ Видео «\(file.name)» сохранено в приложение «Фото»!"
                    } else {
                        alertMessage = "Не удалось сохранить: \(err?.localizedDescription ?? "ошибка")"
                    }
                }
            }
        }
    }
}
