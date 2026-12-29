import Foundation

/// A cancellable cursor over the active player's shared bytes. Checks each FFmpeg read without
/// closing the cache used by the player. A mounted file's already-entered syscall can return late.
final class PreviewByteSource: ByteSource {
    let size: Int64
    private let raw: ReadCache
    private let isCancelled: @Sendable () -> Bool

    init(readCache: ReadCache, isCancelled: @escaping @Sendable () -> Bool) {
        size = readCache.fileSize
        raw = readCache
        self.isCancelled = isCancelled
    }

    static func makeCache(sharing cache: ReadCache, isCancelled: @escaping @Sendable () -> Bool) throws -> ReadCache {
        let source = PreviewByteSource(readCache: cache, isCancelled: isCancelled)
        let cursor = try ReadCache(url: cache.url, budgetBytes: 0, source: source)
        cursor.probe = cache.probe
        return cursor
    }

    func read(at offset: Int64, count: Int, into buffer: UnsafeMutableRawPointer) throws -> Int {
        guard !isCancelled() else { throw POSIXError(.ECANCELED) }
        var cursor = ReadCursor()
        let read = try raw.read(at: offset, count: count, into: buffer, cached: true, cursor: &cursor, readAhead: false)
        guard !isCancelled() else { throw POSIXError(.ECANCELED) }
        return read
    }
}
