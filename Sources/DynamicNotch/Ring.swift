// 콜미 스마트링(R02/R06/R10, QRing 앱 계열) — 블루투스 LE.
// Read-only: battery, today's steps, live heart rate. Connects briefly and lets go,
// so the phone app can still sync. Protocol notes: github.com/hwkim3330/colmi-ring

import CoreBluetooth
import Foundation
import NotchKit

let ringService = CBUUID(string: "6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E")
let ringRX = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")  // write
let ringTX = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")  // notify

/// 16-byte frame: command, data, checksum (sum of the first 15 bytes).
func ringPacket(_ cmd: UInt8, _ data: [UInt8] = []) -> Data {
    var b = [UInt8](repeating: 0, count: 16)
    b[0] = cmd
    for (i, x) in data.prefix(14).enumerated() { b[1 + i] = x }
    b[15] = UInt8(b[0..<15].reduce(0) { $0 + Int($1) } & 0xFF)
    return Data(b)
}

/// Advertised names look like R06_44B4.
func looksLikeRing(_ name: String) -> Bool {
    name.range(of: #"^R\d\d_[0-9A-F]{4}$"#, options: .regularExpression) != nil
}

struct RingState {
    var name: String?
    var battery: Int?
    var charging = false
    var steps: Int?
    var meters: Int?
    var heart: Int?
    var heartAt: Date?
    var readAt: Date?
    var note: String?
}

enum RingJob { case read, heart }

/// QRing 앱처럼 한 번 붙으면 연결을 유지한다. 가만히 붙어 있는 연결은 반지 전기를 거의 안 쓰고,
/// 매번 새로 붙었다 끊는 것(광고·연결·서비스 찾기)이 훨씬 비싸다. 끊기면 다시 붙기를 기다린다.
final class RingLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private(set) var state = RingState()
    private(set) var job: RingJob?
    private(set) var ready = false
    var onChange: (() -> Void)?
    var verbose = false

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var deadline: DispatchWorkItem?
    private var quiet: DispatchWorkItem?
    private var scanStop: DispatchWorkItem?
    private var stepSum = 0, meterSum = 0
    private var beats: [Int] = []
    private let savedKey = "ringIdentifier", nameKey = "ringName"

    override init() {
        super.init()
        state.name = UserDefaults.standard.string(forKey: nameKey)
        central = CBCentralManager(delegate: self, queue: .main)
    }

    var bluetoothOn: Bool { central.state == .poweredOn }

    func run(_ j: RingJob) {
        if job != nil || !bluetoothOn { return }
        job = j
        state.note = j == .heart ? "심박 재는 중… 반지를 끼고 가만히 있어 주세요" : "읽는 중…"
        onChange?()
        after(&deadline, j == .heart ? 70 : 30) { [weak self] in
            guard let self else { return }
            self.finish(self.ready ? "응답 없음" : "반지가 연결 안 됨: 멀리 있거나 폰의 QRing이 잡고 있어요")
        }
        if ready { start() } else { attach() }
    }

    /// Forget the saved ring and pick the next one that shows up.
    func forget() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil; rx = nil; ready = false
        UserDefaults.standard.removeObject(forKey: savedKey)
        UserDefaults.standard.removeObject(forKey: nameKey)
        state = RingState()
        onChange?()
        run(.read)
    }

    // MARK: flow

    /// 저장된 반지면 바로 연결을 걸어 둔다(반지가 범위에 들어오면 붙는다). 처음이면 1분만 찾는다.
    private func attach() {
        guard bluetoothOn, peripheral == nil else { return }
        if let id = UserDefaults.standard.string(forKey: savedKey).flatMap(UUID.init(uuidString:)),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            use(p)
            return
        }
        // 같은 기기를 여러 번 받아야 이름이 늦게 오는 광고도 잡힌다
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        after(&scanStop, 60) { [weak self] in self?.central.stopScan() }
    }

    private func use(_ p: CBPeripheral) {
        peripheral = p
        if state.name == nil, let n = p.name, looksLikeRing(n) {
            state.name = n
            UserDefaults.standard.set(n, forKey: nameKey)
        }
        p.delegate = self
        central.connect(p)
    }

    private func after(_ slot: inout DispatchWorkItem?, _ secs: Double, _ f: @escaping () -> Void) {
        slot?.cancel()
        let w = DispatchWorkItem(block: f)
        slot = w
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: w)
    }

    private func send(_ cmd: UInt8, _ data: [UInt8] = []) {
        guard let p = peripheral, let c = rx else { return }
        if verbose { print("tx", ringPacket(cmd, data).map { String(format: "%02x", $0) }.joined()) }
        p.writeValue(ringPacket(cmd, data), for: c, type: .withoutResponse)
    }

    private func finish(_ note: String?) {
        deadline?.cancel(); quiet?.cancel()
        if job == .heart { send(0x6A, [1, 0, 0]) }  // 심박 LED 끄기
        job = nil
        state.note = note
        onChange?()
    }

    private func start() {
        switch job {
        case .read:
            send(0x03)  // battery, then steps once it answers
        case .heart:
            beats = []
            send(0x69, [1, 1])
        case nil:
            break
        }
    }

    private func handle(_ d: [UInt8]) {
        guard d.count >= 16 else { return }
        if verbose { print("rx", d.map { String(format: "%02x", $0) }.joined()) }
        switch d[0] {
        case 0x03:
            state.battery = Int(d[1])
            state.charging = d[2] != 0
            state.readAt = Date()
            onChange?()
            guard job == .read else { return }
            stepSum = 0; meterSum = 0
            send(0x43, [0, 0x0F, 0x00, 0x5F, 0x01])  // today's step log
            after(&quiet, 4) { [weak self] in self?.stepsDone() }
        case 0x43:
            guard job == .read else { return }
            if d[1] == 0xFF { stepsDone(); return }  // nothing logged today
            if d[1] == 0xF0 { return }               // header
            stepSum += Int(d[9]) | Int(d[10]) << 8
            meterSum += Int(d[11]) | Int(d[12]) << 8
            if Int(d[5]) == Int(d[6]) - 1 { stepsDone() } else { after(&quiet, 2) { [weak self] in self?.stepsDone() } }
        case 0x69:
            guard job == .heart else { return }
            if d[2] != 0 { finish(d[2] == 1 ? "반지를 끼지 않았거나 헐거워요" : "측정 오류 \(d[2])"); return }
            if d[3] > 0 {
                beats.append(Int(d[3]))
                state.heart = Int(d[3])
                state.heartAt = Date()
                state.note = "심박 \(d[3]) bpm… (\(beats.count)/6)"
                onChange?()
                if beats.count >= 6 {
                    state.heart = beats.sorted()[beats.count / 2]
                    finish(nil)
                }
            }
        default:
            break
        }
    }

    private func stepsDone() {
        guard job == .read else { return }
        state.steps = stepSum
        state.meters = meterSum
        finish(nil)
    }

    // MARK: CoreBluetooth

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn { attach() } else { peripheral = nil; rx = nil; ready = false }
        onChange?()
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData ad: [String: Any], rssi: NSNumber) {
        guard peripheral == nil else { return }
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        guard looksLikeRing(name) else { return }
        c.stopScan(); scanStop?.cancel()
        UserDefaults.standard.set(p.identifier.uuidString, forKey: savedKey)
        UserDefaults.standard.set(name, forKey: nameKey)
        state.name = name
        use(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([ringService])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p == peripheral else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            if self?.peripheral == p { self?.central.connect(p) }
        }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p == peripheral else { return }
        ready = false; rx = nil
        if job != nil { finish("연결이 끊겼어요") } else { onChange?() }
        c.connect(p)  // 다시 범위에 들어오면 알아서 붙는다 (기다리는 동안 전기 안 씀)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == ringService }) else { finish("반지 서비스를 못 찾음"); return }
        p.discoverCharacteristics([ringRX, ringTX], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        rx = s.characteristics?.first { $0.uuid == ringRX }
        guard rx != nil, let tx = s.characteristics?.first(where: { $0.uuid == ringTX }) else { finish("반지 서비스를 못 찾음"); return }
        p.setNotifyValue(true, for: tx)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == ringTX, c.isNotifying else { return }
        ready = true
        onChange?()
        if job != nil { start() }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if let v = c.value { handle([UInt8](v)) }
    }
}

