import FrameScrubCore
import SettingsKit

public extension ArtifactFilterSettings.Comparison {
    var title: String {
        switch self {
        case .processed: "Processed"
        case .bypass: "Bypass filters"
        case .split: "Split view"
        case .changes: "Changed pixels (red)"
        }
    }
}

public extension ArtifactFilterSettings.Deband {
    var title: String {
        switch self {
        case .off: "Off"
        case .single: "Four samples"
        case .double: "Two passes"
        case .adaptive: "Adaptive samples"
        case .reference: "libplacebo logic"
        case .window: "Adaptive window"
        }
    }
}

public extension ArtifactFilterSettings.Antiring {
    static var scalerHelp: String {
        "Local luma limit and Coherent edges require MetalFX upscaling. Directional cleanup works with any scaler."
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .luma: "Local luma limit (MetalFX)"
        case .edge: "Coherent edges (MetalFX)"
        case .directional: "Directional cleanup"
        }
    }
}

public extension ArtifactFilterSettings.Chroma {
    var title: String {
        switch self {
        case .off: "Off"
        case .bilateral: "Bilateral 3×3"
        case .wide: "Bilateral 5×5"
        case .median: "Median 3×3"
        }
    }
}

public extension ArtifactFilterSettings.Grain {
    var title: String {
        switch self {
        case .off: "Off"
        case .white: "Uncorrelated"
        case .fine: "Fine"
        case .soft: "Soft"
        case .av1: "AV1-style"
        case .particles: "Particles"
        }
    }
}

