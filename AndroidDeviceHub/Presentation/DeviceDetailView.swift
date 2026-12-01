import SwiftUI

struct DeviceDetailView: View {
    let device: AndroidDevice
    let session: ScrcpySession
    private var zoom: Double { session.zoom }

    var body: some View {
        switch session.status {
        case .idle, .starting:
            idle
        case .running:
            screen
        case .failed(let message):
            failed(message)
        }
    }

    private var idle: some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 28)
                .fill(.linearGradient(
                    colors: [.green.opacity(0.7), .teal.opacity(0.7)],
                    startPoint: .top, endPoint: .bottom))
                .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.8), lineWidth: 3) }
                .frame(width: 130, height: 270)
                .padding(.bottom, 24)
            Text(device.model).font(.title2.bold())
            Text(subtitle).foregroundStyle(.secondary)
            Button {
                Task { await session.start() }
            } label: {
                if session.status == .starting {
                    ProgressView().controlSize(.small).frame(width: 70)
                } else {
                    Text("Start").frame(width: 70)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(device.state != .device || session.status == .starting)
            .padding(.top, 14)
        }
    }

    private var subtitle: String {
        guard device.state == .device else { return device.state.label }
        return device.androidVersion.map { "Android \($0)" } ?? "Android"
    }

    private var screen: some View {
        GeometryReader { proxy in
            let size = fittedSize(in: proxy.size)
            ScrollView([.horizontal, .vertical]) {
                VideoDisplayView(
                    layer: session.displayLayer,
                    onTouch: { session.sendTouch($0, at: $1) },
                    onScroll: { session.sendScroll(at: $0, horizontal: $1, vertical: $2) },
                    onPinch: { session.pinch($0, at: $1, total: $2) },
                    onKey: { session.sendKey($0) },
                    onText: { session.sendText($0) },
                    onMarkedText: { session.markedText = $0 },
                    onCopy: { session.copyToMac(cut: $0) },
                    onPaste: { session.pasteFromMac() })
                    .frame(width: size.width, height: size.height)
                    .frame(
                        minWidth: proxy.size.width, minHeight: proxy.size.height)
            }
            .scrollDisabled(zoom <= 1)
        }
        .padding(12)
        .overlay(alignment: .bottom) {
            if !session.markedText.isEmpty {
                Text(session.markedText)
                    .font(.title3)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
            }
        }
    }

    private func fittedSize(in available: CGSize) -> CGSize {
        let video = session.videoSize
        guard video.width > 0, video.height > 0 else { return available }
        let scale = min(available.width / video.width, available.height / video.height)
        return CGSize(
            width: video.width * scale * zoom, height: video.height * scale * zoom)
    }

    private func failed(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Could not start \(device.model)", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Retry") { Task { await session.start() } }
        }
    }
}
