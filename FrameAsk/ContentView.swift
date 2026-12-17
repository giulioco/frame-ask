import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var frame: FrameConnection
    @State private var showSettings = false
    @State private var showLog = false

    init(frame: FrameConnection) {
        self.frame = frame
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    statusRow
                    if !app.hasAPIKey {
                        Button("Add your Anthropic API key") { showSettings = true }
                            .foregroundStyle(.orange)
                    }
                    Button {
                        app.askNow()
                    } label: {
                        Label(app.busy ? "Asking Claude..." : "Ask now", systemImage: "camera.viewfinder")
                    }
                    .disabled(frame.state != .ready || app.busy)
                } footer: {
                    Text("Tap the glasses to ask. Tap again to page through a long answer, or to dismiss it.")
                }

                Section("History") {
                    if app.history.isEmpty {
                        Text("Nothing yet").foregroundStyle(.secondary)
                    }
                    ForEach(app.history) { exchange in
                        ExchangeRow(exchange: exchange)
                    }
                }
            }
            .navigationTitle("Frame Ask")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showLog = true } label: { Image(systemName: "text.alignleft") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView(frame: frame) }
            .sheet(isPresented: $showLog) { LogView(lines: frame.log) }
        }
    }

    private var statusRow: some View {
        HStack {
            Circle()
                .fill(frame.state == .ready ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading) {
                Text(statusText)
                if let name = frame.deviceName {
                    Text(name).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var statusText: String {
        switch frame.state {
        case .bluetoothOff: "Bluetooth is off"
        case .unauthorized: "Allow Bluetooth in Settings"
        case .searching: "Looking for your Frame..."
        case .connecting: "Connecting (tap the glasses to wake them)"
        case .preparing: "Setting up the glasses..."
        case .ready: "Ready"
        }
    }
}

struct ExchangeRow: View {
    let exchange: Exchange

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let photo = exchange.photo {
                Image(uiImage: photo)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 4) {
                if let answer = exchange.answer {
                    Text(answer)
                } else if let error = exchange.error {
                    Text(error).foregroundStyle(.red)
                }
                Text(exchange.date, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled)
    }
}

struct LogView: View {
    let lines: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(Array(lines.enumerated().reversed()), id: \.offset) { _, line in
                Text(line).font(.caption.monospaced())
            }
            .navigationTitle("Log")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