/// 연결은 유지하고, 붙어 있는 연결로 1시간마다 배터리·걸음을 읽는다(새로 붙는 비용 없음).
/// 센서 탭을 열 때 10분이 지났으면 한 번 더 읽는다. 심박은 버튼을 눌렀을 때만(LED가 비싸다).
@MainActor
final class RingProvider {
    private let model: NotchModel
    private let link = RingLink()
    private var tabWatch: Any?
    private var timer: Timer?
    private var wasReady = false

    init(model: NotchModel) {
        self.model = model
        link.onChange = { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        model.onRingRead = { [weak self] in MainActor.assumeIsolated { self?.link.run(.read) } }
        model.onRingHeart = { [weak self] in MainActor.assumeIsolated { self?.link.run(.heart) } }
        // 블루투스 권한 창이 앱 시작과 겹치지 않게 조금 뒤에 처음 읽는다
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.link.run(.read) }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.link.ready == true { self?.link.run(.read) } }
        }
        tabWatch = model.$tab.combineLatest(model.$expanded).sink { [weak self] tab, open in
            MainActor.assumeIsolated {
                guard let self, open, tab == .sensors else { return }
                if (self.link.state.readAt.map { Date().timeIntervalSince($0) > 600 }) ?? true { self.link.run(.read) }
            }
        }
    }

    /// 연결이 (다시) 붙는 순간, 마지막 읽기가 10분보다 오래됐으면 한 번 읽는다.
    private func changed() {
        let nowReady = link.ready
        defer { wasReady = nowReady; publish() }
        guard nowReady, !wasReady, link.job == nil else { return }
        if (link.state.readAt.map { Date().timeIntervalSince($0) > 600 }) ?? true {
            DispatchQueue.main.async { [weak self] in self?.link.run(.read) }
        }
    }

    private func publish() {
        let s = link.state
        // 반지를 한 번도 못 찾았으면 줄 자체를 만들지 않는다
        guard s.name != nil || s.battery != nil || model.ring != nil else { return }
        var r = RingInfo()
        r.name = s.name; r.battery = s.battery; r.charging = s.charging
        r.steps = s.steps; r.meters = s.meters; r.heart = s.heart; r.heartAt = s.heartAt
        r.readAt = s.readAt; r.note = s.note ?? (link.ready ? nil : "연결 대기 중"); r.busy = link.job != nil
        if model.ring != r {
            if !r.busy, model.ring?.busy ?? true {
                DNLog.note("반지 \(s.name ?? "?") 배터리 \(s.battery.map(String.init) ?? "-") 걸음 \(s.steps.map(String.init) ?? "-") 심박 \(s.heart.map(String.init) ?? "-") \(s.note ?? "")")
            }
            model.ring = r
        }
    }
}
