import Foundation
import IOBluetooth

enum ConnectionPhase: String {
    case disconnected
    case resolvingSDP = "resolving_sdp"
    case openingChannel = "opening_channel"
    case authenticating
    case ready
    case failed
}

/// Manages one IOBluetooth RFCOMM session, exact SDP resolution, mutual auth, and packet dispatch.
/// All IOBluetooth delegate callbacks run on the Main RunLoop; `transport` requests wait on a background queue.
final class BluetoothSession: NSObject, IOBluetoothRFCOMMChannelDelegate {
    let configTransport = RcspConfigTransport()

    var onPhaseChanged: ((ConnectionPhase, String?) -> Void)?
    var onLog: ((String) -> Void)?
    var onAuthenticated: ((ResolvedRFCOMMService) -> Void)?
    var onDisconnected: ((String?) -> Void)?
    var onIdentity: ((DeviceIdentity) -> Void)?
    var onBattery: ((BatteryStatus) -> Void)?
    var onNoiseState: ((NoiseState) -> Void)?
    var onNoiseAux: ((UInt8?, Bool?) -> Void)?
    var onLatencyState: ((Bool) -> Void)?
    var onEqProfile: ((Int) -> Void)?
    var onEqCustom: ((CustomEq) -> Void)?
    var onGestures: (([Int: GestureAssignment]) -> Void)?
    var onSpatialRecords: (([UInt16: Data]) -> Void)?

    private(set) var activeDevice: IOBluetoothDevice?
    private(set) var resolvedService: ResolvedRFCOMMService?
    private(set) var phase: ConnectionPhase = .disconnected
    private(set) var isAuthenticated = false

    private var rfcommChannel: IOBluetoothRFCOMMChannel?
    private var authSession: AuthSessionProtocol?
    private var authTimer: Timer?
    private var sdpTimeoutWorkItem: DispatchWorkItem?
    private var openTimeoutWorkItem: DispatchWorkItem?
    private var disconnectNotification: IOBluetoothUserNotification?

    private let streamParser = RcspStreamParser()
    private let batteryParser = BatteryStreamParser()
    private var attemptID: Int = 0

    override init() {
        super.init()
        configTransport.isConnected = { [weak self] in
            guard let self else { return false }
            return self.phase == .ready && self.isAuthenticated && self.rfcommChannel != nil
        }
        configTransport.sendFrame = { [weak self] data in
            self?.sendRaw(data)
        }
    }

    private func log(_ msg: String) {
        onLog?("[BT] \(msg)")
    }

    private func setPhase(_ newPhase: ConnectionPhase, detail: String? = nil) {
        phase = newPhase
        onPhaseChanged?(newPhase, detail)
    }

