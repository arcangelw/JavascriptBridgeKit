typealias TransportReply = @MainActor (Result<String?, BridgeError>) -> Void
typealias Retirement = @MainActor (String) throws -> Void

enum Lane { case business, handshake, control }

@MainActor protocol DocumentTransport: AnyObject {
    var origin: BridgeOrigin? { get }
    func activate(_ session: DocumentSession, completion: @escaping TransportReply) throws
    func deliver(_ wire: String, to session: DocumentSession, lane: Lane, completion: @escaping TransportReply) throws
    func detach(_ session: DocumentSession) -> Retirement?
    func retireSlots()
    func uninstall()
}
