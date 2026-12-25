import SwiftUI

struct DownloadsView: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(LibraryStore.self) private var library

    var body: some View {
        List {
            StorageMeter(used: downloads.usedBytes, free: freeSpace)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                .listRowSeparator(.hidden)
            if downloads.records.isEmpty {
                ContentUnavailableView("Sin descargas", systemImage: "arrow.down.circle",
                                       description: Text("Pulsa el icono de descarga en una película o episodio para verlo sin conexión."))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(downloads.sortedRecords) { record in
                        row(record)
                            .swipeActions {
                                Button(role: .destructive) { downloads.delete(record) } label: { Label("Borrar", systemImage: "trash") }
                            }
                    }
                }
            }
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .listSectionSpacing(10)   // la barra de espacio, cerca del listado
        .environment(\.defaultMinListRowHeight, 0)   // la fila de la barra, sin alto mínimo de 44   // sin el hueco de cabecera de sección del List
        .screenHeader("Descargas")
    }

    private func row(_ record: DownloadManager.Record) -> some View {
        HStack(spacing: 12) {
            CachedImage(url: record.posterURL) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.2) }
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 4) {
                Text(record.title).font(.subheadline.bold()).lineLimit(1)
                if let sub = record.subtitle { Text(sub).font(.caption) }
                switch record.state {
                case .completed:
                    Label(ByteCountFormatter.string(fromByteCount: record.totalBytes, countStyle: .file), systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                case .downloading, .queued:
                    ProgressView(value: record.fraction)
                    Text("\(ByteCountFormatter.string(fromByteCount: record.bytesWritten, countStyle: .file)) de \(ByteCountFormatter.string(fromByteCount: record.totalBytes, countStyle: .file))")
                        .font(.caption2).foregroundStyle(.secondary)
                case .paused:
                    ProgressView(value: record.fraction).tint(.orange)
                    Text(record.errorMessage ?? "En pausa · \(ByteCountFormatter.string(fromByteCount: record.bytesWritten, countStyle: .file)) de \(ByteCountFormatter.string(fromByteCount: record.totalBytes, countStyle: .file))")
                        .font(.caption2).foregroundStyle(.orange).lineLimit(2)
                case .failed:
                    Text(record.errorMessage ?? "Error").font(.caption).foregroundStyle(.red).lineLimit(2)
                }
            }
            Spacer()
            actionButton(record)
        }
    }

    @ViewBuilder
    private func actionButton(_ record: DownloadManager.Record) -> some View {
        switch record.state {
        case .completed:
            Button {
                if let item = library.items.first(where: { $0.id == record.itemID }),
                   let file = item.files.first(where: { $0.id == record.id }) {
                    library.nowPlaying = PlaybackRequest(item: item, file: file)
                }
            } label: { Image(systemName: "play.circle.fill").font(.title) }
        case .downloading, .queued:
            Button { downloads.pause(record) } label: { Image(systemName: "pause.circle").font(.title) }
                .buttonStyle(.borderless).accessibilityLabel("Pausar")
        case .paused:
            Button { downloads.resume(record) } label: { Image(systemName: "play.circle").font(.title).foregroundStyle(.orange) }
                .buttonStyle(.borderless).accessibilityLabel("Reanudar")
        case .failed:
            Button { downloads.resume(record) } label: { Image(systemName: "arrow.clockwise.circle").font(.title) }
                .buttonStyle(.borderless).accessibilityLabel("Reintentar")
        }
    }

    private var freeSpace: Int64? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

/// Espacio ocupado por las descargas y disponible en el iPhone, con una barra de proporción.
private struct StorageMeter: View {
    let used: Int64
    let free: Int64?

    private func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false   // «0 KB» en vez de «Zero KB»
        return formatter.string(fromByteCount: bytes)
    }

    private var fraction: Double {
        let total = Double(used + (free ?? 0))
        return total > 0 ? min(1, Double(used) / total) : 0
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                (Text("Ocupado ").foregroundStyle(.secondary) + Text(format(used)).fontWeight(.medium))
                Spacer()
                if let free {
                    (Text("Disponible ").foregroundStyle(.secondary) + Text(format(free)).fontWeight(.medium))
                }
            }
            .font(.caption)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.25))
                    // Mínimo visible si hay algo descargado
                    Capsule().fill(Color.accentColor)
                        .frame(width: used > 0 ? max(geo.size.width * fraction, 4) : 0)
                }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ocupado \(format(used))" + (free.map { ", disponible \(format($0))" } ?? ""))
    }
}
