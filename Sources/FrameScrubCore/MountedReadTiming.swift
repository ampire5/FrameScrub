import Foundation

/// Recent full-block service times for one mount. Thresholds and competing-reader measurements:
/// docs/bench/2026-11-27-smb-preview.md.
final class MountedReadTiming: @unchecked Sendable {
    private struct Samples {
        var seconds = 0.0
        var count = 0
        var updated = -Double.infinity

        mutating func add(_ duration: Double, now: Double) {
            if now - updated > 60 { count = 0 }
            // React to a stall immediately. Recover gradually on subsequent reads.
            seconds = count == 0 ? duration : max(duration, seconds * 0.75 + duration * 0.25)
            count = min(3, count + 1)
            updated = now
        }

        func ready(at now: Double) -> Bool { count >= 3 && now - updated <= 60 }
    }

    private let lock = NSLock()
    private var sequential = Samples()
    private var jumps = Samples()

    func record(sequential adjacent: Bool, seconds: Double, now: Double) {
        // A sub-millisecond 2 MiB pread on these links is typically a client-cache hit.
        guard seconds >= 0.001 else { return }
        lock.withLock {
            if adjacent { sequential.add(seconds, now: now) }
            else { jumps.add(seconds, now: now) }
        }
    }

    func interval(mediaBytesPerSecond: Double, now: Double) -> Double {
        lock.withLock {
            guard sequential.ready(at: now), jumps.ready(at: now), mediaBytesPerSecond > 0,
                  Double(ReadCache.blockSize) / sequential.seconds >= 2 * mediaBytesPerSecond else { return 0.25 }
            let latency = max(sequential.seconds, jumps.seconds)
            if latency <= 0.020 { return 0.0625 }
            if latency <= 0.040 { return 0.125 }
            return 0.25
        }
    }
}

/// Share evidence between recent opens on the same mount, including across player windows.
final class MountedReadTimings: @unchecked Sendable {
    static let shared = MountedReadTimings()
    private let lock = NSLock()
    private let mounts = NSCache<NSNumber, MountedReadTiming>()

    private init() { mounts.countLimit = 32 }

    func timing(for id: fsid_t) -> MountedReadTiming {
        let key = NSNumber(value: UInt64(UInt32(bitPattern: id.val.0)) << 32 | UInt64(UInt32(bitPattern: id.val.1)))
        return lock.withLock {
            if let known = mounts.object(forKey: key) { return known }
            let timing = MountedReadTiming()
            mounts.setObject(timing, forKey: key)
            return timing
        }
    }
}