extension SettingsPanel {
    /// How the picture is drawn on screen, and the seek bar's preview.
    static var display: SettingsPage {
        SettingsPage("display", "Display", symbol: "display", sections: [
            SettingsSection("Picture", rows: [
                .toggle("deinterlace", "Automatic deinterlacing", symbol: "line.3.horizontal",
                        description: "Reduce combing during playback, scrubbing and pause. On interlaced video this takes priority over Apple low-latency effects. Default on."),
                .choice("deinterlace-method", "Deinterlacing method",
                        DeinterlaceMethod.allCases.map { (word: $0.rawValue, title: $0.title) },
                        symbol: "film", description: "Field Match restores film frames (default). BWDIF handles interlaced motion. BWDecomb adapts to mixed footage."),
                .toggle("deinterlace-temporal", "Use previous frame in Field Match", symbol: "rectangle.stack",
                        description: "Default on. Turn off for single-frame correction in Field Match. All Metal methods use neighbouring frames."),
                .choice("scale", "Scaling on screen", [
                    (word: "auto", title: "Automatic"), (word: "metalfx", title: "MetalFX"),
                    (word: "lanczos", title: "Lanczos"), (word: "bilinear", title: "Bilinear"),
                ], symbol: "arrow.up.left.and.arrow.down.right", description: "Default Automatic."),
                .number("sharpen", "Sharpening after enlarging", step: 0.05, symbol: "triangle.lefthalf.filled",
                        description: "0–1, default 0.3."),
            ]),
            SettingsSection("Apple low-latency effects (SDR)", rows: [
                .choice("ll-sr", "Super resolution", [
                    (word: "off", title: "Off"), (word: "auto", title: "Automatic for screen size"),
                    (word: "1.5", title: "1.5×"), (word: "2", title: "2×"), (word: "4", title: "4×"),
                ], symbol: "sparkles", description: "Off by default. Available sizes depend on this Mac and the source. Unsupported video keeps the original; the status panel explains why."),
                .choice("ll-interpolation", "Frame interpolation", [
                    (word: "1", title: "Off"), (word: "2", title: "2× frame rate"), (word: "4", title: "4× frame rate"),
                ], symbol: "film.stack", description: "Off by default. Forward playback at normal speed only; requires the next cached frame. Scrubbing keeps exact original frames."),
            ]),
            SettingsSection("Apple Temporal Noise Filter", rows: [
                .toggle("temporal-noise", "Reduce temporal noise", symbol: "sparkles",
                        description: "Off by default. Native resolution, including 4K and HDR when supported. Uses cached neighbors. Frame interpolation is bypassed while noise reduction is processing."),
                .choice("temporal-noise-mode", "Apply noise reduction", [
                    (word: "paused", title: "After stopping / on pause"),
                    (word: "always", title: "Playback and pause (experimental)"),
                ], description: "Default after stopping. Refines once the frame settles; continuous 4K processing may miss presentation deadlines."),
                .number("temporal-noise-strength", "Noise reduction strength", step: 0.1,
                        description: "0–1, default 0.5. Higher may smooth fine texture; this is a noise filter, not a dedicated deblocker."),
            ]),
            SettingsSection("Experimental Filter Lab (SDR)", rows: [
                .toggle("artifact-enabled", "Enable filters by default", symbol: "camera.filters", description: "Applies to videos without their own setting. N toggles filters for this video and Shift-N uses its on or off setting as the default."),
                .choice("artifact-compare", "Compare", ArtifactFilterSettings.Comparison.allCases.map { ($0.rawValue, $0.title) }, description: "Default Processed. Shared by all videos, along with the filter parameters below. Split view shows the original on the left and the processed image on the right."),
                .choice("artifact-antiring", "Edge cleanup", ArtifactFilterSettings.Antiring.allCases.map { ($0.rawValue, $0.title) }, description: "Default off. \(ArtifactFilterSettings.Antiring.scalerHelp)"),
                .number("artifact-antiring-strength", "Edge cleanup strength", step: 0.1, description: "0–1, default 1. Strength applies when the selected edge method can run. \(ArtifactFilterSettings.Antiring.scalerHelp)"),
                .choice("artifact-deband", "Deband", ArtifactFilterSettings.Deband.allCases.map { ($0.rawValue, $0.title) }, description: "Default off. Adaptive window smooths gradients and protects local texture. Adaptive samples is more conservative. Two passes smooths more. libplacebo logic uses thresholded sampling. Deband runs before upscaling. You can set parameters here before choosing a method in Filters."),
                .number("artifact-deband-strength", "Deband strength", step: 0.1, description: "0–1, default 0.5."),
                .number("artifact-deband-threshold", "Deband threshold", step: 1, description: "0.1–32 RGB8 code values, default 9. Adaptive, window and reference modes; larger values accept stronger color differences."),
                .number("artifact-deband-radius", "Deband radius", unit: "px", step: 1, description: "1–64 input pixels, default 24. Adaptive, window and reference modes."),
                .number("artifact-deband-iterations", "Iterations", step: 1, description: "1–4, default 1. libplacebo logic samples the original input texture in each iteration."),
                .number("artifact-texture-protection", "Texture protection", step: 0.1, description: "0–1, default 1. Adaptive samples and Adaptive window protect alternating luminance and colour detail. Set 0 to disable the guard."),
                .choice("artifact-chroma", "Colour filter", ArtifactFilterSettings.Chroma.allCases.map { ($0.rawValue, $0.title) }, description: "Default off. Before upscaling, filters colour channels while retaining luminance. Spatial only."),
                .number("artifact-chroma-strength", "Colour noise strength", step: 0.1, description: "0–1, default 0.5."),
                .choice("artifact-grain", "Grain style", ArtifactFilterSettings.Grain.allCases.map { ($0.rawValue, $0.title) }, description: "Default off. Monochrome texture after scaling and sharpening, stable on pause. AV1-style and Particles use prepared patterns. SDR only."),
                .number("artifact-grain-amount", "Grain amount", step: 0.5, description: "0–12, default 0.65. Approximate RGB8 RMS before masking. Try 6 for visible texture; 12 is a strong comparison setting. Existing structure protection remains adjustable."),
                .number("artifact-grain-size", "Grain size", unit: "px", step: 0.25, description: "0.5–4 output pixels, default 1. Larger grain is more visible at normal viewing distance."),
                .number("artifact-grain-base", "Grain in smooth areas", step: 0.1, description: "0–1, default 0.25. Baseline in initially smooth areas; more may be added where cleanup removes weak texture."),
                .number("artifact-grain-adaptation", "Grain structure protection", step: 0.1, description: "0–1, default 1. Full adaptation protects existing edges and texture. Zero gives uniform grain for comparison."),
                .number("artifact-dither", "Output dither", step: 0.1, description: "0–1, default off. Very small fixed noise before display conversion; may help residual quantization steps."),
            ]),
            SettingsSection("Seek bar preview", rows: [
                .toggle("preview", "Show a picture above the seek bar", symbol: "photo.on.rectangle",
                        description: "Default on. Controls the hover picture only; filmstrip thumbnails are independent.",
                        nested: [
                            .number("preview-width", "Picture width", unit: "pt", step: 20,
                                    description: "80–640, default 240."),
                        ]),
            ]),
        ])
    }
}
