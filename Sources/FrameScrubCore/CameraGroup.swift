import Foundation

/// A pair in one folder whose filenames identify the same recording and two distinct cameras.
public struct CameraGroup: Equatable, Sendable {
    public struct Camera: Equatable, Sendable {
        public let url: URL
        public let number: Int
        public var name: String { "Camera \(number)" }
    }

    public let cameras: [Camera]
    public let episode: String

    public init?(current: URL, candidates: [URL]) {
        guard current.isFileURL, let name = Self.parse(current.lastPathComponent) else { return nil }
        let current = current.standardizedFileURL
        let folder = current.deletingLastPathComponent()
        var matches: [Int: Camera] = [name.number: Camera(url: current, number: name.number)]
        for candidate in candidates where candidate.isFileURL {
            let url = candidate.standardizedFileURL
            guard url != current, url.deletingLastPathComponent() == folder,
                  Playlist.videoExtensions.contains(url.pathExtension.lowercased()),
                  let alternate = Self.parse(url.lastPathComponent), alternate.episode == name.episode else { continue }
            if let existing = matches[alternate.number], existing.url != url { return nil }
            matches[alternate.number] = Camera(url: url, number: alternate.number)
            guard matches.count <= 2 else { return nil }
        }
        guard matches.count == 2 else { return nil }
        cameras = matches.values.sorted { $0.number < $1.number }
        episode = name.episode
    }

    public func index(of url: URL) -> Int? {
        let url = url.standardizedFileURL
        return cameras.firstIndex { $0.url == url }
    }

    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]
    private static let marker = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{M}\p{N}])(?:cam[\s._-]*([0-9]+)|(first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)[\s._-]+camera)(?![\p{L}\p{M}\p{N}])"#
    )

    static func parse(_ filename: String) -> (episode: String, number: Int)? {
        let stem = (filename as NSString).deletingPathExtension.precomposedStringWithCanonicalMapping
        let source = stem as NSString
        let matches = marker?.matches(in: stem, range: NSRange(location: 0, length: source.length)) ?? []
        guard matches.count == 1, let match = matches.first else { return nil }
        let number: Int
        if match.range(at: 1).location != NSNotFound {
            guard let numeric = Int(source.substring(with: match.range(at: 1))), numeric > 0 else { return nil }
            number = numeric
        } else {
            let ordinal = source.substring(with: match.range(at: 2)).lowercased()
            guard let index = ordinals.firstIndex(of: ordinal) else { return nil }
            number = index + 1
        }
        var range = match.range
        if range.location > 0, NSMaxRange(range) < source.length {
            let left = source.character(at: range.location - 1)
            let right = source.character(at: NSMaxRange(range))
            if (left == 40 && right == 41) || (left == 91 && right == 93) {
                range = NSRange(location: range.location - 1, length: range.length + 2)
            }
        }
        let episode = source.replacingCharacters(in: range, with: " ").lowercased()
            .split(whereSeparator: { $0.isWhitespace || "._-".contains($0) }).joined(separator: " ")
        guard episode.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
        return (episode, number)
    }
}
