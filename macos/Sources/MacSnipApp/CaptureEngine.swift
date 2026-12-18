import AppKit
import CoreGraphics
import ScreenCaptureKit

struct DisplayCapture {
    let displayID: CGDirectDisplayID
    let screen: NSScreen
    let quartzFrame: CGRect   // Quartz global points (top-left origin)
    let image: CGImage        // Native pixel image of this display
}

struct WindowCaptureCandidate {
    let windowID: CGWindowID
    let quartzBounds: CGRect
    let ownerName: String
    let title: String
}

enum CaptureEngine {
    static func enumerateVisibleWindows(excludingPid: pid_t = ProcessInfo.processInfo.processIdentifier) -> [WindowCaptureCandidate] {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var results: [WindowCaptureCandidate] = []
        for entry in infoList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPid else { continue }
            let layer = entry[kCGWindowLayer as String] as? Int ?? 0
            if layer != 0 { continue }
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha <= 0.01 { continue }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            if bounds.width < 20 || bounds.height < 20 { continue }
            let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
            let title = entry[kCGWindowName as String] as? String ?? ""
            if owner == "Window Server" || owner == "Dock" { continue }
            let wid = entry[kCGWindowNumber as String] as? CGWindowID ?? 0
            results.append(WindowCaptureCandidate(windowID: wid, quartzBounds: bounds, ownerName: owner, title: title))
        }
        return results
    }

    private struct ScreenSnapshot {
        let screen: NSScreen
        let displayID: CGDirectDisplayID
        let backingScaleFactor: CGFloat
        let frame: NSRect
    }

    private static func snapshotScreensOnMain() -> [ScreenSnapshot] {
        let collect: () -> [ScreenSnapshot] = {
            NSScreen.screens.compactMap { screen in
                guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return nil
                }
                let displayID = CGDirectDisplayID(screenNumber.uint32Value)
                return ScreenSnapshot(
                    screen: screen,
                    displayID: displayID,
                    backingScaleFactor: max(1.0, screen.backingScaleFactor),
                    frame: screen.frame
                )
            }
        }
        if Thread.isMainThread {
            return collect()
        }
        return DispatchQueue.main.sync(execute: collect)
    }

    static func captureAllDisplays(completion: @escaping (Result<[DisplayCapture], Error>) -> Void) {
        let screenSnapshots = snapshotScreensOnMain()

        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            if let error = error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let content = content, !content.displays.isEmpty else {
                let err = NSError(domain: "MacSnip", code: 1, userInfo: [NSLocalizedDescriptionKey: "No displays found"])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }

            let group = DispatchGroup()
            let lock = NSLock()
            var captures: [DisplayCapture] = []
            var firstError: Error?

            for display in content.displays {
                guard let snapshot = screenSnapshots.first(where: { $0.displayID == display.displayID }) else {
                    continue
                }

                let scale = snapshot.backingScaleFactor
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let cfg = SCStreamConfiguration()
                cfg.width = Int(CGFloat(display.width) * scale)
                cfg.height = Int(CGFloat(display.height) * scale)
                cfg.showsCursor = false
                cfg.capturesAudio = false

                group.enter()
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { cgImage, err in
                    defer { group.leave() }
                    lock.lock()
                    defer { lock.unlock() }
                    if let cgImage = cgImage {
                        let qBounds = CGDisplayBounds(display.displayID)
                        captures.append(DisplayCapture(
                            displayID: display.displayID,
                            screen: snapshot.screen,
                            quartzFrame: qBounds,
                            image: cgImage
                        ))
                    } else if firstError == nil {
                        firstError = err
                    }
                }
            }

            group.notify(queue: .main) {
                if captures.isEmpty {
                    let err = firstError ?? NSError(domain: "MacSnip", code: 2, userInfo: [NSLocalizedDescriptionKey: "Screen capture permission required or capture failed"])
                    completion(.failure(err))
                } else {
                    completion(.success(captures))
                }
            }
        }
    }

    static func compositeAllDisplays(_ captures: [DisplayCapture]) -> CGImage? {
        guard let first = captures.first else { return nil }
        if captures.count == 1 {
            return first.image
        }
        var unionRect = CGRect.null
        for c in captures {
            unionRect = unionRect.union(c.quartzFrame)
        }
        let maxScale = captures.map { CGFloat($0.image.width) / max(1, $0.quartzFrame.width) }.max() ?? 1.0
        let totalW = max(1, Int((unionRect.width * maxScale).rounded()))
        let totalH = max(1, Int((unionRect.height * maxScale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: totalW,
            height: totalH,
            bitsPerComponent: 8,
            bytesPerRow: totalW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return first.image
        }

        for cap in captures {
            let rx = (cap.quartzFrame.minX - unionRect.minX) * maxScale
            let ryFromTop = (cap.quartzFrame.minY - unionRect.minY) * maxScale
            let rw = cap.quartzFrame.width * maxScale
            let rh = cap.quartzFrame.height * maxScale
            let ry = CGFloat(totalH) - ryFromTop - rh
            ctx.draw(cap.image, in: CGRect(x: rx, y: ry, width: rw, height: rh))
        }
        return ctx.makeImage()
    }
}
