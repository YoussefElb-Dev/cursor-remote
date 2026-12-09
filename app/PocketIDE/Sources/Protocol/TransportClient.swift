import Foundation
import Network

public struct DiscoveredBridge: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let host: String
    public let port: Int
}

public struct TransportTelemetry: Equatable, Sendable {
    public var path: TransportPathKind = .directLAN
    public var isConnected: Bool = false
    public var rttMs: Int = 0
    public var clockOffsetMs: Int64 = 0
    public var framesReceived: UInt64 = 0
    public var framesSent: UInt64 = 0
    public var coalescedChunks: UInt64 = 0
    public var replayedEvents: UInt64 = 0
    public var lastReconnectReason: String = ""
}

public enum TransportPreference: String, Codable, CaseIterable, Identifiable {
    case autoDirectFirst = "auto"
    case lanOnly = "lan"
    case relayOnly = "relay"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .autoDirectFirst: return "Auto (Direct LAN → Relay)"
        case .lanOnly: return "Direct LAN Only"
        case .relayOnly: return "Encrypted Relay Only"
        }
    }
}

/// Discovers `_pocketide._tcp` desktop bridges on the local network via Bonjour.
@MainActor
public final class BonjourDiscovery: ObservableObject {
    @Published public private(set) var bridges: [DiscoveredBridge] = []
    private var browser: NWBrowser?

    public init() {}

    public func start() {
        stop()
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_pocketide._tcp", domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: descriptor, using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found: [DiscoveredBridge] = results.compactMap { result in
                switch result.endpoint {
                case .service(let name, _, _, _):
                    return DiscoveredBridge(id: name, name: name, host: "\(name).local", port: 8765)
                default:
                    return nil
                }
            }
            Task { @MainActor in
                self?.bridges = found
            }
        }
        browser.start(queue: .global(qos: .utility))
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }
}

