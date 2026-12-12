import Foundation

@MainActor final class TransportSlots {
    // 令牌跨普通导航保留，直到 WebKit 实际完成或整个传输通道退役。
    private var active: [Lane: Set<UUID>] = [:]
    func acquire(_ lane: Lane) throws -> UUID {
        let limit = lane == .business ? 32 : 1
        guard active[lane, default: []].count < limit else { throw BridgeError(.busy) }
        let token = UUID()
        active[lane, default: []].insert(token)
        return token
    }
    @discardableResult
    func release(_ lane: Lane, _ token: UUID) -> Bool { active[lane]?.remove(token) != nil }
    func retire() { active.removeAll() }
}
