import SwiftUI

struct DeviceHubView: View {
    @State private var viewModel = DeviceHubViewModel()
    @AppStorage(AppSettings.adbPathKey) private var adbPath = AppSettings.defaultAdbPath
    @AppStorage(AppSettings.serverPathKey) private var serverPath = AppSettings.defaultServerPath

    var body: some View {
        NavigationSplitView {
            DeviceSidebarView(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 400)
        } detail: {
            detail
        }
        .navigationTitle(viewModel.selectedDevice?.model ?? "Android Device Hub")
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .frame(minWidth: 760, minHeight: 520)
        .task { viewModel.start() }
        .onChange(of: viewModel.devices) { viewModel.reconcileSessions() }
        .onChange(of: adbPath) { viewModel.settingsChanged() }
        .onChange(of: serverPath) { viewModel.settingsChanged() }
        .alert(
            "Error",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var subtitle: String {
        guard let device = viewModel.selectedDevice else { return "" }
        return device.androidVersion.map { "Android \($0)" } ?? ""
    }

    @ViewBuilder
    private var detail: some View {
        if let device = viewModel.selectedDevice {
            DeviceDetailView(
                device: device, session: viewModel.session(for: device))
                .id(device.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Select a device", systemImage: "smartphone")
        }
    }

    private var runningSession: ScrcpySession? {
        guard let device = viewModel.selectedDevice else { return nil }
        let session = viewModel.session(for: device)
        return session.status == .running ? session : nil
    }

    private var activeSession: ScrcpySession? {
        guard let device = viewModel.selectedDevice else { return nil }
        let session = viewModel.session(for: device)
        switch session.status {
        case .starting, .running: return session
        case .idle, .failed: return nil
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Group {
                Button("Back", systemImage: "chevron.backward") { send(.back) }
                Button("Home", systemImage: "circle") { send(.home) }
                Button("Recents", systemImage: "square.on.square") { send(.recents) }
            }
            .disabled(runningSession == nil)
        }
        ToolbarItemGroup {
            Group {
                Button("Screenshot", systemImage: "camera") {
                    guard let device = viewModel.selectedDevice else { return }
                    Task { await viewModel.saveScreenshot(of: device) }
                }
                Button("Zoom Out", systemImage: "minus.magnifyingglass") {
                    activeSession?.zoom = max(1, (activeSession?.zoom ?? 1) - 0.25)
                }
                Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") {
                    activeSession?.zoom = 1
                }
                Button("Zoom In", systemImage: "plus.magnifyingglass") {
                    activeSession?.zoom = min(3, (activeSession?.zoom ?? 1) + 0.25)
                }
            }
            .disabled(runningSession == nil)
        }
        ToolbarItem {
            Toggle(
                "Control", systemImage: "cursorarrow.click",
                isOn: Binding(
                    get: { activeSession?.controlEnabled ?? true },
                    set: { activeSession?.controlEnabled = $0 })
            )
            .toggleStyle(.button)
            .help("Send mouse and keyboard input to the phone")
            .disabled(activeSession == nil)
        }
        ToolbarItem {
            Button("Stop", systemImage: "stop.fill") { activeSession?.stop() }
                .disabled(activeSession == nil)
        }
    }

    private func send(_ key: AndroidKey) {
        guard let device = viewModel.selectedDevice else { return }
        Task { await viewModel.sendKey(key, to: device) }
    }
}
