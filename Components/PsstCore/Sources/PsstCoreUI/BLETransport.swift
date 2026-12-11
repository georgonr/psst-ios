// PSST (LORA-CORE): CoreBluetooth transport for the MeshCore companion protocol — Nordic UART service: the app writes
// frames to RX (6e400002), the radio notifies frames on TX (6e400003); one write / notification = one frame.
// Pairing: the radio requires an authenticated bond (6-digit passkey). iOS shows the system PIN prompt on the first
// access to the encrypted characteristic (subscribing to TX); until the user has entered it the subscription fails
// with an authentication error, so it is retried. The peripheral identifier is remembered by the session.
// No `bluetooth-central` background mode: the link lives while the app runs.
@preconcurrency import CoreBluetooth
import Foundation
import PsstCoreKit

@MainActor
public final class PsstCoreBLETransport: NSObject, PsstCoreTransport {
    public static let serviceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    public static let rxUUID = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    public static let txUUID = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    public var onFrame: ((Data) -> Void)?
    public var onLinkState: ((PsstCoreLinkState) -> Void)?
    public var onBluetoothState: ((PsstCoreBluetoothState) -> Void)?
    public var onDiscovered: (([PsstCoreDiscoveredDevice]) -> Void)?
    public var targetID: UUID?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var tx: CBCharacteristic?
    private var wantScan = false
    private var wantConnect = false
    private var subscribeAttempts = 0
    private var discovered: [UUID: PsstCoreDiscoveredDevice] = [:]
    private var discoveryOrder: [UUID] = []

    override public init() {
        super.init()
    }

    /// Created lazily: creating the manager asks for the Bluetooth permission (only once LoRa is used).
    private func ensureCentral() {
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
    }

    // MARK: Scanning

    public func startScan() {
        wantScan = true
        discovered = [:]
        discoveryOrder = []
        onDiscovered?([])
        ensureCentral()
        if central?.state == .poweredOn {
            central?.scanForPeripherals(withServices: [Self.serviceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    public func stopScan() {
        wantScan = false
        central?.stopScan()
    }

    private func ingest(id: UUID, name: String, rssi: Int) {
        if discovered[id] == nil { discoveryOrder.append(id) }
        let previous = discovered[id]
        discovered[id] = PsstCoreDiscoveredDevice(id: id, advertisedName: name, rssi: rssi)
        if previous?.advertisedName != name || previous == nil {
            onDiscovered?(discoveryOrder.compactMap { discovered[$0] })
        }
    }

    // MARK: Connection

    public func connect() {
        wantConnect = true
        ensureCentral()
        onLinkState?(.connecting)
        guard central?.state == .poweredOn else { return } // continues in centralManagerDidUpdateState
        connectTarget()
    }

    private func connectTarget() {
        guard let central, let id = targetID else {
            onLinkState?(.disconnected)
            return
        }
        if let peripheral, peripheral.identifier == id, peripheral.state == .connected || peripheral.state == .connecting { return }
        guard let known = central.retrievePeripherals(withIdentifiers: [id]).first else {
            // Not known to iOS any more: scan and connect when it shows up.
            central.scanForPeripherals(withServices: [Self.serviceUUID], options: nil)
            return
        }
        peripheral = known
        known.delegate = self
        // iOS keeps the connect request open (no timeout) until the radio is in range.
        central.connect(known, options: nil)
    }

    public func disconnect() {
        wantConnect = false
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        rx = nil
        tx = nil
        onLinkState?(.disconnected)
    }

    public func send(_ frame: Data) {
        guard let peripheral, let rx else { return }
        peripheral.writeValue(frame, for: rx, type: .withResponse)
    }

    private func subscribe() {
        guard let peripheral, let tx else { return }
        peripheral.setNotifyValue(true, for: tx)
    }

    static func describe(_ state: CBManagerState) -> PsstCoreBluetoothState {
        switch state {
        case .poweredOn: .poweredOn
        case .poweredOff: .poweredOff
        case .unauthorized: .unauthorized
        case .unsupported: .unsupported
        default: .unknown
        }
    }
}

extension PsstCoreBLETransport: CBCentralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            onBluetoothState?(Self.describe(state))
            guard state == .poweredOn else {
                if peripheral != nil || wantConnect {
                    rx = nil
                    tx = nil
                    peripheral = nil
                    onLinkState?(.disconnected)
                }
                return
            }
            if wantScan { startScan() }
            if wantConnect { connectTarget() }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                           advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let id = peripheral.identifier
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            if wantScan { ingest(id: id, name: name, rssi: rssi) }
            if wantConnect, self.peripheral == nil, id == targetID {
                if !wantScan { central.stopScan() }
                self.peripheral = peripheral
                peripheral.delegate = self
                central.connect(peripheral, options: nil)
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            subscribeAttempts = 0
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            psstCoreLog.error("BLE connect failed")
            self.peripheral = nil
            onLinkState?(.disconnected)
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            rx = nil
            tx = nil
            self.peripheral = nil
            onLinkState?(.disconnected) // the session reconnects with a backoff
        }
    }
}

extension PsstCoreBLETransport: CBPeripheralDelegate {
    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
                psstCoreLog.error("BLE: no Nordic UART service")
                central?.cancelPeripheralConnection(peripheral)
                return
            }
            peripheral.discoverCharacteristics([Self.rxUUID, Self.txUUID], for: service)
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            for characteristic in service.characteristics ?? [] {
                if characteristic.uuid == Self.rxUUID { rx = characteristic }
                if characteristic.uuid == Self.txUUID { tx = characteristic }
            }
            guard rx != nil, tx != nil else {
                psstCoreLog.error("BLE: RX / TX characteristic missing")
                central?.cancelPeripheralConnection(peripheral)
                return
            }
            // The first access to the encrypted characteristic: iOS asks for the PIN here the first time.
            subscribe()
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                                       error: Error?) {
        let isNotifying = characteristic.isNotifying
        let failed = error != nil
        MainActor.assumeIsolated {
            guard characteristic.uuid == Self.txUUID else { return }
            if isNotifying, !failed {
                onLinkState?(.connected)
            } else if subscribeAttempts < 20 {
                // Typically "insufficient authentication" while the PIN prompt is open — try again shortly.
                subscribeAttempts += 1
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self?.subscribe()
                }
            } else {
                psstCoreLog.error("BLE: subscribing to TX failed")
                central?.cancelPeripheralConnection(peripheral)
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let value = characteristic.value
        let uuid = characteristic.uuid
        MainActor.assumeIsolated {
            guard uuid == Self.txUUID, error == nil, let value, !value.isEmpty else { return }
            onFrame?(value)
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if error != nil {
            MainActor.assumeIsolated { psstCoreLog.error("BLE write failed") }
        }
    }
}
