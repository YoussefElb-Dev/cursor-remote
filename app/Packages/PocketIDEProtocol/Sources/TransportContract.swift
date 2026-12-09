import Foundation

/// Phase 0 contract stub for the iOS client transport boundary (implemented in Phase 1a).
public enum TransportPathKind: String, Sendable, Codable {
    case directLAN
    case directP2P
    case relayWSS
}

public enum SubscriptionLevel: String, Sendable, Codable {
    case live
    case summary
    case none
}

public protocol PocketIDETransport: Sendable {
    var activePath: TransportPathKind { get async }
    func connect() async throws
    func disconnect() async
    func send(frame: Data) async throws
    func incomingFrames() -> AsyncThrowingStream<Data, Error>
}
