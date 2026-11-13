import os

/// State guarded by an `os_unfair_lock`, with the same surface as `OSAllocatedUnfairLock`
/// (which needs macOS 13). The lock lives in its own allocation so its address never moves.
final class UnfairLock<State>: @unchecked Sendable {
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var state: State

    init(initialState: State) {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        state = initialState
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return try body(&state)
    }

    /// Runs `body` only if the lock is free right now (never blocks, so it's safe on the audio thread).
    func withLockIfAvailable<R>(_ body: (inout State) throws -> R) rethrows -> R? {
        guard os_unfair_lock_trylock(lock) else { return nil }
        defer { os_unfair_lock_unlock(lock) }
        return try body(&state)
    }
}
