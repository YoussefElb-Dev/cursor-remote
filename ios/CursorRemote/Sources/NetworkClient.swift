import Foundation
import CryptoKit
import Network
import UIKit

struct DiscoveredLanHost: Identifiable, Hashable {
    let id: String
    let name: String
    let endpointDescription: String
}

@MainActor
final class RemoteConnectionClient: ObservableObject {
    @Published var isConnected = false
    @Published var route: ConnectionRoute = .demo
    @Published var latencyMs: Int = 12
    @Published var lastError: String?
    @Published var discoveredLanHosts: [DiscoveredLanHost] = []

    let crypto = CryptoEngine()
    var onHostPayload: ((Data) -> Void)?
    var onPairAccepted: ((HostInfo, String) -> Void)?
    var onPairRejected: ((String) -> Void)?

    private var webSocketTask: URLSessionWebSocketTask?
    private var sessionKey: SymmetricKey?
    private var sessionToken: String?
    private var activePairing: PairingQrPayload?
    private var bonjourBrowser: NWBrowser?
    private var offlineQueue: [[String: Any]] = []
    private var lastPingStarted: Date?

    func startBonjourDiscovery() {
        bonjourBrowser?.cancel()
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_cursorremote._tcp", domain: nil)
        let browser = NWBrowser(for: descriptor, using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts = results.compactMap { result -> DiscoveredLanHost? in
                if case let .service(name, _, _, _) = result.endpoint {
                    return DiscoveredLanHost(id: name, name: name, endpointDescription: "LAN Bonjour")
                }
                return nil
            }
            Task { @MainActor [weak self] in
                self?.discoveredLanHosts = hosts
            }
        }
        browser.start(queue: .global(qos: .utility))
        self.bonjourBrowser = browser
    }

    func connectAndPair(payload: PairingQrPayload, preferRelay: Bool = false) {
        disconnect()
        lastError = nil
        activePairing = payload
        let targetUrlString = (preferRelay ? payload.relayUrl : nil) ?? payload.lanUrl
        guard let url = URL(string: targetUrlString) else {
            lastError = "Invalid companion WebSocket URL."
            return
        }

        route = targetUrlString == payload.relayUrl ? .relay : .lan
        let task = URLSession.shared.webSocketTask(with: url)
        webSocketTask = task
        task.resume()
        listen()

        let deviceName = UIDevice.current.name
        let deviceId = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        let handshake: [String: Any] = [
            "type": "pair.complete",
            "deviceId": deviceId,
            "deviceName": deviceName,
            "clientPublicKey": crypto.publicKeyBase64,
            "pairingCode": payload.pairingCode
        ]
        sendRawDictionary(handshake)
    }

    func disconnect() {
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        sessionKey = nil
        sessionToken = nil
        isConnected = false
    }

    func sendEncryptedRpc(_ payload: [String: Any]) {
        guard isConnected, let sessionKey, let sessionToken else {
            offlineQueue.append(payload)
            return
        }
        do {
            let jsonData = try JSONSerialization.data(withJSONObject: payload)
            let nonce = AES.GCM.Nonce()
            let aad = Data(sessionToken.utf8)
            let sealed = try AES.GCM.seal(jsonData, using: sessionKey, nonce: nonce, authenticating: aad)
            let senderId = UIDevice.current.identifierForVendor?.uuidString ?? "ios-client"
            let envelope = EncryptedEnvelope(
                v: 1,
                type: "e2ee",
                sessionId: sessionToken,
                senderId: senderId,
                nonceBase64: Data(nonce).base64EncodedString(),
                ciphertextBase64: sealed.ciphertext.base64EncodedString(),
                tagBase64: sealed.tag.base64EncodedString(),
                ts: Int64(Date().timeIntervalSince1970 * 1000)
            )
            let encoded = try JSONEncoder().encode(envelope)
            if let text = String(data: encoded, encoding: .utf8) {
                webSocketTask?.send(.string(text)) { [weak self] err in
                    if let err {
                        Task { @MainActor [weak self] in
                            self?.lastError = err.localizedDescription
                        }
                    }
                }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func sendPing() {
        lastPingStarted = Date()
        sendEncryptedRpc(["type": "host.ping", "ts": Int64(Date().timeIntervalSince1970 * 1000)])
    }

    private func sendRawDictionary(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else { return }
        webSocketTask?.send(.string(text)) { [weak self] err in
            if let err {
                Task { @MainActor [weak self] in
                    self?.lastError = err.localizedDescription
                }
            }
        }
    }

    private func listen() {
        webSocketTask?.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self.handleIncoming(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleIncoming(text)
                        }
                    @unknown default:
                        break
                    }
                    self.listen()
                case .failure(let error):
                    self.isConnected = false
                    self.lastError = error.localizedDescription
                    if self.route == .lan, let pairing = self.activePairing, pairing.relayUrl != nil {
                        self.connectAndPair(payload: pairing, preferRelay: true)
                    }
                }
            }
        }
    }

    private func handleIncoming(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let type = json["type"] as? String {
            if type == "pair.accepted" {
                struct PairAccepted: Decodable { let host: HostInfo; let sessionToken: String }
                if let accepted = try? JSONDecoder().decode(PairAccepted.self, from: data),
                   let pairing = activePairing {
                    do {
                        sessionKey = try crypto.deriveSessionKey(remotePublicKeyBase64: pairing.hostPublicKey)
                        sessionToken = accepted.sessionToken
                        isConnected = true
                        onPairAccepted?(accepted.host, accepted.sessionToken)
                        flushOfflineQueue()
                        sendPing()
                    } catch {
                        lastError = error.localizedDescription
                    }
                }
                return
            }
            if type == "pair.rejected" {
                let reason = (json["reason"] as? String) ?? "Pairing rejected"
                lastError = reason
                onPairRejected?(reason)
                return
            }
            if type == "e2ee", let sessionKey,
               let envelope = try? JSONDecoder().decode(EncryptedEnvelope.self, from: data),
               let decrypted = try? crypto.decryptEnvelope(envelope, sessionKey: sessionKey) {
                if let pingStart = lastPingStarted,
                   let inner = try? JSONSerialization.jsonObject(with: decrypted) as? [String: Any],
                   (inner["type"] as? String) == "host.pong" {
                    latencyMs = max(1, Int(Date().timeIntervalSince(pingStart) * 1000))
                    lastPingStarted = nil
                }
                onHostPayload?(decrypted)
            }
        }
    }

    private func flushOfflineQueue() {
        let pending = offlineQueue
        offlineQueue.removeAll()
        for item in pending {
            sendEncryptedRpc(item)
        }
    }
}