    func connect(to device: IOBluetoothDevice) {
        disconnect(reason: nil, notify: false)
        attemptID += 1
        let currentAttempt = attemptID
        activeDevice = device
        isAuthenticated = false
        resolvedService = nil
        streamParser.reset()
        batteryParser.reset()

        let name = device.name ?? device.addressString ?? "Unknown"
        log("開始連線至 \(name) (\(device.addressString ?? "no-addr"))")
        setPhase(.resolvingSDP, detail: "正在查詢耳機藍牙服務…")

        disconnectNotification = device.register(forDisconnectNotification: self, selector: #selector(handleDeviceDisconnect(_:device:)))

        // Start a bounded 8-second SDP lookup timeout.
        let sdpTimeout = DispatchWorkItem { [weak self] in
            guard let self, self.attemptID == currentAttempt, self.phase == .resolvingSDP else { return }
            self.failAttempt("SDP 服務查詢逾時，請確認耳機已開機並連線至 Mac。")
        }
        sdpTimeoutWorkItem = sdpTimeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: sdpTimeout)

        // Query all SDP services once so we can strictly match full 128-bit UUIDs locally.
        // (Passing 128-bit vendor UUIDs directly to macOS SDP filters can be unreliable on some controllers.)
        let status = device.performSDPQuery(self)
        if status != kIOReturnSuccess {
            sdpTimeout.cancel()
            sdpTimeoutWorkItem = nil
            failAttempt(String(format: "無法啟動藍牙 SDP 查詢（錯誤碼 0x%08X）。", status))
        }
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.phase == .resolvingSDP, device?.addressString == self.activeDevice?.addressString else {
                return
            }
            self.sdpTimeoutWorkItem?.cancel()
            self.sdpTimeoutWorkItem = nil

            guard status == kIOReturnSuccess else {
                self.failAttempt(String(format: "SDP 服務查詢失敗（0x%08X）。請在系統藍牙設定中確認耳機已連線。", status))
                return
            }

            guard let resolved = BluetoothSDPResolver.resolve(from: device) else {
                self.failAttempt("找不到可用的耳機控制服務（FD2D / XiaoAI / SPP）。已依安全規則中止連線。")
                return
            }

            self.resolvedService = resolved
            self.log("SDP 已解析服務 UUID=\(resolved.uuidString) channel=\(resolved.channelID) auth=\(resolved.authPolicy.rawValue)")
            self.openRFCOMM(on: device, service: resolved)
        }
    }

    private func openRFCOMM(on device: IOBluetoothDevice, service: ResolvedRFCOMMService) {
        let currentAttempt = attemptID
        setPhase(.openingChannel, detail: "正在開啟 RFCOMM 通道 \(service.channelID)…")

        let openTimeout = DispatchWorkItem { [weak self] in
            guard let self, self.attemptID == currentAttempt, self.phase == .openingChannel else { return }
            self.failAttempt("開啟 RFCOMM 通道逾時。")
        }
        openTimeoutWorkItem = openTimeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: openTimeout)

        var channel: IOBluetoothRFCOMMChannel?
        let status = device.openRFCOMMChannelAsync(&channel, withChannelID: service.channelID, delegate: self)
        if status != kIOReturnSuccess {
            openTimeout.cancel()
            openTimeoutWorkItem = nil
            failAttempt(String(format: "無法開啟 RFCOMM 通道 %d（0x%08X）。", service.channelID, status))
            return
        }
        rfcommChannel = channel
    }

    // MARK: - IOBluetoothRFCOMMChannelDelegate

    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            guard let self, rfcommChannel === self.rfcommChannel else { return }
            self.openTimeoutWorkItem?.cancel()
            self.openTimeoutWorkItem = nil

            guard error == kIOReturnSuccess else {
                self.failAttempt(String(format: "RFCOMM 通道開啟失敗（0x%08X）。", error))
                return
            }
            guard let service = self.resolvedService else {
                self.failAttempt("遺失已解析的藍牙服務資訊。")
                return
            }
            self.beginAuthentication(service: service)
        }
    }

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard dataLength > 0, let ptr = dataPointer else { return }
        let chunk = Data(bytes: ptr, count: dataLength)
        DispatchQueue.main.async { [weak self] in
            guard let self, rfcommChannel === self.rfcommChannel else { return }
            self.handleIncomingData(chunk)
        }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        DispatchQueue.main.async { [weak self] in
            guard let self, rfcommChannel === self.rfcommChannel else { return }
            self.log("RFCOMM 通道已關閉")
            self.disconnect(reason: "耳機連線已中斷。", notify: true)
        }
    }

    @objc private func handleDeviceDisconnect(_ notification: IOBluetoothUserNotification!, device: IOBluetoothDevice!) {
        DispatchQueue.main.async { [weak self] in
            guard let self, device?.addressString == self.activeDevice?.addressString else { return }
            self.log("藍牙裝置已中斷連線")
            self.disconnect(reason: "耳機已中斷連線。", notify: true)
        }
    }

    // MARK: - Authentication

    private func beginAuthentication(service: ResolvedRFCOMMService) {
        setPhase(.authenticating, detail: "正在與耳機進行雙向安全驗證…")
        log("Auth policy=\(service.authPolicy.rawValue) state=authenticating")

        let sendBlock: (Data) -> Void = { [weak self] data in
            self?.sendRaw(data)
        }
        let traceBlock: (String) -> Void = { [weak self] msg in
            self?.log(msg)
        }

        let session: AuthSessionProtocol
        switch service.authPolicy {
        case .commandAuth:
            session = CommandAuthSession(send: sendBlock, trace: traceBlock)
        case .rawAuth:
            session = RawAuthSession(send: sendBlock, trace: traceBlock)
        case .auto:
            failAttempt("無法決定驗證方式。")
            return
        }

        authSession = session
        do {
            try session.start()
        } catch {
            failAttempt("耳機驗證啟動失敗：\(error.localizedDescription)")
            return
        }

        // Poll auth retries & timeouts cleanly on the main RunLoop.
        authTimer?.invalidate()
        authTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self, let auth = self.authSession else { return }
            if auth.authenticated {
                self.authTimer?.invalidate()
                self.authTimer = nil
                return
            }
            do {
                try auth.tick()
            } catch {
                self.failAttempt("耳機驗證失敗：\(error.localizedDescription)")
            }
        }
    }

    private func handleIncomingData(_ data: Data) {
        if phase == .authenticating, let auth = authSession {
            do {
                let trailingFrames = try auth.feed(data)
                if auth.authenticated {
                    authTimer?.invalidate()
                    authTimer = nil
                    isAuthenticated = true
                    setPhase(.ready, detail: "已連線並完成驗證")
                    if let service = resolvedService {
                        log("Session policy=\(service.authPolicy.rawValue) ready=true authenticated=true")
                        onAuthenticated?(service)
                    }
                    for frame in trailingFrames {
                        dispatchNormalData(frame)
                    }
                }
            } catch {
                failAttempt("耳機驗證失敗：\(error.localizedDescription)")
            }
            return
        }

        guard phase == .ready, isAuthenticated else { return }
        dispatchNormalData(data)
    }

    private func dispatchNormalData(_ data: Data) {
        let packets = streamParser.feed(data)
        guard !packets.isEmpty else { return }

        let sessionGen = configTransport.generation

        // Identity parsing (opcode 0x02 response)
        for packet in packets where packet.opcode == 0x02 && !packet.isCommand && RcspCodec.isSupportedTarget(flags: packet.flags) {
            let bytes = Array(packet.payload)
            if bytes.count >= 2 && bytes[0] == 0 {
                if let identity = RcspCodec.parseIdentityFields(Data(bytes.dropFirst(2))) {
                    onIdentity?(identity)
                }
            }
        }

        // Config request/response correlation
        configTransport.feedPackets(packets)

        // Battery stream
        let batteries = batteryParser.feedPackets(packets)
        if let latest = batteries.last {
            onBattery?(latest)
        }

        // Unsolicited notifications & ACKs
        for packet in packets {
            if packet.opcode == 0x50 || packet.opcode == 0x51 {
                if let cmdAuth = authSession as? CommandAuthSession, cmdAuth.authenticated {
                    _ = try? cmdAuth.feed(packet.rawData)
                }
                continue
            }
            guard RcspCodec.isSupportedTarget(flags: packet.flags) else { continue }

            if packet.opcode == 0xF4 {
                let offset = packet.isCommand ? 1 : 2
                let bytes = Array(packet.payload)
                guard bytes.count >= offset else { continue }
                if offset == 2 && bytes[0] != 0 { continue }
                let body = Data(bytes.dropFirst(offset))
                if let records = try? parseConfigRecords(body) {
                    configTransport.notify(session: sessionGen, records: records)

                    if let noiseVal = records[NoiseProtocol.configNoise],
                       let state = try? NoiseProtocol.parseNoiseState(encodeConfigRecord(configID: NoiseProtocol.configNoise, value: noiseVal)) {
                        onNoiseState?(state)
                    }
                    var wearUpdate: UInt8?
                    var adaptiveUpdate: Bool?
                    if let wearVal = records[NoiseProtocol.configWear], wearVal.count == 1 {
                        wearUpdate = wearVal[wearVal.startIndex]
                    }
                    if let adapVal = records[NoiseProtocol.configAdaptive], adapVal.count == 1, adapVal[adapVal.startIndex] <= 1 {
                        adaptiveUpdate = adapVal[adapVal.startIndex] == 1
                    }
                    if wearUpdate != nil || adaptiveUpdate != nil {
                        onNoiseAux?(wearUpdate, adaptiveUpdate)
                    }
                    if let latVal = records[LatencyProtocol.configID], latVal.count == 1, latVal[latVal.startIndex] <= 1 {
                        onLatencyState?(latVal[latVal.startIndex] == 1)
                    }
                    if let eqVal = records[EqualizerProtocol.configProfile], eqVal.count == 1 {
                        onEqProfile?(Int(eqVal[eqVal.startIndex]))
                    }
                    if let customVal = records[EqualizerProtocol.configCustom],
                       let custom = try? EqualizerProtocol.parseCustomEq(encodeConfigRecord(configID: EqualizerProtocol.configCustom, value: customVal)) {
                        onEqCustom?(custom)
                    }
                    if records[2] != nil || records[80] != nil,
                       let gestures = try? GestureProtocol.parseRecordMap(records, physical: true) {
                        onGestures?(gestures)
                    }
                    onSpatialRecords?(records)
                }
            } else if packet.opcode == 0x0E {
                guard packet.isCommand, !packet.payload.isEmpty else { continue }
                if (try? RcspCodec.parseInfoFields(Data(packet.payload.dropFirst(1)))) == nil {
                    continue
                }
            } else {
                continue
            }

            if packet.isCommand && packet.requestsAck, let seq = packet.payload.first {
                sendRaw(RcspCodec.buildNotificationAck(opcode: packet.opcode, sequence: seq))
            }
        }
    }

    // MARK: - Sending & Cleanup

    func sendRaw(_ data: Data) {
        let performSend = { [weak self] in
            guard let self, let channel = self.rfcommChannel else { return }
            var bytes = Array(data)
            let len = UInt16(bytes.count)
            let status = bytes.withUnsafeMutableBytes { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return channel.writeSync(base, length: len)
            }
            if status != kIOReturnSuccess {
                self.log(String(format: "writeSync 失敗（0x%08X）", status))
            }
        }
        if Thread.isMainThread {
            performSend()
        } else {
            DispatchQueue.main.async(execute: performSend)
        }
    }

    private func failAttempt(_ message: String) {
        log("連線失敗：\(message)")
        cleanupResources()
        isAuthenticated = false
        resolvedService = nil
        configTransport.reset(reason: message)
        setPhase(.failed, detail: message)
        onDisconnected?(message)
    }

    func disconnect(reason: String? = nil, notify: Bool = true) {
        cleanupResources()
        isAuthenticated = false
        resolvedService = nil
        activeDevice = nil
        configTransport.reset(reason: reason ?? "已中斷連線")
        setPhase(.disconnected, detail: reason)
        if notify {
            onDisconnected?(reason)
        }
    }

    private func cleanupResources() {
        sdpTimeoutWorkItem?.cancel()
        sdpTimeoutWorkItem = nil
        openTimeoutWorkItem?.cancel()
        openTimeoutWorkItem = nil
        authTimer?.invalidate()
        authTimer = nil
        authSession?.abort(reason: "連線已關閉")
        authSession = nil

        if let note = disconnectNotification {
            note.unregister()
            disconnectNotification = nil
        }

        if let ch = rfcommChannel {
            rfcommChannel = nil
            ch.setDelegate(nil)
            ch.close()
        }
        streamParser.reset()
        batteryParser.reset()
    }
}
