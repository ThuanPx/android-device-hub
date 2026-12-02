import SwiftUI

/// Every ready device in one grid. Clicking a tile selects it, so the toolbar acts on it.
struct MultiScreenView: View {
    let viewModel: DeviceHubViewModel

    private static let captionHeight: CGFloat = 30
    private static let spacing: CGFloat = 14
    /// Portrait phone, height / width, used for layout until a device reports its real size.
    private static let defaultAspect: CGFloat = 19.5 / 9

    private var devices: [AndroidDevice] {
        viewModel.devices.filter { $0.state == .device }
    }

    var body: some View {
        GeometryReader { proxy in
            let columns = bestColumnCount(for: devices.count, in: proxy.size)
            let rows = devices.chunked(into: columns)
            let cell = cellSize(columns: columns, rows: rows.count, in: proxy.size)
            VStack(spacing: Self.spacing) {
                ForEach(rows.indices, id: \.self) { row in
                    HStack(spacing: Self.spacing) {
                        ForEach(rows[row]) { device in
                            DeviceTile(
                                viewModel: viewModel, device: device, session: viewModel.session(for: device),
                                cell: cell)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(16)
        .background { AmbientBackground() }
        .overlay {
            if devices.isEmpty {
                ContentUnavailableView(
                    "No devices", systemImage: "iphone.slash",
                    description: Text("Connect an Android phone with USB debugging on."))
            }
        }
    }

    /// Column count that gives the largest tiles for the available space.
    private func bestColumnCount(for count: Int, in size: CGSize) -> Int {
        guard count > 1 else { return 1 }
        var best = 1
        var bestWidth: CGFloat = 0
        for columns in 1...count {
            let rows = Int((Double(count) / Double(columns)).rounded(.up))
            let width = tileWidth(columns: columns, rows: rows, in: size)
            if width > bestWidth { bestWidth = width; best = columns }
        }
        return best
    }

    private func tileWidth(columns: Int, rows: Int, in size: CGSize) -> CGFloat {
        let availableWidth = size.width - 32 - Self.spacing * CGFloat(columns - 1)
        let availableHeight = size.height - 32 - Self.spacing * CGFloat(rows - 1)
        let byWidth = availableWidth / CGFloat(columns)
        let byHeight = (availableHeight / CGFloat(rows) - Self.captionHeight) / Self.defaultAspect
        return max(0, min(byWidth, byHeight))
    }

    private func cellSize(columns: Int, rows: Int, in size: CGSize) -> CGSize {
        let width = tileWidth(columns: columns, rows: rows, in: size)
        return CGSize(width: width, height: width * Self.defaultAspect)
    }
}

private struct DeviceTile: View {
    let viewModel: DeviceHubViewModel
    let device: AndroidDevice
    let session: ScrcpySession
    /// Largest screen area a portrait phone gets in the grid.
    let cell: CGSize

    private var isSelected: Bool { viewModel.selection == device.id }

    var body: some View {
        VStack(spacing: 6) {
            screen
                .frame(width: cell.width, height: cell.height)
            caption
                .frame(width: cell.width, height: 24)
        }
    }

    @ViewBuilder
    private var screen: some View {
        switch session.status {
        case .running:
            let size = fitted(in: cell)
            VideoDisplayView(
                layer: session.displayLayer,
                onTouch: { action, point in
                    if action == .down { viewModel.selection = device.id }
                    session.sendTouch(action, at: point)
                },
                onScroll: { session.sendScroll(at: $0, horizontal: $1, vertical: $2) },
                onPinch: { session.pinch($0, at: $1, total: $2) },
                onKey: { session.sendKey($0) },
                onText: { session.sendText($0) },
                onMarkedText: { session.markedText = $0 },
                onCopy: { session.copyToMac(cut: $0) },
                onPaste: { session.pasteFromMac() })
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: 14, style: .continuous))
                .overlay { border(size: size) }
                .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
        case .idle, .starting, .failed:
            placeholder
        }
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "smartphone")
                .font(.system(size: 34, weight: .thin))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            switch session.status {
            case .starting:
                ProgressView().controlSize(.small)
            case .failed(let message):
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                Button("Retry") { start() }.buttonStyle(.glass).controlSize(.small)
            default:
                Button("Start", systemImage: "play.fill") { start() }
                    .buttonStyle(.glassProminent)
                    .tint(.green)
                    .controlSize(.small)
            }
        }
        .frame(width: cell.width, height: cell.height)
        .glassEffect(.regular, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay { border(size: cell) }
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture { viewModel.selection = device.id }
    }

    private var caption: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(session.status == .running ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 7, height: 7)
            Text(device.model).font(.caption.weight(.semibold)).lineLimit(1)
            if let version = device.androidVersion {
                Text("Android \(version)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if session.status == .running {
                Button("Stop", systemImage: "stop.fill") { session.stop() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Stop \(device.model)")
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 24)
        .glassEffect(
            isSelected ? .regular.tint(.accentColor.opacity(0.35)) : .regular, in: .capsule)
        .contentShape(.capsule)
        .onTapGesture { viewModel.selection = device.id }
    }

    private func border(size: CGSize) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(
                isSelected ? Color.accentColor : .white.opacity(0.16), lineWidth: isSelected ? 2.5 : 1)
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
    }

    private func fitted(in area: CGSize) -> CGSize {
        let video = session.videoSize
        guard video.width > 0, video.height > 0 else { return area }
        let scale = min(area.width / video.width, area.height / video.height)
        return CGSize(width: video.width * scale, height: video.height * scale)
    }

    private func start() {
        viewModel.selection = device.id
        Task { await session.start() }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
