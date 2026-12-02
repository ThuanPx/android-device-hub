import SwiftUI

struct DeviceSidebarView: View {
    @Bindable var viewModel: DeviceHubViewModel
    @State private var showWifiSheet = false

    var body: some View {
        List(selection: $viewModel.selection) {
            Section {
                ForEach(viewModel.filteredDevices) { device in
                    DeviceRow(
                        device: device, session: viewModel.existingSession(for: device),
                        showsCheckbox: viewModel.isMultiScreen && device.state == .device,
                        isChecked: Binding(
                            get: { viewModel.multiSelection.contains(device.id) },
                            set: { viewModel.setChecked($0, for: device) }),
                        onStart: { session in
                            viewModel.selection = device.id
                            Task { await session.start() }
                        })
                        .tag(device.id)
                        .contextMenu {
                            if device.id.contains(":") || device.id.contains("_adb-tls") {
                                Button("Disconnect", systemImage: "wifi.slash") {
                                    Task { await viewModel.disconnect(device) }
                                }
                            } else if device.state == .device {
                                Button("Switch to Wi-Fi", systemImage: "wifi") {
                                    Task { await viewModel.switchToWifi(device) }
                                }
                            }
                        }
                }
            } header: {
                HStack {
                    Text("Available")
                    Spacer()
                    if viewModel.isMultiScreen {
                        Button("All") { viewModel.checkAll(true) }
                        Button("None") { viewModel.checkAll(false) }
                    }
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
        .searchable(text: $viewModel.searchText, placement: .sidebar)
        .safeAreaInset(edge: .bottom) {
            Button("Connect over Wi-Fi…", systemImage: "wifi") { showWifiSheet = true }
                .buttonStyle(.glass)
                .controlSize(.regular)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .sheet(isPresented: $showWifiSheet) { WifiConnectSheet(viewModel: viewModel) }
        .overlay {
            if let message = viewModel.monitor.errorMessage {
                ContentUnavailableView(
                    "adb unavailable", systemImage: "exclamationmark.triangle",
                    description: Text(message))
            } else if viewModel.devices.isEmpty {
                ContentUnavailableView(
                    "No devices", systemImage: "iphone.slash",
                    description: Text("Connect an Android phone with USB debugging on."))
            } else if viewModel.filteredDevices.isEmpty {
                ContentUnavailableView.search(text: viewModel.searchText)
            }
        }
    }
}

private struct DeviceRow: View {
    let device: AndroidDevice
    let session: ScrcpySession?
    let showsCheckbox: Bool
    @Binding var isChecked: Bool
    let onStart: (ScrcpySession) -> Void

    private var isRunning: Bool { session?.status == .running }

    var body: some View {
        HStack(spacing: 10) {
            if showsCheckbox {
                Toggle(device.model, isOn: $isChecked)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help("Show \(device.model) in the grid")
            }
            Image(systemName: "smartphone")
                .font(.system(size: 15, weight: .regular))
                .frame(width: 32, height: 32)
                .glassEffect(.regular, in: .circle)
                .overlay(alignment: .bottomTrailing) {
                    if isRunning {
                        Circle()
                            .fill(.green)
                            .frame(width: 10, height: 10)
                            .overlay { Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5) }
                            .offset(x: 2, y: 2)
                    }
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.model).font(.headline).lineLimit(1)
                Text(device.state == .device ? device.id : device.state.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if let version = device.androidVersion {
                Text("Android \(version)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.primary.opacity(0.08), in: .capsule)
                    .fixedSize()
            }
            if let session, device.state == .device {
                control(for: session)
            }
        }
        .opacity(device.state == .device ? 1 : 0.5)
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func control(for session: ScrcpySession) -> some View {
        switch session.status {
        case .idle, .failed:
            Button("Start", systemImage: "play.fill") { onStart(session) }
                .buttonStyle(RoundActionStyle(tint: .green, symbolSize: 10))
                .help("Start")
        case .starting:
            ProgressView().controlSize(.small).frame(width: 26, height: 26)
        case .running:
            Button("Stop", systemImage: "stop.fill") { session.stop() }
                .buttonStyle(RoundActionStyle(tint: .red, symbolSize: 9))
                .help("Stop")
        }
    }
}

/// 26pt circular glass button with a small solid symbol; press feedback without moving layout.
private struct RoundActionStyle: ButtonStyle {
    let tint: Color
    let symbolSize: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: symbolSize, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(tint.opacity(configuration.isPressed ? 0.65 : 0.9), in: .circle)
            .overlay { Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.75) }
            .contentShape(.circle)
    }
}
