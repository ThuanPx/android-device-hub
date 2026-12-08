import SwiftUI

struct DeviceHubView: View {
    @State private var viewModel = DeviceHubViewModel()
    @State private var isDropTargeted = false
    @AppStorage(AppSettings.adbPathKey) private var adbPath = AppSettings.defaultAdbPath
    @AppStorage(AppSettings.serverPathKey) private var serverPath = AppSettings.defaultServerPath
    @AppStorage(AppSettings.maxSizeKey) private var maxSize = 0
    @AppStorage(AppSettings.bitRateKey) private var bitRate = 8
    @AppStorage(AppSettings.maxFPSKey) private var maxFPS = 0

    var body: some View {
        NavigationSplitView {
            DeviceSidebarView(viewModel: viewModel)
                .navigationSplitViewColumnWidth(min: 170, ideal: 300, max: 400)
        } detail: {
            detail
        }
        .navigationTitle(
            viewModel.isMultiScreen ? "Multi Screen" : viewModel.selectedDevice?.model ?? "Android Device Hub")
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .frame(minWidth: 220, minHeight: 160)
        .task { viewModel.start() }
        .onChange(of: viewModel.devices) { viewModel.reconcileSessions() }
        .onChange(of: settingsSignature) { viewModel.settingsChanged() }
        .modifier(DeviceHubDialogs(viewModel: viewModel))
    }

    /// Any change here makes idle sessions pick up the new adb path or stream options.
    private var settingsSignature: String {
        "\(adbPath)|\(serverPath)|\(maxSize)|\(bitRate)|\(maxFPS)"
    }

    private var subtitle: String {
        if viewModel.isMultiScreen {
            let shown = viewModel.multiDevices
            let streaming = shown.filter { viewModel.existingSession(for: $0)?.status == .running }.count
            return "\(shown.count) shown, \(streaming) streaming"
        }
        guard let device = viewModel.selectedDevice else { return "" }
        return device.androidVersion.map { "Android \($0)" } ?? ""
    }

    @ViewBuilder
    private var detail: some View {
        if viewModel.isMultiScreen {
            MultiScreenView(viewModel: viewModel)
        } else if let device = viewModel.selectedDevice {
            DeviceDetailView(
                device: device, session: viewModel.session(for: device))
                .id(device.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dropDestination(for: URL.self) { urls, _ in
                    guard device.state == .device else { return false }
                    Task { await viewModel.handleDrop(urls, on: device) }
                    return true
                } isTargeted: { isDropTargeted = $0 }
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(.tint, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                            .background(.tint.opacity(0.08), in: .rect(cornerRadius: 16))
                            .overlay { Label("Drop APK to install, other files go to Download", systemImage: "square.and.arrow.down").font(.title3) }
                            .padding(10)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let status = viewModel.installStatus[device.id] {
                        InstallBanner(status: status) { viewModel.dismissInstallStatus(for: device) }
                            .padding(16)
                    }
                }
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
        ToolbarItem {
            Toggle(
                "Multi Screen", systemImage: "square.grid.2x2",
                isOn: $viewModel.isMultiScreen
            )
            .toggleStyle(.button)
            .help("Show all devices at once")
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            Group {
                Button("Back", systemImage: "chevron.backward") { send(.back) }
                Button("Home", systemImage: "circle") { send(.home) }
                Button("Recents", systemImage: "square.on.square") { send(.recents) }
                Button("Rotate", systemImage: "rotate.right") { runningSession?.rotateDevice() }
            }
            .disabled(runningSession == nil)
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            Group {
                Button(
                    runningSession?.isRecording == true ? "Stop Recording" : "Record",
                    systemImage: runningSession?.isRecording == true
                        ? "stop.circle.fill" : "record.circle"
                ) {
                    guard let device = viewModel.selectedDevice else { return }
                    Task { await viewModel.toggleRecording(for: device) }
                }
                .tint(runningSession?.isRecording == true ? .red : nil)
                Button("Screenshot", systemImage: "camera") {
                    guard let device = viewModel.selectedDevice else { return }
                    Task { await viewModel.saveScreenshot(of: device) }
                }
                Button("Clear App Data", systemImage: "trash") {
                    guard let device = viewModel.selectedDevice else { return }
                    Task { await viewModel.requestClearData(for: device) }
                }
                .help("Clear data of the app in the foreground")
            }
            .disabled(runningSession == nil)
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            Menu("Device", systemImage: "ellipsis.circle") {
                Button("Power", systemImage: "power") { runningSession?.sendKey(26) }
                Button("Volume Up", systemImage: "speaker.plus") { runningSession?.sendKey(24) }
                Button("Volume Down", systemImage: "speaker.minus") { runningSession?.sendKey(25) }
                Divider()
                Button("Notifications", systemImage: "bell") { runningSession?.expandNotifications() }
                Button("Quick Settings", systemImage: "slider.horizontal.3") {
                    runningSession?.expandQuickSettings()
                }
                Button("Close Panels", systemImage: "chevron.up") { runningSession?.collapsePanels() }
                Divider()
                Button("Zoom In", systemImage: "plus.magnifyingglass") {
                    activeSession?.zoom = min(3, (activeSession?.zoom ?? 1) + 0.25)
                }
                Button("Zoom Out", systemImage: "minus.magnifyingglass") {
                    activeSession?.zoom = max(1, (activeSession?.zoom ?? 1) - 0.25)
                }
                Button("Fit to Window", systemImage: "arrow.up.left.and.arrow.down.right") {
                    activeSession?.zoom = 1
                }
                Divider()
                Toggle("Screen Off", isOn: Binding(
                    get: { runningSession?.isScreenOff ?? false },
                    set: { runningSession?.setScreenOff($0) }))
                Toggle("Stay Awake", isOn: Binding(
                    get: { runningSession?.stayAwake ?? false },
                    set: { runningSession?.setStayAwake($0) }))
                Toggle("Show Touches", isOn: Binding(
                    get: { runningSession?.showTouches ?? false },
                    set: { runningSession?.setShowTouches($0) }))
            }
            .disabled(runningSession == nil)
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

private struct InstallBanner: View {
    let status: InstallStatus
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            switch status {
            case .installing(let name):
                ProgressView().controlSize(.small)
                Text("Installing \(name)…")
            case .installed(let name):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Installed \(name)")
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).lineLimit(3).textSelection(.enabled)
            }
            if case .installing = status {} else {
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: 560)
    }
}

/// Confirmation and result dialogs, kept out of `body` so it type-checks quickly.
private struct DeviceHubDialogs: ViewModifier {
    @Bindable var viewModel: DeviceHubViewModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Clear data?",
                isPresented: Binding(
                    get: { viewModel.pendingClear != nil },
                    set: { if !$0 { viewModel.pendingClear = nil } }),
                presenting: viewModel.pendingClear
            ) { pending in
                Button("Clear \(pending.package)", role: .destructive) {
                    Task { await viewModel.confirmClearData(pending) }
                }
            } message: { pending in
                Text("This deletes all data of \(pending.package) on \(pending.device.model) and cannot be undone.")
            }
            .alert("Android Device Hub", isPresented: noticeBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.notice ?? "")
            }
            .alert("Error", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
    }

    private var noticeBinding: Binding<Bool> {
        Binding(get: { viewModel.notice != nil }, set: { if !$0 { viewModel.notice = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.errorMessage = nil } })
    }
}
