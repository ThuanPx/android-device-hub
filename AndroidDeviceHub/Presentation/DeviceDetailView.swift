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

    /// Full layout when there is room; drops the phone drawing, then the subtitle, as the window shrinks.
    private var idle: some View {
        ViewThatFits(in: .vertical) {
            idleContent(showPhone: true, showSubtitle: true)
            idleContent(showPhone: false, showSubtitle: true)
            idleContent(showPhone: false, showSubtitle: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AmbientBackground() }
    }

    private func idleContent(showPhone: Bool, showSubtitle: Bool) -> some View {
        VStack(spacing: 6) {
            if showPhone {
                GlassPhone(isBusy: session.status == .starting)
                    .padding(.bottom, 22)
            }
            Text(device.model).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.6)
            if showSubtitle { Text(subtitle).foregroundStyle(.secondary).lineLimit(1) }
            Button {
                Task { await session.start() }
            } label: {
                if session.status == .starting {
                    ProgressView().controlSize(.small).frame(width: 84)
                } else {
                    Label("Start", systemImage: "play.fill").frame(width: 84)
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(.green)
            .disabled(device.state != .device || session.status == .starting)
            .padding(.top, showPhone ? 16 : 8)
        }
        .padding(8)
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
                    .clipShape(.rect(cornerRadius: 22, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
                    .frame(
                        minWidth: proxy.size.width, minHeight: proxy.size.height)
            }
            .scrollDisabled(zoom <= 1)
        }
        .padding(16)
        .background { AmbientBackground() }
        .overlay(alignment: .bottom) {
            if !session.markedText.isEmpty {
                Text(session.markedText)
                    .font(.title3)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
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

/// Soft colored light behind the glass, so the material has something to refract.
struct AmbientBackground: View {
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            Circle().fill(.green.opacity(0.22)).frame(width: 420).blur(radius: 90)
                .offset(x: -170, y: -150)
            Circle().fill(.teal.opacity(0.22)).frame(width: 380).blur(radius: 90)
                .offset(x: 190, y: 170)
            Circle().fill(.blue.opacity(0.14)).frame(width: 300).blur(radius: 80)
                .offset(x: 200, y: -180)
        }
        .ignoresSafeArea()
    }
}

/// Phone drawn with the system glass material, in place of the old flat gradient.
private struct GlassPhone: View {
    let isBusy: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(.linearGradient(
                    colors: [.green.opacity(0.55), .teal.opacity(0.45)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                .padding(8)
            Image(systemName: "smartphone")
                .font(.system(size: 54, weight: .thin))
                .foregroundStyle(.white.opacity(0.9))
                .symbolEffect(.pulse, isActive: isBusy)
                .accessibilityHidden(true)
        }
        .frame(width: 140, height: 280)
        .glassEffect(.regular.tint(.green.opacity(0.18)), in: .rect(cornerRadius: 40, style: .continuous))
        .shadow(color: .green.opacity(0.25), radius: 30, y: 14)
    }
}
