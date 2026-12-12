struct OriginPolicy: Sendable {
    let allowed: Set<BridgeOrigin>

    func allows(_ page: BridgeOrigin?) -> Bool {
        guard let page else { return false }
        return allowed.contains(page)
    }

    func authorize(frame: BridgeOrigin?, request: BridgeOrigin?, page: BridgeOrigin?) throws -> BridgeOrigin {
        guard let frame, frame == request, frame == page, allows(page) else { throw BridgeError(.forbiddenOrigin) }
        return frame
    }

    func matches(_ session: DocumentSession, page: BridgeOrigin?) -> Bool {
        // 同一允许列表上的两个站点也不能共用一次握手。
        session.origin == page && allows(page)
    }
}
