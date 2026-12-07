import FrameScrubCore
import SwiftUI

struct ExportSheetView: View {
    enum Mode: Hashable { case all, every, perSecond }

    struct Summary {
        let frames: ClosedRange<Int>
        let index: FrameIndex
        let destination: (primary: URL, fallback: URL, format: ImageFormat)
        var viewPixelSize: CGSize? = nil
        var screenPixelSize: CGSize? = nil
    }

    @MainActor final class Review: ObservableObject {
        @Published private(set) var summary: Summary
        @Published private var sampledCount: Int?
        private var selection: ExportSelection?
        private var countRequest: CancellationFlag?

        private struct Work: Sendable {
            let selection: ExportSelection
            let frames: ClosedRange<Int>
            let index: FrameIndex
            let cancellation: CancellationFlag
            let completion: @Sendable (Int) -> Void
        }

        private static let worker = LatestOnlyWorker<Work>(label: "framescrub.export-count", qos: .utility) { work in
            let count = work.selection.fileCount(in: work.frames, index: work.index,
                                                  isCancelled: { work.cancellation.isCancelled })
            if !work.cancellation.isCancelled { work.completion(count) }
        }

        init(_ summary: Summary) { self.summary = summary }

        func update(_ summary: Summary, indexChanged: Bool) {
            let rangeChanged = self.summary.frames != summary.frames
            self.summary = summary
            if indexChanged || rangeChanged { requestCount() }
        }

        func select(_ selection: ExportSelection?) {
            guard self.selection != selection else { return }
            self.selection = selection
            requestCount()
        }

        func files(for selection: ExportSelection) -> Int? {
            if case .perSecond = selection { return selection == self.selection ? sampledCount : nil }
            return selection.fileCount(in: summary.frames, index: summary.index)
        }

        func cancelCount() {
            countRequest?.cancel()
            countRequest = nil
        }

        private func requestCount() {
            cancelCount()
            sampledCount = nil
            guard let selection, case .perSecond = selection else { return }
            let cancellation = CancellationFlag()
            countRequest = cancellation
            Self.worker.submit(Work(selection: selection, frames: summary.frames, index: summary.index,
                                    cancellation: cancellation) { [weak self] count in
                Task { @MainActor in
                    guard let self, self.countRequest === cancellation else { return }
                    self.sampledCount = count
                }
            })
        }
    }

    @ObservedObject var review: Review
    let source: CGSize                                      // upright source size in pixels
    let screen: CGSize?
    let hdr: Bool
    let upscaler: Upscaler
    let onStart: (ExportSelection, OutputSize, Filters, Bool) -> Void
    let onCancel: () -> Void

    /// Which frames of each window are saved (`export-sharp`, `export-skip-blurry`, `export-skip-duplicates`).
    struct Filters {
        var sharpest: Bool
        var skipBlurry: Bool
        /// Percent of the neighbours' median sharpness.
        var blurryThreshold: Int
        var skipDuplicates: Bool
        /// Percent of the picture changed since the last saved frame.
        var duplicateChange: Int
    }

    /// The editable choices. An observable object rather than `@State`: the command-line toolchain has no SwiftUI macro plugin.
    @MainActor final class Choices: ObservableObject {
        @Published var mode: Mode
        /// What is typed in the fields: read at the moment of use, so Export never sees a value that was not committed yet.
        @Published var everyText: String
        @Published var fpsText: String
        @Published var size: OutputSize
        @Published var pixelsText: String
        @Published var sourcePicture = false
        @Published var sharpest: Bool
        @Published var skipBlurry: Bool
        @Published var thresholdText: String
        private let savedThreshold: Int
        @Published var skipDuplicates: Bool
        @Published var changeText: String
        private let savedChange: Int
        init(mode: Mode, every: Int, fps: Double, size: OutputSize, filters: Filters) {
            self.mode = mode; self.size = size
            everyText = String(every); fpsText = fps.formatted(.number.grouping(.never))
            switch size {
            case let .width(n), let .height(n): pixelsText = String(n)
            default: pixelsText = "3840"
            }
            sharpest = filters.sharpest; skipBlurry = filters.skipBlurry
            savedThreshold = filters.blurryThreshold; thresholdText = String(filters.blurryThreshold)
            skipDuplicates = filters.skipDuplicates
            savedChange = filters.duplicateChange; changeText = String(filters.duplicateChange)
        }
        var every: Int? { integer(everyText, in: 2...10_000) }
        var fps: Double? {
            let text = fpsText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            guard let value = Double(text), (0.01...240).contains(value) else { return nil }
            return value
        }
        var threshold: Int? { integer(thresholdText, in: 1...100) }
        var change: Int? { integer(changeText, in: 1...100) }
        var hasValidSize: Bool {
            switch size {
            case .width, .height: OutputSizeField.parsePixels(pixelsText) != nil
            default: true
            }
        }

        private func integer(_ text: String, in range: ClosedRange<Int>) -> Int? {
            guard let value = Int(text.trimmingCharacters(in: .whitespaces)), range.contains(value) else { return nil }
            return value
        }
        var filters: Filters? {
            guard let threshold = skipBlurry ? threshold : threshold ?? savedThreshold,
                  let change = skipDuplicates ? change : change ?? savedChange else { return nil }
            return Filters(sharpest: sharpest, skipBlurry: skipBlurry, blurryThreshold: threshold,
                           skipDuplicates: skipDuplicates, duplicateChange: change)
        }
    }

    @StateObject private var choices: Choices

