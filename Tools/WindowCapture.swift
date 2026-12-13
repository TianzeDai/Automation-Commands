import AppKit
import ScreenCaptureKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count >= 3, let target = UInt32(args[1]) else { exit(2) }
let out = URL(fileURLWithPath: args[2])
let sem = DispatchSemaphore(value: 0)
_ = NSApplication.shared
_ = CGMainDisplayID()
var exitCode: Int32 = 1
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let window = content.windows.first(where: { $0.windowID == target }) else {
            FileHandle.standardError.write(Data("window not found\n".utf8)); exit(3)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width * 2)
        config.height = Int(window.frame.height * 2)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { exit(4) }
        try data.write(to: out)
        print("ok \(image.width)x\(image.height)")
        exitCode = 0
    } catch {
        FileHandle.standardError.write(Data("capture failed: \(error)\n".utf8))
    }
    sem.signal()
}
sem.wait()
exit(exitCode)
