import CoreBluetooth
import Foundation

/// Talks to Brilliant Labs Frame over Bluetooth LE.
///
/// Frame exposes one service with two characteristics: the phone writes Lua
/// (or raw data prefixed with 0x01) to TX, and Frame notifies on RX with
/// print() output (plain text) or raw data sent with frame.bluetooth.send()
/// (prefixed with 0x01). 0x03 alone breaks a running script, 0x04 alone resets
/// Frame and runs main.lua.
@MainActor
final class FrameConnection: NSObject, ObservableObject {
    enum State: Equatable {
        case bluetoothOff
        case unauthorized
        case searching
        case connecting
        case preparing
        case ready
    }

    @Published private(set) var state: State = .bluetoothOff
    @Published private(set) var deviceName: String?
    @Published private(set) var log: [String] = []

    /// Called with a complete JPEG after the glasses take a photo.
    var onImage: ((Data) -> Void)?

    static let serviceUUID = CBUUID(string: "7A230001-5475-A6A4-654C-8431F6AD49C4")
    static let txUUID = CBUUID(string: "7A230002-5475-A6A4-654C-8431F6AD49C4")
    static let rxUUID = CBUUID(string: "7A230003-5475-A6A4-654C-8431F6AD49C4")

    private enum Out {
        static let text: UInt8 = 0x10
        static let textEnd: UInt8 = 0x11
        static let capture: UInt8 = 0x12
        static let clear: UInt8 = 0x13
        static let status: UInt8 = 0x14
    }

    private enum In {
        static let imageChunk: UInt8 = 0x01
        static let imageEnd: UInt8 = 0x02
        static let hello: UInt8 = 0x05
    }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withResponse

    private var imageBuffer = Data()
    private var imageChunks = 0
    private var writeInFlight: CheckedContinuation<Void, Error>?
    private var writing = false
    private var printWaiters: [(prefix: String, continuation: CheckedContinuation<String, Error>)] = []
    private var prepareTask: Task<Void, Never>?

    private let savedPeripheralKey = "frameask.peripheral"