    init(review: Review, source: CGSize, screen: CGSize?, hdr: Bool, upscaler: Upscaler,
         onStart: @escaping (ExportSelection, OutputSize, Filters, Bool) -> Void,
         onCancel: @escaping () -> Void,
         mode: Mode, every: Int, fps: Double, size: OutputSize, filters: Filters) {
        self.review = review; self.source = source; self.screen = screen; self.hdr = hdr
        self.upscaler = upscaler; self.onStart = onStart; self.onCancel = onCancel
        _choices = StateObject(wrappedValue: Choices(mode: mode, every: every, fps: fps, size: size, filters: filters))
    }

    private var selection: ExportSelection? {
        switch choices.mode {
        case .all: return .all
        case .every: return choices.every.map { .every($0) }
        case .perSecond: return choices.fps.map { .perSecond($0) }
        }
    }

    private var validationMessage: String? {
        if choices.mode == .every, choices.every == nil { return "Enter a whole frame interval from 2 to 10,000." }
        if choices.mode == .perSecond, choices.fps == nil { return "Enter a frame rate from 0.01 to 240 fps." }
        if choices.skipBlurry, choices.threshold == nil { return "Enter a sharpness threshold from 1 to 100%." }
        if choices.skipDuplicates, choices.change == nil { return "Enter a minimum picture change from 1 to 100%." }
        if !choices.hasValidSize {
            let limits = OutputSize.sideRange
            return "Enter an output size from \(limits.lowerBound.formatted()) to \(limits.upperBound.formatted()) px."
        }
        return nil
    }

    var body: some View {
        let message = validationMessage
        let files = message == nil ? selection.flatMap(review.files(for:)) : nil
        let summary = review.summary
        VStack(alignment: .leading, spacing: 16) {
            SheetHeading(title: "Export A–B frames",
                         detail: "Frames \(summary.frames.lowerBound.formatted())–\(summary.frames.upperBound.formatted())")
            HStack(spacing: 24) {
                boundary("Start", frame: summary.frames.lowerBound, in: summary.index)
                boundary("End", frame: summary.frames.upperBound, in: summary.index)
            }
            VStack(alignment: .leading, spacing: 8) {
                Picker("Frame sampling", selection: $choices.mode) {
                    Text("All frames").tag(Mode.all)
                    Text("Frame interval").tag(Mode.every)
                    Text("Frames per second").tag(Mode.perSecond)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                switch choices.mode {
                case .all: EmptyView()
                case .every:
                    LabeledContent("Frame interval") {
                        numberField("Frames", text: $choices.everyText)
                    }
                case .perSecond:
                    LabeledContent("Frames per second") {
                        numberField("Frames per second", text: $choices.fpsText)
                    }
                }
                Toggle("Keep the sharpest frame per interval", isOn: $choices.sharpest)
                    .disabled(choices.mode == .all)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Toggle("Skip blurry frames", isOn: $choices.skipBlurry)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        numberField("Sharpness threshold", text: $choices.thresholdText)
                            .disabled(!choices.skipBlurry)
                        Text("% of nearby sharpness").foregroundStyle(.secondary)
                    }
                    GridRow {
                        Toggle("Skip near duplicates", isOn: $choices.skipDuplicates)
                        numberField("Minimum picture change", text: $choices.changeText)
                            .disabled(!choices.skipDuplicates)
                        Text("% minimum change").foregroundStyle(.secondary)
                    }
                }
                if summary.viewPixelSize != nil {
                    Picker("Picture", selection: $choices.sourcePicture) {
                        Text("Current View").tag(false)
                        Text("Source Picture").tag(true)
                    }
                }
                LabeledContent("Output size") { OutputSizeField(selection: $choices.size, pixelsText: $choices.pixelsText) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Output") {
                    Text(outputDescription(files: files, valid: message == nil))
                        .monospacedDigit()
                }
                folder("Destination", summary.destination.primary)
                if summary.destination.primary != summary.destination.fallback {
                    folder("If unavailable", summary.destination.fallback)
                }
                if let message { Text(message).font(.callout) }
            }
            SheetActions(onCancel: onCancel) {
                Button("Export") {
                    guard let selection, let filters = choices.filters, choices.hasValidSize,
                          let count = review.files(for: selection), count > 0 else { return }
                    onStart(selection, choices.size, filters, summary.viewPixelSize != nil && choices.sourcePicture)
                }
                .keyboardShortcut(.defaultAction)
                .disabled((files ?? 0) == 0)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onChange(of: selection, initial: true) { _, selection in review.select(selection) }
    }

    private func outputDescription(files: Int?, valid: Bool) -> String {
        let summary = review.summary
        let format = summary.destination.format.rawValue.uppercased()
        guard valid else { return format }
        guard let viewSize = summary.viewPixelSize else { return "\(format) · \(estimate(files))" }
        let basis = choices.sourcePicture ? source : viewSize
        let target = choices.size.targetSize(source: basis, screen: summary.screenPixelSize ?? screen) ?? basis
        return "\(format) · \(Int(target.width)) × \(Int(target.height)) px · \(estimate(files))"
    }

    private func estimate(_ files: Int?) -> String {
        guard let files else { return "Counting files…" }
        guard files > 0 else { return "No frames selected" }
        let total = files == 1 ? "1 image file" : "\(files.formatted()) image files"
        return choices.skipBlurry || choices.skipDuplicates ? "Up to \(total)" : total
    }

    private func boundary(_ label: String, frame: Int, in index: FrameIndex) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(FrameNaming.timecode(index.seconds(forFrame: frame))).monospacedDigit()
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private func folder(_ label: String, _ url: URL) -> some View {
        let path = url.path
        return LabeledContent(label) {
            Text(path)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(path)
        }
    }

    private func numberField(_ label: String, text: Binding<String>) -> some View {
        TextField("", text: text)
            .accessibilityLabel(label)
            .multilineTextAlignment(.trailing)
            .font(.body.monospacedDigit())
            .frame(width: 56)
    }
}
