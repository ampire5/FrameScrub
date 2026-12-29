import AppKit
import CoreImage

@MainActor
enum HighlightsBench {
    static var now: Double { ProcessInfo.processInfo.systemUptime }

    static var resources: (cpuMS: Double, peakRSS: Int) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let seconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        let micros = Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
        return (seconds * 1000 + micros / 1000, Int(usage.ru_maxrss))
    }

    static func wait(_ timeout: Double = 8, for condition: () -> Bool) async -> Bool {
        let deadline = now + timeout
        repeat {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        } while now < deadline
        return condition()
    }

    static func require(_ condition: Bool, _ message: String) {
        guard condition else {
            print("highlights: FAIL \(message)")
            exit(EXIT_FAILURE)
        }
    }

    static func screenshot(_ label: String, window: NSWindow, picture: (CIImage, NSView)? = nil) async {
        guard let directory = ProcessInfo.processInfo.environment["FRAMESCRUB_HIGHLIGHTS_SHOTS"] else { return }
        let destination = URL(fileURLWithPath: directory).appendingPathComponent(label).appendingPathExtension("png")
        let number = window.windowNumber
        let captured = await Task.detached(priority: .utility) {
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", String(number), destination.path]
            do {
                try capture.run()
                capture.waitUntilExit()
                return capture.terminationStatus == 0
            } catch {
                return false
            }
        }.value
        if captured {
            print("highlights: screenshot \(destination.path)")
            return
        }
        // WindowServer capture can require Screen Recording permission. Capture the real AppKit view
        // in that case, without touching permission settings or reading the desktop.
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        var fallbackPicture: NSImageView?
        if let (picture, surface) = picture, surface.superview === content,
           let pixels = CIContext().createCGImage(picture, from: picture.extent) {
            // CAMetalLayer does not draw into an AppKit bitmap. Use the same source frame in its
            // real bounds for this snapshot, behind the existing native overlays.
            let view = NSImageView(frame: surface.frame)
            view.image = NSImage(cgImage: pixels, size: picture.extent.size)
            view.imageScaling = .scaleProportionallyUpOrDown
            content.addSubview(view, positioned: .above, relativeTo: surface)
            fallbackPicture = view
        }
        defer { fallbackPicture?.removeFromSuperview() }
        guard let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: image)
        if let png = image.representation(using: .png, properties: [:]),
           (try? png.write(to: destination, options: .atomic)) != nil {
            print("highlights: AppKit window snapshot \(destination.path)")
        }
    }
}
