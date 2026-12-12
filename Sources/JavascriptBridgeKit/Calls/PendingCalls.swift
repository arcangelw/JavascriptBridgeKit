import Foundation

enum OutgoingKind: String { case call, event }

@MainActor final class PendingCalls {
    typealias Delivery =
        @MainActor (String, Lane, @escaping @MainActor (Result<String, BridgeError>) -> Void) throws -> Void

    private struct Ticket: Equatable, Sendable {
        let session: SessionKey
        let id: String
        // 同一会话内也可能复用请求 ID，迟到的完成和取消必须匹配这一次等待。
        let identity = UUID()
    }

    private struct Wait {
        let ticket: Ticket
        let gate: ReplyGate
        let notify: @MainActor () -> Void
    }

    private var waits: [String: Wait] = [:]
    private let clock: RuntimeClock

    init(clock: RuntimeClock) { self.clock = clock }

    func take(_ session: SessionKey, reason: BridgeError.Code) -> [Settlement] {
        var settlements: [Settlement] = []
        for (id, wait) in waits where wait.ticket.session == session {
            waits[id] = nil
            if let settle = wait.gate.take(.failure(BridgeError(reason))) { settlements.append(settle) }
        }
        return settlements
    }

    func send(
        _ kind: OutgoingKind, name: String, payload: JSONValue, to session: DocumentSession, id: String,
        deadline: UInt64, deliver: @escaping Delivery
    ) async throws -> String {
        guard waits.count < 32 else { throw BridgeError(.busy) }
        guard waits[id] == nil else { throw BridgeError(.duplicateRequest) }
        let ticket = Ticket(session: session.key, id: id)
        let wire = try Wire.envelope(
            ["kind": .string(kind.rawValue), "name": .string(name), "payload": payload, "id": .string(id)],
            for: session)
        let notify: @MainActor () -> Void = {
            guard kind == .call, session.capabilities.contains("cancel") else { return }
            let fields: [String: JSONValue] = ["kind": .string("cancel"), "id": .string(id)]
            try? deliver(Wire.envelope(fields, for: session), .control) { _ in }
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let gate = ReplyGate(clock: clock) { continuation.resume(with: $0) }
                guard !Task.isCancelled else { return gate.finish(.failure(BridgeError(.cancelled))) }
                guard clock.now() < deadline else { return gate.finish(.failure(BridgeError(.timedOut))) }
                waits[id] = Wait(ticket: ticket, gate: gate, notify: notify)
                gate.arm(at: deadline) { [weak self] in self?.stop(ticket, code: .timedOut) }
                do {
                    try deliver(wire, .business) { [weak self] result in self?.finish(ticket, result) }
                } catch {
                    // 提交前被拒绝时，对端没有可以取消的业务。
                    guard waits[id]?.ticket == ticket else { return }
                    waits[id] = nil
                    gate.finish(.failure(error as? BridgeError ?? BridgeError(.transportError)))
                }
            }
        } onCancel: { [weak self] in
            // 取消和传输回调都在 MainActor 取走等待记录，排队期间到达的成功回复仍可能先完成。
            Task { @MainActor in self?.stop(ticket, code: .cancelled) }
        }
    }

    private func finish(_ ticket: Ticket, _ result: Result<String, BridgeError>) {
        guard let wait = waits[ticket.id], wait.ticket == ticket else { return }
        if wait.gate.expired {
            stop(ticket, code: .timedOut)
            return
        }
        waits[ticket.id] = nil
        wait.gate.finish(result)
    }

    private func stop(_ ticket: Ticket, code: BridgeError.Code) {
        // 只结束本地等待。原请求仍可能占用业务传输名额，取消通知另走控制通道。
        guard let wait = waits[ticket.id], wait.ticket == ticket else { return }
        waits[ticket.id] = nil
        wait.gate.finish(.failure(BridgeError(code)))
        wait.notify()
    }
}
