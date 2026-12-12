/// The displayed entry picture is the exclusive end of the replay. Use the
/// alternate camera's first in-range PTS even when its frame rate differs.
public struct InstantReplay: Sendable {
    public let range: Range<Double>

    public init?(endingAt seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let start = max(0, seconds - 5)
        guard start < seconds else { return nil }
        range = start..<seconds
    }

    public func plan(source: VirtualCutSource, duration: Double, firstPicture: Double) -> HighlightPlan? {
        guard range.contains(firstPicture), source.kind == .file,
              let span = HighlightSpan(id: 0, start: firstPicture, end: range.upperBound) else { return nil }
        return HighlightPlan(source: source, duration: duration, spans: [span])
    }
}
