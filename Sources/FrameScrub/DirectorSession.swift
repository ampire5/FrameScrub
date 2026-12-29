import Foundation
import FrameScrubCore

/// Keeps one verified destination for the next exact boundary, or prepares one explicit manual choice.
@MainActor final class DirectorSession {
    typealias Destination = DirectorMedia.Destination
    typealias ManualCompletion = (Result<Destination, Error>) -> Void

    private struct Boundary: Equatable, Sendable {
        let bounds: Range<Double>
        let source: MediaFileIdentity
    }

    let group: CameraGroup
    private var policy = CameraDecisionPolicy()
    private var cancellation: OpenCancellation?
    private var attemptedBoundary: Boundary?
    private var manualCompletion: ManualCompletion?
    private var ready: (CameraDecisionPolicy.Request, Boundary, Destination)?
    private var versions: [Int: String] = [:]
    private var inactive: (camera: Int, angle: DirectorMedia.RetainedAngle)?

    // Share the slot even when a session is replaced during an already-entered mounted read.
    private static let worker = DirectorWorker()

    init(group: CameraGroup) { self.group = group }

    isolated deinit { cancelPending() }

    var mode: CameraDecisionPolicy.Mode { policy.mode }
    func knownVersion(of camera: Int) -> String? { versions[camera] }
    func rememberMosaicVersion(_ version: String, camera: Int) {
        if versions[camera] == nil { versions[camera] = version }
    }
    var hasManualPreparation: Bool { manualCompletion != nil }

    func rememberDeparture(_ visit: HighlightsSession) {
        guard let camera = group.index(of: URL(fileURLWithPath: visit.source.path)), let version = versions[camera],
              let angle = DirectorMedia.RetainedAngle(identity: visit.source, version: version,
                                                      index: visit.entryIndex, picture: visit.picture) else {
            inactive = nil
            return
        }
        inactive = (camera, angle)
    }

    func discardInactiveCamera() { inactive = nil }

    func setMode(_ mode: CameraDecisionPolicy.Mode) {
        guard mode != policy.mode else { return }
        cancelPending()
        policy.setMode(mode)
    }

    func cancelPending() {
        if let cancellation {
            cancellation.cancel()
            Self.worker.dropPending(cancellation)
        }
        cancellation = nil
        ready?.2.prepared.discard()
        ready = nil
        attemptedBoundary = nil
        manualCompletion = nil
        policy.cancel()
    }

    func prepareManual(camera: Int, at seconds: Double, bounds: Range<Double>? = nil,
                       requiredCoverageEnd: Double? = nil, retainDeparture: Bool = false, player: PlayerCore,
                       completion: @escaping ManualCompletion) {
        cancelPending()
        policy.setMode(.pinned(camera))
        guard let source = source(from: player), group.cameras.indices.contains(camera) else {
            completion(.failure(DirectorMedia.Failure.changed))
            return
        }
        guard group.index(of: source.url) != camera,
              let request = policy.begin(camera: camera, at: seconds, automatic: false) else { return }
        manualCompletion = completion
        submit(request, source: source, bounds: bounds, requiredCoverageEnd: requiredCoverageEnd,
               retainDeparture: retainDeparture, player: player)
    }

    func prepareBoundary(_ bounds: Range<Double>, requiredCoverageEnd: Double? = nil, player: PlayerCore) {
        guard !hasManualPreparation, policy.mode == .automatic, bounds.upperBound - bounds.lowerBound >= 0.6,
              player.allowsBackgroundPreview, let source = source(from: player),
              let current = group.index(of: source.url) else { return }
        let boundary = Boundary(bounds: bounds, source: source.identity)
        guard boundary != attemptedBoundary else { return }
        cancelPending()
        guard let request = policy.begin(camera: current == 0 ? 1 : 0, at: bounds.lowerBound, automatic: true) else { return }
        attemptedBoundary = boundary
        submit(request, source: source, bounds: bounds, requiredCoverageEnd: requiredCoverageEnd, player: player)
    }

    func prepareReturn(camera: Int, visit: HighlightsSession, player: PlayerCore,
                       completion: @escaping ManualCompletion) {
        cancelPending()
        guard let version = versions[camera] else {
            completion(.failure(DirectorMedia.Failure.changed))
            return
        }
        let token = OpenCancellation()
        let identity = visit.source, index = visit.entryIndex, picture = visit.picture
        let open = player.preparation(for: URL(fileURLWithPath: identity.path), cancellation: token)
        cancellation = token
        manualCompletion = completion
        Self.worker.submit(cancellation: token, automatic: false) { [weak self] in
            let result = Result {
                try DirectorMedia.restore(camera: camera, identity: identity, version: version,
                                          index: index, picture: picture, cancellation: token, open: open)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, cancellation === token, !token.isCancelled, let complete = manualCompletion else {
                    (try? result.get())?.prepared.discard()
                    return
                }
                cancellation = nil
                manualCompletion = nil
                complete(result)
            }
        }
    }

