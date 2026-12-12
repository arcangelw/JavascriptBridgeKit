import Foundation

struct RuntimeClock: Sendable {
    let now: @MainActor @Sendable () -> UInt64

    init(now: @escaping @MainActor @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.now = now
    }

    @MainActor func schedule(_ deadline: UInt64, action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task {
            // 主线程可能在任务首次获调度前就已停顿，不能从这里重新计满一个周期。
            while !Task.isCancelled {
                let instant = now()
                guard instant < deadline else {
                    action()
                    return
                }
                do { try await Task.sleep(nanoseconds: deadline - instant) } catch { return }
            }
        }
    }
}