/// Multiplexed transport client trying direct LAN first and falling back to zero-knowledge WSS relay.
public final class PocketIDETransportClient: @unchecked Sendable {
    public var onEnvelope: (@Sendable (WireEnvelope) -> Void)?
    public var onTelemetry: (@Sendable (TransportTelemetry) -> Void)?
    public var onConnected: (@Sendable (TransportPathKind) -> Void)?
    public var onDisconnected: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "com.pocketide.transport", qos: .userInitiated)
    private var urlSession: URLSession
    private var wsTask: URLSessionWebSocketTask?
    private var tcpConn: NWConnection?
    private var heartbeatTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?

    private var activeMachine: PairingMachine?
    private var deviceId: String = ""
    private var deviceName: String = "iPhone"
    private var preference: TransportPreference = .autoDirectFirst
    private var isStopped = true
    private var backoffSeconds: Double = 1.0
    private var telemetry = TransportTelemetry()

    public init() {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 10
        self.urlSession = URLSession(configuration: config)
    }

    public func connect(machine: PairingMachine, deviceId: String, deviceName: String, preference: TransportPreference) {
        queue.async {
            self.isStopped = false
            self.activeMachine = machine
            self.deviceId = deviceId
            self.deviceName = deviceName
            self.preference = preference
            self.backoffSeconds = 1.0
            self.teardownActiveSockets()
            self.attemptConnection()
        }
    }

    public func disconnect() {
        queue.async {
            self.isStopped = true
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.teardownActiveSockets()
            self.telemetry.isConnected = false
            self.emitTelemetry()
        }
    }

    public func send(_ envelope: WireEnvelope) {
        queue.async {
            guard let jsonData = try? JSONEncoder().encode(envelope) else { return }
            self.telemetry.framesSent += 1
            self.emitTelemetry()

            if let ws = self.wsTask {
                var frame = Data([WireFrameTag.json.rawValue])
                frame.append(jsonData)
                ws.send(.data(frame)) { _ in }
                return
            }

            if let tcp = self.tcpConn {
                var body = Data([WireFrameTag.json.rawValue])
                body.append(jsonData)
                var lengthBE = UInt32(body.count).bigEndian
                var packet = Data(bytes: &lengthBE, count: 4)
                packet.append(body)
                tcp.send(content: packet, completion: .contentProcessed { _ in })
            }
        }
    }

    private func teardownActiveSockets() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        tcpConn?.cancel()
        tcpConn = nil
    }

    private func attemptConnection() {
        guard !isStopped, let machine = activeMachine else { return }

        switch preference {
        case .lanOnly:
            connectDirectWebSocket(machine: machine, allowRelayFallback: false)
        case .relayOnly:
            connectRelayWebSocket(machine: machine)
        case .autoDirectFirst:
            if !machine.lanHost.isEmpty {
                connectDirectWebSocket(machine: machine, allowRelayFallback: !machine.relayURL.isEmpty)
            } else if !machine.relayURL.isEmpty {
                connectRelayWebSocket(machine: machine)
            } else {
                scheduleReconnect(reason: "No LAN host or Relay URL configured")
            }
        }
    }

    private func connectDirectWebSocket(machine: PairingMachine, allowRelayFallback: Bool) {
        let port = machine.httpPort > 0 ? machine.httpPort : 8765
        guard let url = URL(string: "ws://\(machine.lanHost):\(port)/ws?framing=json") else {
            if allowRelayFallback { connectRelayWebSocket(machine: machine) }
            return
        }
        openWebSocket(url: url, pathKind: .directLAN, fallbackToRelay: allowRelayFallback ? machine : nil)
    }

    private func connectRelayWebSocket(machine: PairingMachine) {
        let base = machine.relayURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty,
              let encodedMachine = machine.machineId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let encodedDevice = deviceId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "\(base)/ws/client?machine_id=\(encodedMachine)&device_id=\(encodedDevice)") else {
            scheduleReconnect(reason: "Invalid relay URL")
            return
        }
        openWebSocket(url: url, pathKind: .relayWSS, fallbackToRelay: nil)
    }

    private func openWebSocket(url: URL, pathKind: TransportPathKind, fallbackToRelay: PairingMachine?) {
        let task = urlSession.webSocketTask(with: url)
        self.wsTask = task
        task.resume()

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let hsPayload = HandshakeRequestPayload(
            minV: 1,
            maxV: 1,
            clientId: deviceId,
            clientName: deviceName,
            tsClientSend: nowMs,
            clientEphemeralPub: nil,
            framing: "json"
        )
        if let hsEnv = try? WireEnvelope.make(type: "handshake.request", idempotencyKey: nil, payload: hsPayload),
           let data = try? JSONEncoder().encode(hsEnv) {
            var frame = Data([WireFrameTag.json.rawValue])
            frame.append(data)
            task.send(.data(frame)) { [weak self] err in
                guard let self else { return }
                self.queue.async {
                    if let err {
                        if self.wsTask === task {
                            self.wsTask = nil
                        }
                        if let fallback = fallbackToRelay {
                            self.telemetry.lastReconnectReason = "Direct LAN unreachable; switching to Relay"
                            self.emitTelemetry()
                            self.connectRelayWebSocket(machine: fallback)
                        } else {
                            self.scheduleReconnect(reason: err.localizedDescription)
                        }
                        return
                    }
                    self.backoffSeconds = 1.0
                    self.telemetry.path = pathKind
                    self.telemetry.isConnected = true
                    self.emitTelemetry()
                    self.onConnected?(pathKind)
                    self.startHeartbeat()
                }
            }
        }

        receiveLoop(task: task, fallbackToRelay: fallbackToRelay)
    }

    private func receiveLoop(task: URLSessionWebSocketTask, fallbackToRelay: PairingMachine?) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard self.wsTask === task else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .data(let data):
                        self.handleBinaryFrame(data)
                    case .string(let text):
                        if let d = text.data(using: .utf8) {
                            self.decodeAndDispatchJSON(d)
                        }
                    @unknown default:
                        break
                    }
                    self.receiveLoop(task: task, fallbackToRelay: nil)
                case .failure(let err):
                    self.wsTask = nil
                    self.heartbeatTimer?.cancel()
                    self.heartbeatTimer = nil
                    self.telemetry.isConnected = false
                    self.emitTelemetry()
                    if let fallback = fallbackToRelay, !self.isStopped {
                        self.connectRelayWebSocket(machine: fallback)
                    } else {
                        self.onDisconnected?(err.localizedDescription)
                        self.scheduleReconnect(reason: err.localizedDescription)
                    }
                }
            }
        }
    }

    private func handleBinaryFrame(_ data: Data) {
        guard data.count >= 2 else { return }
        let tag = data[data.startIndex]
        let body = data.dropFirst()
        if tag == WireFrameTag.json.rawValue {
            decodeAndDispatchJSON(Data(body))
        }
    }

    private func decodeAndDispatchJSON(_ data: Data) {
        guard let env = try? JSONDecoder().decode(WireEnvelope.self, from: data) else { return }
        telemetry.framesReceived += 1

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if env.type == "handshake.response", let hs = try? env.decodePayload(HandshakeResponsePayload.self) {
            updateClockMetrics(t1: hs.tsClientSend ?? nowMs, t2: hs.tsServerRecv ?? nowMs, t3: hs.tsServerSend ?? nowMs, t4: nowMs)
        } else if env.type == "heartbeat", let hb = try? env.decodePayload(HeartbeatPayload.self) {
            updateClockMetrics(t1: hb.tsClientSend ?? nowMs, t2: hb.tsServerRecv ?? nowMs, t3: hb.tsServerSend ?? nowMs, t4: nowMs)
        } else if env.type == "message.delta", let md = try? env.decodePayload(MessageDeltaPayload.self), md.coalesced == true {
            telemetry.coalescedChunks += UInt64(max(1, md.coalescedCount ?? 1))
        }

        emitTelemetry()
        onEnvelope?(env)
    }

    private func updateClockMetrics(t1: Int64, t2: Int64, t3: Int64, t4: Int64) {
        let rtt = max(1, Int((t4 - t1) - (t3 - t2)))
        let offset = ((t2 - t1) + (t3 - t4)) / 2
        if telemetry.rttMs == 0 {
            telemetry.rttMs = rtt
            telemetry.clockOffsetMs = offset
        } else {
            telemetry.rttMs = Int(Double(telemetry.rttMs) * 0.7 + Double(rtt) * 0.3)
            telemetry.clockOffsetMs = Int64(Double(telemetry.clockOffsetMs) * 0.7 + Double(offset) * 0.3)
        }
    }

    private func startHeartbeat() {
        heartbeatTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self, self.telemetry.isConnected else { return }
            let hb = HeartbeatPayload(tsClientSend: Int64(Date().timeIntervalSince1970 * 1000), online: true)
            if let env = try? WireEnvelope.make(type: "heartbeat", idempotencyKey: nil, payload: hb) {
                self.send(env)
            }
        }
        timer.resume()
        heartbeatTimer = timer
    }

    private func scheduleReconnect(reason: String) {
        guard !isStopped else { return }
        telemetry.lastReconnectReason = reason
        emitTelemetry()
        reconnectWorkItem?.cancel()
        let delay = backoffSeconds
        backoffSeconds = min(15.0, backoffSeconds * 1.8)
        let work = DispatchWorkItem { [weak self] in
            self?.attemptConnection()
        }
        reconnectWorkItem = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func emitTelemetry() {
        let snap = telemetry
        onTelemetry?(snap)
    }

    // MARK: - Bridge HTTP Helpers (Pairing, Doctor, Audit, Kill Switch)

    public struct PairingCompleteResponse: Decodable, Sendable {
        public let sasCode: String
        public let bridgePubB64: String
        public let machineId: String
        public let machineName: String

        enum CodingKeys: String, CodingKey {
            case sasCode = "sas_code"
            case bridgePubB64 = "bridge_pub_b64"
            case machineId = "machine_id"
            case machineName = "machine_name"
        }
    }

    public static func completePairing(
        host: String,
        httpPort: Int,
        deviceId: String,
        deviceName: String,
        publicKeyB64: String,
        code: String
    ) async throws -> PairingCompleteResponse {
        guard let url = URL(string: "http://\(host):\(httpPort)/pair/complete") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 8
        let body: [String: String] = [
            "device_id": deviceId,
            "device_name": deviceName,
            "public_key_b64": publicKeyB64,
            "code": code,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Pairing rejected"
            throw NSError(domain: "PocketIDE.Pairing", code: (resp as? HTTPURLResponse)?.statusCode ?? 401, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        return try JSONDecoder().decode(PairingCompleteResponse.self, from: data)
    }

    public static func triggerKillSwitch(host: String, httpPort: Int) async throws {
        guard let url = URL(string: "http://\(host):\(httpPort)/kill-switch") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 5
        _ = try await URLSession.shared.data(for: req)
    }

    public static func fetchDoctorJSON(host: String, httpPort: Int) async throws -> String {
        guard let url = URL(string: "http://\(host):\(httpPort)/doctor") else { throw URLError(.badURL) }
        let (data, _) = try await URLSession.shared.data(from: url)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
