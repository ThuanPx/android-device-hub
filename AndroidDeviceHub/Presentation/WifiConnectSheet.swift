import SwiftUI

struct WifiConnectSheet: View {
    enum Mode: String, CaseIterable {
        case connect = "Connect"
        case pair = "Pair"
    }

    let viewModel: DeviceHubViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.connect
    @State private var address = ""
    @State private var code = ""
    @State private var result = ""
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect over Wi-Fi").font(.title2.bold())
            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch mode {
            case .connect:
                Text("Enter the phone's IP and port (Wireless debugging screen, or 5555 after \"Switch to Wi-Fi\").")
                    .foregroundStyle(.secondary)
                TextField("192.168.1.20:5555", text: $address)
            case .pair:
                Text("Android 11+: Wireless debugging → Pair device with pairing code.")
                    .foregroundStyle(.secondary)
                TextField("IP:port of the pairing dialog", text: $address)
                TextField("6-digit pairing code", text: $code)
            }

            if !result.isEmpty {
                Text(result).textSelection(.enabled).font(.callout)
            }

            HStack {
                Spacer()
                Button("Close") { dismiss() }
                Button(mode.rawValue) { run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || address.isEmpty || (mode == .pair && code.isEmpty))
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 440)
    }

    private func run() {
        isWorking = true
        Task {
            switch mode {
            case .connect: result = await viewModel.wifiConnect(address: address)
            case .pair: result = await viewModel.wifiPair(address: address, code: code)
            }
            isWorking = false
        }
    }
}
