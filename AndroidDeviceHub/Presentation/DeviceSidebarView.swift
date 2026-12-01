import SwiftUI

struct DeviceSidebarView: View {
    @Bindable var viewModel: DeviceHubViewModel
    @State private var showWifiSheet = false

    var body: some View {
        List(selection: $viewModel.selection) {
            Section("Available") {
                ForEach(viewModel.filteredDevices) { device in
                    DeviceRow(device: device, session: viewModel.existingSession(for: device))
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

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "smartphone")
                .font(.title3)
                .frame(width: 34, height: 34)
                .glassEffect(
                    .regular.tint(session?.status == .running ? .green.opacity(0.45) : nil),
                    in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.model).font(.headline)
                Text(device.state == .device ? device.id : device.state.label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let version = device.androidVersion {
                Text(version).foregroundStyle(.secondary)
            }
            if let session, device.state == .device {
                switch session.status {
                case .idle, .failed:
                    Button("Start", systemImage: "play.fill") { Task { await session.start() } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                case .starting:
                    ProgressView().controlSize(.small)
                case .running:
                    Button("Stop", systemImage: "stop.fill") { session.stop() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.green)
                }
            }
        }
        .opacity(device.state == .device ? 1 : 0.5)
        .padding(.vertical, 2)
    }
}
