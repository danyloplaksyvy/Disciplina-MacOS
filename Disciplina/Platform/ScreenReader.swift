import AppKit
import ScreenCaptureKit
import Vision

/// What the front window shows, as text. The picture it was read from is never stored.
struct ScreenText: Equatable, Sendable {
    let bundleID: String
    let appName: String
    let title: String
    let text: String
}

/// Reads the front window's title and visible text on this Mac. Needs the Screen Recording permission.
enum ScreenReader {
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }
    /// Shows the system prompt the first time; later the person has to use System Settings.
    @discardableResult static func requestAccess() -> Bool { CGRequestScreenCaptureAccess() }

    struct Target: Sendable {
        let windowID: CGWindowID
        let bundleID: String
        let appName: String
        let title: String
    }

    /// The front app's front window. The title alone already needs the permission.
    @MainActor static func frontWindow() -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundleID = app.bundleIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        // Front to back, so the first normal window of a useful size is the one in use.
        for window in list {
            guard window[kCGWindowOwnerPID as String] as? pid_t == app.processIdentifier,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  bounds.width >= 200, bounds.height >= 150 else { continue }
            return Target(windowID: id, bundleID: bundleID, appName: app.localizedName ?? bundleID,
                          title: window[kCGWindowName as String] as? String ?? "")
        }
        return nil
    }

    static func read(_ target: Target) async throws -> ScreenText? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == target.windowID }) else { return nil }
        // The window may have moved on to a private page since its title was checked.
        guard !ScreenPrivacy.isPrivate(bundleID: target.bundleID, title: window.title ?? ""),
              (window.title ?? "").filter(\.isLetter) == target.title.filter(\.isLetter) else { return nil }
        let configuration = SCStreamConfiguration()
        // Enough for small text, without reading a 5K window at full size.
        let scale = min(2, 2200 / max(window.frame.width, 1))
        configuration.width = Int(window.frame.width * scale)
        configuration.height = Int(window.frame.height * scale)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window),
                                                               configuration: configuration)
        return ScreenText(bundleID: target.bundleID, appName: target.appName, title: target.title, text: try recognize(image))
    }

    private static func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        // Tab bars and sidebars name other pages and chats, which would mislead the judge.
        let wide = image.width > 1200
        return (request.results ?? []).filter { $0.boundingBox.minY < 0.93 && !(wide && $0.boundingBox.midX < 0.18) }.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
