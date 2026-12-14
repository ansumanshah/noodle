import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// The main display at 1x, so one pixel is one point and screenshot coordinates are click coordinates.
enum Screenshot {
    static func capture() throws -> [String: Any] {
        guard CGPreflightScreenCaptureAccess() else {
            throw ComputerError("Screen recording is off for noodle-computer inside the machine. Grant it once in the base machine: " +
                "System Settings > Privacy & Security > Screen & System Audio Recording.")
        }
        let image = try wait { () async throws -> CGImage in
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
                throw ComputerError("The machine has no display.")
            }
            let configuration = SCStreamConfiguration()
            configuration.width = display.width
            configuration.height = display.height
            configuration.showsCursor = true
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []),
                                                              configuration: configuration)
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ComputerError("Couldn't encode the screenshot.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ComputerError("Couldn't encode the screenshot.") }
        return ["png": (data as Data).base64EncodedString(),
                "text": "Screenshot \(image.width)x\(image.height). Click coordinates are these pixels."]
    }

    /// The server thread blocks here; there is no event loop to stall.
    private static func wait<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: Result<T, Error> = .failure(ComputerError("Screenshot timed out."))
        Task {
            do { result = .success(try await work()) } catch { result = .failure(error) }
            done.signal()
        }
        guard done.wait(timeout: .now() + 10) == .success else { throw ComputerError("Screenshot timed out.") }
        return try result.get()
    }
}
