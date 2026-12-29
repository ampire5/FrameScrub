import CoreImage
import FrameScrubCore
import Metal
import Slots

/// Native commands and lifecycle. The window owns the optional instance.
@MainActor protocol SubjectFocusing: AnyObject {
    func toggle()
    func cycle()
    func setStyle(_ style: SubjectFocusStyle?)
    func setMainPeople(_ on: Bool)
    func setMatting(_ rvm: Bool)
    func makePanel() -> SlotPage
    func startDiagnostics(core: PlayerCore, style: SubjectFocusStyle?, togglePanel: @escaping () -> Void)
    func stop()
}

/// The video surface supplies its current picture and controls when to present it.
@MainActor protocol SubjectFocusVideo: AnyObject {
    var vrActive: Bool { get }
    var subjectFocusFrame: SubjectFocusFrame? { get }
    var subjectFocusDiagnosticGroup: String { get }
    func installSubjectFocusRenderer(_ renderer: (any SubjectFocusRendering)?)
    func redrawSubjectFocus(immediately: Bool)
}

struct SubjectFocusFrame {
    let frame: DecodedFrame
    let rotatedImage: CIImage?
    let playing: Bool
}

/// Optional render stage between frame conversion and display scaling.
@MainActor protocol SubjectFocusRendering: AnyObject {
    var style: SubjectFocusStyle? { get }
    var affectsPicture: Bool { get }
    var diagnosticLabel: String { get }
    var maskFrame: Int? { get }
    var logsDraws: Bool { get }
    func receivePicture()
    func clearPicture(releaseResources: Bool)
    func stop()
    func hasOlderMask(than frame: Int?) -> Bool
    func isWaitingForMask(for frame: Int?, at now: CFTimeInterval) -> Bool
    func advanceFade(at now: CFTimeInterval) -> Bool
    func apply(to image: CIImage, at now: CFTimeInterval) -> CIImage
    func recordDraw(cpuMilliseconds: Double, waited: Bool, skippedFrames: Int, buffer: any MTLCommandBuffer)
#if DEBUG
    var benchWorkerID: ObjectIdentifier? { get }
#endif
}

struct SubjectFocusMenuState {
    let mainPeople: Bool
    let matting: Bool
    let allowsMatting: Bool
}

@MainActor enum SubjectFocusRegistration {
    typealias Factory = (any SubjectFocusVideo, @escaping (String) -> Void) -> any SubjectFocusing

    // Read once. Consume only on the first eligible picture.
    static var launchStyle = ProcessInfo.processInfo.environment["FRAMESCRUB_FOCUS"]

#if FRAMESCRUB_NO_SUBJECT_FOCUS
    static let make: Factory? = nil

    static func menuState() -> SubjectFocusMenuState? { nil }
#else
    static let make: Factory? = {
        SubjectFocusPlugin(video: $0, showMessage: $1)
    }

    static func menuState() -> SubjectFocusMenuState? {
        let settings = SubjectFocusSettings.shared
        settings.checkModelAvailability()
        return SubjectFocusMenuState(mainPeople: settings.mainPeople, matting: settings.usesMatting,
                                     allowsMatting: settings.modelAvailable == true)
    }
#endif
}

/// The looks, in `H`'s order; `custom` is the user's own (the panel's sliders, `SubjectFocusSettings`).
enum SubjectFocusStyle: String, CaseIterable {
    case studio, lens, black, white, accent, custom

    var title: String {
        switch self {
        case .studio: "Studio"
        case .lens: "Lens"
        case .black: "Black"
        case .white: "White"
        case .accent: "Accent"
        case .custom: "Custom"
        }
    }
}