    func takeBoundary(_ bounds: Range<Double>, source: MediaFileIdentity) -> Destination? {
        let boundary = Boundary(bounds: bounds, source: source)
        guard let (request, stored, destination) = ready, stored == boundary,
              policy.complete(request, now: ProcessInfo.processInfo.systemUptime) else {
            if attemptedBoundary == boundary { cancelPending() }
            return nil
        }
        ready = nil
        attemptedBoundary = nil
        return destination
    }

    private func source(from player: PlayerCore) -> DirectorMedia.Source? {
        guard let identity = player.sourceIdentity, let index = player.index, index.isExact,
              let cache = player.readCache, let info = player.info, group.index(of: info.url) != nil else { return nil }
        return DirectorMedia.Source(identity: identity, index: index, cache: cache, rotation: info.rotationClockwise)
    }

    private func submit(_ request: CameraDecisionPolicy.Request, source: DirectorMedia.Source, bounds: Range<Double>?,
                        requiredCoverageEnd: Double?, retainDeparture: Bool = false, player: PlayerCore) {
        let url = group.cameras[request.camera].url
        let cancellation = OpenCancellation()
        let expectedVersion = versions[request.camera]
        let departure = group.index(of: source.url)
        let needsDepartureVersion = departure.flatMap { versions[$0] } == nil
        let recordDeparture = needsDepartureVersion && (bounds != nil || requiredCoverageEnd != nil)
        let retainDeparture = needsDepartureVersion && retainDeparture
        let retained = !request.automatic && inactive?.camera == request.camera ? inactive?.angle : nil
        let shouldYield = player.previewShouldYield
        let open = player.preparation(for: url, cancellation: cancellation, readAhead: request.automatic)
        self.cancellation = cancellation
        Self.worker.submit(cancellation: cancellation, automatic: request.automatic) { [weak self] in
            guard !cancellation.isCancelled else { return }
            let result = Result {
                try DirectorMedia.prepare(camera: request.camera, url: url, seconds: request.sourceTime, bounds: bounds,
                    requiredCoverageEnd: requiredCoverageEnd, expectedVersion: expectedVersion, current: source,
                    automatic: request.automatic, cancellation: cancellation, shouldYield: shouldYield,
                    recordDeparture: recordDeparture, retainDeparture: retainDeparture, retained: retained, open: open)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, policy.accepts(request), !cancellation.isCancelled else {
                    (try? result.get())?.prepared.discard()
                    return
                }
                self.cancellation = nil
                if let destination = try? result.get() {
                    versions[request.camera] = destination.version
                    if let departure, let version = destination.departureVersion { versions[departure] = version }
                }
                if request.automatic {
                    if let boundary = attemptedBoundary, let destination = try? result.get() {
                        ready = (request, boundary, destination)
                    }
                } else if let complete = manualCompletion {
                    manualCompletion = nil
                    switch result {
                    case let .success(destination?):
                        if policy.complete(request, now: ProcessInfo.processInfo.systemUptime) {
                            complete(.success(destination))
                        } else {
                            destination.prepared.discard()
                        }
                    case .success(nil):
                        policy.cancel()
                        complete(.failure(DirectorMedia.Failure.pictureUnavailable))
                    case let .failure(error):
                        policy.cancel()
                        complete(.failure(error))
                    }
                }
            }
        }
    }
}

/// A manual choice can run at user-initiated QoS without taking a second worker slot.
@MainActor private final class DirectorWorker {
    private let queue = DispatchQueue(label: "framescrub.director")
    private var running = false
    private var pending: (OpenCancellation, DispatchQoS, @Sendable () -> Void)?

    func submit(cancellation: OpenCancellation, automatic: Bool, work: @escaping @Sendable () -> Void) {
        pending = (cancellation, automatic ? .utility : .userInitiated, work)
        startNext()
    }

    func dropPending(_ cancellation: OpenCancellation) {
        if pending?.0 === cancellation { pending = nil }
    }

    private func startNext() {
        guard !running, let (_, qos, work) = pending else { return }
        pending = nil
        running = true
        queue.async(qos: qos, flags: .enforceQoS) {
            autoreleasepool(invoking: work)
            DispatchQueue.main.async {
                self.running = false
                self.startNext()
            }
        }
    }
}
