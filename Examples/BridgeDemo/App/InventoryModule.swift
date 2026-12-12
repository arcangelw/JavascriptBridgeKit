import JavascriptBridgeKit

struct InventoryQuery: Codable, Sendable { let sku: String }
struct InventoryResponse: Codable, Sendable { let quantity: Int }
private struct InvalidInventorySample: Codable, Sendable { let quantity: String }

@MainActor final class InventoryModule {
    private(set) var quantity = 7
    private var registration: BridgeRegistration?
    private weak var owner: WebBridge?
    var didRead: ((Int) -> Void)?

    var installed: Bool { owner != nil && registration != nil }

    func install(on bridge: WebBridge) throws {
        guard !installed else { throw BridgeError(.duplicateMethod) }
        registration = try bridge.install { batch in
            try batch.register("inventory.read", input: InventoryQuery.self, output: InventoryResponse.self) {
                [self] query in
                guard query.sku == "A1" else { throw BridgeError(.invalidPayload) }
                let snapshot = InventoryResponse(quantity: quantity)
                didRead?(snapshot.quantity)
                return snapshot
            }
            // 故意返回字符串数量，让网页演示如何拒绝类型错误并保留有效库存。
            try batch.register("inventory.sample", input: InventoryQuery.self, output: InvalidInventorySample.self) {
                query in
                guard query.sku == "A1" else { throw BridgeError(.invalidPayload) }
                return InvalidInventorySample(quantity: "7")
            }
        }
        owner = bridge
    }

    func stock() async throws {
        guard let owner else { throw BridgeError(.methodNotFound) }
        guard owner.state == .ready else { throw BridgeError(.notReady) }
        guard quantity < 9_007_199_254_740_991 else { throw BridgeError(.invalidPayload) }
        // 先提交库存，再通知网页。即便通知失败，已入库的数量仍然有效。
        quantity += 1
        try await owner.emit("inventory.changed", InventoryResponse(quantity: quantity))
    }

    func uninstall() {
        let current = registration
        registration = nil
        owner = nil
        current?.uninstall()
    }
}