    override init() {
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "frameask.central"]
        )
    }

    // MARK: - Public

    /// Ask the glasses to take a photo, as if you had tapped them.
    func requestCapture() async throws {
        try await sendData([Out.capture])
    }

    /// Show an answer. Each page is up to six lines; taps page through.
    func show(pages: [[String]]) async throws {
        let text = pages.map { $0.joined(separator: "\n") }.joined(separator: "\u{0C}")
        try await sendMessage(Data(text.utf8))
    }

    /// Show a single short status line (e.g. an error).
    func showStatus(_ message: String) async throws {
        var payload = Data([Out.status])
        payload.append(Data(message.prefix(40).utf8))
        try await sendData(payload)
    }

    func clearDisplay() async throws {
        try await sendData([Out.clear])
    }

    /// Forget the paired glasses and search for new ones.
    func forget() {
        UserDefaults.standard.removeObject(forKey: savedPeripheralKey)
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        tx = nil
        deviceName = nil
        startSearching()
    }

    // MARK: - Connection

    private func startSearching() {
        guard central.state == .poweredOn else { return }
        state = .searching
        central.scanForPeripherals(withServices: [Self.serviceUUID])
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        deviceName = p.name
        state = .connecting
        // A pending connect never times out, so this also reconnects
        // automatically when the glasses wake up or come back in range.
        central.connect(p)
    }

    private func resumeKnownPeripheral() {
        if let p = peripheral {
            if p.state == .connected { p.discoverServices([Self.serviceUUID]) } else { connect(p) }
            return
        }
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.serviceUUID]).first {
            connect(p)
            return
        }
        if let idString = UserDefaults.standard.string(forKey: savedPeripheralKey),
           let id = UUID(uuidString: idString),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(p)
            return
        }
        startSearching()
    }

    /// Stop whatever is running, make sure our main.lua is installed and current, then restart it.
    private func prepare() async {
        state = .preparing
        do {
            try await write(Data([0x03]))  // break
            try await Task.sleep(nanoseconds: 300_000_000)
            let reply = try await evaluate("print('v:'..tostring(APP_VERSION))", expecting: "v:")
            if reply != "v:\(LuaApp.version)" {
                addLog("Installing app on glasses (\(reply) → v:\(LuaApp.version))")
                try await upload(file: "main.lua", contents: LuaApp.source)
            }
            try await write(Data([0x04]))  // reset: runs main.lua
            // main.lua says hello when it starts; don't wait forever for it.
            try await Task.sleep(nanoseconds: 3_000_000_000)
            if state == .preparing { state = .ready }
        } catch is CancellationError {
        } catch {
            addLog("Setup failed: \(error.localizedDescription)")
            if let peripheral { central.cancelPeripheralConnection(peripheral) }
        }
    }

    private func upload(file: String, contents: Data) async throws {
        try await write(Data("w=frame.file.open(\"\(file)\",\"write\")".utf8))
        try await write(Data("frame.bluetooth.receive_callback((function(d)w:write(d)end))".utf8))
        let chunkSize = maxWrite - 1
        var offset = 0
        while offset < contents.count {
            let end = min(offset + chunkSize, contents.count)
            var packet = Data([0x01])
            packet.append(contents[offset..<end])
            try await write(packet)
            offset = end
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        _ = try await evaluate("w:close();print('c')", expecting: "c")
        try await write(Data("frame.bluetooth.receive_callback(nil)".utf8))
    }

    // MARK: - Writing

    private var maxWrite: Int {
        guard let peripheral else { return 20 }
        return max(20, peripheral.maximumWriteValueLength(for: writeType))
    }

    /// Raw data for main.lua's receive callback: 0x01 prefix + payload.
    private func sendData(_ payload: [UInt8]) async throws {
        try await sendData(Data(payload))
    }

    private func sendData(_ payload: Data) async throws {
        guard state == .ready else { throw FrameError.notReady }
        var packet = Data([0x01])
        packet.append(payload)
        try await write(packet)
    }

    /// A message that may be longer than one packet: TEXT chunks then TEXT_END.
    private func sendMessage(_ body: Data) async throws {
        let chunkSize = maxWrite - 2
        var offset = 0
        repeat {
            let end = min(offset + chunkSize, body.count)
            var payload = Data([end == body.count ? Out.textEnd : Out.text])
            payload.append(body[offset..<end])
            try await sendData(payload)
            offset = end
        } while offset < body.count
    }

    /// Run a line of Lua and wait for the print() line that starts with `prefix`.
    private func evaluate(_ lua: String, expecting prefix: String, timeout: TimeInterval = 4) async throws -> String {
        let timeoutTask = Task { [weak self] in
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            self?.failPrintWaiter(prefix: prefix)
        }
        defer { timeoutTask.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            printWaiters.append((prefix, continuation))
            Task {
                do { try await self.write(Data(lua.utf8)) } catch { self.failPrintWaiter(prefix: prefix, error: error) }
            }
        }
    }

    private func failPrintWaiter(prefix: String, error: Error = FrameError.timeout) {
        guard let index = printWaiters.firstIndex(where: { $0.prefix == prefix }) else { return }
        printWaiters.remove(at: index).continuation.resume(throwing: error)
    }

    /// One write at a time; waits for the acknowledgement or for buffer space.
    private func write(_ data: Data) async throws {
        while writing { try await Task.sleep(nanoseconds: 5_000_000) }
        writing = true
        defer { writing = false }
        guard let peripheral, let tx, peripheral.state == .connected else { throw FrameError.notConnected }
        guard data.count <= maxWrite else { throw FrameError.packetTooLarge }
        if writeType == .withResponse {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                writeInFlight = continuation
                peripheral.writeValue(data, for: tx, type: .withResponse)
            }
        } else {
            while !peripheral.canSendWriteWithoutResponse {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            peripheral.writeValue(data, for: tx, type: .withoutResponse)
        }
    }

    // MARK: - Receiving

    private func handle(_ data: Data) {
        guard let first = data.first else { return }
        let bytes = [UInt8](data)
        if first == 0x01, bytes.count >= 2, [In.imageChunk, In.imageEnd, In.hello].contains(bytes[1]) {
            let body = Data(bytes.dropFirst(2))
            switch bytes[1] {
            case In.imageChunk:
                imageBuffer.append(body)
                imageChunks += 1
            case In.imageEnd:
                let expected = Int(String(decoding: body, as: UTF8.self)) ?? -1
                if expected != imageChunks {
                    addLog("Photo: got \(imageChunks) parts, expected \(expected)")
                }
                let image = imageBuffer
                imageBuffer = Data()
                imageChunks = 0
                if !image.isEmpty { onImage?(image) }
            case In.hello:
                addLog("Glasses app v\(String(decoding: body, as: UTF8.self)) running")
                if state == .preparing { state = .ready }
            default:
                break
            }
            return
        }

        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = printWaiters.firstIndex(where: { text.hasPrefix($0.prefix) }) {
            printWaiters.remove(at: index).continuation.resume(returning: text)
        } else if !text.isEmpty {
            addLog("Glasses: \(text)")
        }
    }

    private func connectionLost() {
        prepareTask?.cancel()
        prepareTask = nil
        tx = nil
        writeInFlight?.resume(throwing: FrameError.notConnected)
        writeInFlight = nil
        for waiter in printWaiters { waiter.continuation.resume(throwing: FrameError.notConnected) }
        printWaiters.removeAll()
        imageBuffer = Data()
        imageChunks = 0
    }

    private func addLog(_ line: String) {
        log.append(line)
        if log.count > 100 { log.removeFirst(log.count - 100) }
    }
}

