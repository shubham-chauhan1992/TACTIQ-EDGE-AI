import CoreBluetooth
import Foundation
import TactiQCore

/// Bluetooth side of the GoPro connection: finds a HERO camera, pairs (iOS shows
/// the system pairing prompt the first time; the camera must be in pairing mode),
/// reads its Wi-Fi name and password and switches its access point on.
final class GoProBLE: NSObject, ObservableObject {
    enum State: Equatable {
        case off, unauthorised, scanning, connecting(String), connected(String), apOn(ssid: String, password: String), failed(String)
    }

    @Published private(set) var state: State = .off
    @Published private(set) var found: [CBPeripheral] = []

    private var central: CBCentralManager?
    private var camera: CBPeripheral?
    private var chars: [String: CBCharacteristic] = [:]
    private var ssid: String?, password: String?
    private var wantScan = false
    private var readRetries = 0
    private var keepAlive: Timer?

    func scan() {
        wantScan = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        else { startScanIfReady() }
    }

    func connect(_ p: CBPeripheral) {
        central?.stopScan()
        camera = p
        p.delegate = self
        state = .connecting(p.name ?? "GoPro")
        central?.connect(p)
    }

    func disconnect() {
        keepAlive?.invalidate(); keepAlive = nil
        if let camera { central?.cancelPeripheralConnection(camera) }
        camera = nil; chars = [:]; ssid = nil; password = nil
        state = .off
    }

    /// Starts or stops recording on the GoPro's own card.
    func shutter(_ on: Bool) { write(GoPro.shutter(on: on), to: GoPro.command) }

    func setAccessPoint(_ on: Bool) { write(GoPro.apControl(on: on), to: GoPro.command) }

    private func write(_ bytes: [UInt8], to uuid: String) {
        guard let camera, let c = chars[uuid.uppercased()] else { return }
        camera.writeValue(Data(bytes), for: c, type: .withResponse)
    }

    private func startScanIfReady() {
        guard wantScan, let central, central.state == .poweredOn else { return }
        found = []
        state = .scanning
        central.scanForPeripherals(withServices: [CBUUID(string: GoPro.controlService)])
    }

    private func checkReady() {
        guard let ssid, let password else { return }
        state = .apOn(ssid: ssid, password: password)
    }
}

extension GoProBLE: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        switch c.state {
        case .poweredOn: startScanIfReady()
        case .unauthorized: state = .unauthorised
        case .poweredOff: state = .failed("Bluetooth is off.")
        default: break
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        if !found.contains(where: { $0.identifier == p.identifier }) { found.append(p) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        state = .connected(p.name ?? "GoPro")
        readRetries = 0
        // Keep the camera awake while we are connected (it otherwise powers off after its auto-off time).
        keepAlive?.invalidate()
        keepAlive = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.write(GoPro.keepAlivePacket, to: GoPro.settings)
        }
        p.discoverServices([CBUUID(string: GoPro.controlService), CBUUID(string: GoPro.wifiService)])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        state = .failed("Could not connect to the GoPro. Put it in pairing mode (Preferences › Wireless Connections › Connect Device › GoPro Quik) and try again.")
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        keepAlive?.invalidate(); keepAlive = nil
        if case .off = state { return }
        // Wi-Fi details already read stay usable: the feed runs over Wi-Fi, not Bluetooth.
        if case .apOn = state { return }
        state = .failed("Bluetooth connection to the GoPro closed.")
    }
}

extension GoProBLE: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for c in s.characteristics ?? [] {
            chars[c.uuid.uuidString.uppercased()] = c
            if c.properties.contains(.notify) { p.setNotifyValue(true, for: c) }
        }
        // Reading the Wi-Fi characteristics needs an encrypted link: iOS pairs here the first time.
        if let s = chars[GoPro.wifiSSID.uppercased()] { p.readValue(for: s) }
        if let pw = chars[GoPro.wifiPassword.uppercased()] { p.readValue(for: pw) }
        if chars[GoPro.command.uppercased()] != nil { setAccessPoint(true) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if let error {
            // The first read can fail while iOS is still pairing (insufficient encryption): retry a few times.
            let isWiFi = [GoPro.wifiSSID.uppercased(), GoPro.wifiPassword.uppercased()].contains(c.uuid.uuidString.uppercased())
            if isWiFi && readRetries < 10 {
                readRetries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak p] in p?.readValue(for: c) }
                state = .connected("\(p.name ?? "GoPro") (waiting for pairing)")
            } else {
                state = .failed("GoPro refused the request: \(error.localizedDescription). Check the GoPro is in pairing mode.")
            }
            return
        }
        guard let v = c.value else { return }
        switch c.uuid.uuidString.uppercased() {
        case GoPro.wifiSSID.uppercased(): ssid = String(data: v, encoding: .utf8); checkReady()
        case GoPro.wifiPassword.uppercased(): password = String(data: v, encoding: .utf8); checkReady()
        case GoPro.commandResponse.uppercased():
            if case let .error(code)? = GoPro.parseResponse([UInt8](v), expecting: 0x17) {
                state = .failed("GoPro could not switch on its Wi-Fi (code \(code)).")
            }
        default: break
        }
    }
}
