import SwiftUI

struct DeviceSidebarView: View {
    @Bindable var viewModel: DeviceHubViewModel

    var body: some View {
        List(selection: $viewModel.selection) {
            Section("Available") {
                ForEach(viewModel.filteredDevices) { device in
                    DeviceRow(device: device)
                        .tag(device.id)
                }
            }
        }
        .searchable(text: $viewModel.searchText, placement: .sidebar)
        .overlay {
            if viewModel.devices.isEmpty {
                ContentUnavailableView(
                    "No devices", systemImage: "iphone.slash",
                    description: Text("Connect an Android phone with USB debugging on."))
            }
        }
    }
}

private struct DeviceRow: View {
    let device: AndroidDevice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "smartphone")
                .font(.title3)
                .frame(width: 32, height: 32)
                .background(.quaternary, in: .circle)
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
        }
        .opacity(device.state == .device ? 1 : 0.5)
        .padding(.vertical, 2)
    }
}