enum FrameError: LocalizedError {
    case notConnected, notReady, timeout, packetTooLarge

    var errorDescription: String? {
        switch self {
        case .notConnected: "Glasses not connected"
        case .notReady: "Glasses not ready"
        case .timeout: "Glasses didn't answer"
        case .packetTooLarge: "Bluetooth packet too large"
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension FrameConnection: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn: resumeKnownPeripheral()
            case .unauthorized: state = .unauthorized
            default:
                connectionLost()
                state = .bluetoothOff
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            if let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first {
                peripheral = restored
                restored.delegate = self
                deviceName = restored.name
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        MainActor.assumeIsolated {
            guard state == .searching else { return }
            central.stopScan()
            connect(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: savedPeripheralKey)
            deviceName = peripheral.name
            addLog("Connected to \(peripheral.name ?? "Frame")")
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            addLog("Couldn't connect: \(error?.localizedDescription ?? "unknown error")")
            connect(peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            connectionLost()
            guard self.peripheral == peripheral else { return }
            addLog("Disconnected")
            connect(peripheral)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension FrameConnection: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else { return }
            peripheral.discoverCharacteristics([Self.txUUID, Self.rxUUID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for characteristic in service.characteristics ?? [] {
                if characteristic.uuid == Self.txUUID {
                    tx = characteristic
                    writeType = characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
                } else if characteristic.uuid == Self.rxUUID {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.rxUUID, characteristic.isNotifying, tx != nil else {
                if let error { addLog("Notifications failed: \(error.localizedDescription)") }
                return
            }
            prepareTask?.cancel()
            prepareTask = Task { await prepare() }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.rxUUID, let value = characteristic.value else { return }
            handle(value)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            let continuation = writeInFlight
            writeInFlight = nil
            if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
        }
    }
}

/// The Lua app that runs on the glasses, bundled from Lua/main.lua.
enum LuaApp {
    static let source: Data = {
        guard let url = Bundle.main.url(forResource: "main", withExtension: "lua"),
              let data = try? Data(contentsOf: url) else { return Data() }
        return data
    }()

    /// The APP_VERSION string declared in main.lua.
    static let version: String = {
        let text = String(decoding: source, as: UTF8.self)
        guard let match = text.firstMatch(of: /APP_VERSION\s*=\s*"([^"]*)"/) else { return "?" }
        return String(match.1)
    }()
}
