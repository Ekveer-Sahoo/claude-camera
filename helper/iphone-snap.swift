// iphone-snap: get a photo from an iPhone into a file on this Mac.
// Needs macOS 14 or later.
//
//   iphone-snap import --out <file.jpg> [--device <text>] [--kind photo|scan]
//                      [--result <file.json>] [--dry]
//       Opens the iPhone's own camera screen (Continuity Camera's "Take
//       Photo"): the person frames, zooms, sets the flash and shoots there,
//       then reviews and crops the photo in a window on the Mac.
//
//   iphone-snap capture --out <file.jpg> [--device <text>] [--settle <seconds>]
//                       [--max-dim <pixels>] [--result <file.json>] [--plain]
//       Takes a frame at once with the iPhone as a webcam: no preview, and
//       no larger than macOS streams it (1920x1440).
//
//   iphone-snap list
//
// Every answer is one line of JSON on stdout, and in the --result file when
// one is named (an app macOS launched has no stdout the caller can read).
// Exit code 0 means it worked.

import AVFoundation
import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Output

var resultFile: String?

func emit(_ object: [String: Any]) {
    let data =
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]))
        ?? Data("{}".utf8)
    if let resultFile {
        try? data.write(to: URL(fileURLWithPath: resultFile), options: .atomic)
    }
    print(String(data: data, encoding: .utf8) ?? "{}")
    fflush(stdout)
}

/// A line per step in a file beside the result, so a photo that goes missing
/// can be followed afterwards.
var traceFile: String?

func trace(_ message: String) {
    guard let traceFile else { return }
    let stamp = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 86400))
    let line = Data("\(stamp) \(message)\n".utf8)
    if let handle = FileHandle(forWritingAtPath: traceFile) {
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    } else {
        try? line.write(to: URL(fileURLWithPath: traceFile))
    }
}

func fail(_ code: String, _ message: String) -> Never {
    trace("fail \(code): \(message)")
    emit(["ok": false, "code": code, "message": message])
    exit(1)
}

// MARK: - Devices

/// iPhones and iPads this Mac can use as a camera.
func iphoneCameras() -> [AVCaptureDevice] {
    let found = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.continuityCamera, .external],
        mediaType: .video,
        position: .unspecified
    ).devices
    var seen = Set<String>()
    return found.filter {
        ($0.isContinuityCamera || $0.modelID.hasPrefix("iPhone") || $0.modelID.hasPrefix("iPad"))
            && seen.insert($0.uniqueID).inserted
    }
}

func describe(_ device: AVCaptureDevice) -> [String: Any] {
    [
        "id": device.uniqueID,
        "name": device.localizedName,
        "model": device.modelID,
        "isSuspended": device.isSuspended,
        "isInUseElsewhere": device.isInUseByAnotherApplication,
    ]
}

func pick(_ wanted: String?, from devices: [AVCaptureDevice]) -> AVCaptureDevice? {
    guard let wanted, !wanted.isEmpty else { return devices.first }
    let text = wanted.lowercased()
    return devices.first { $0.uniqueID == wanted }
        ?? devices.first {
            $0.localizedName.lowercased().contains(text) || $0.modelID.lowercased().contains(text)
        }
}

// MARK: - Formats

func area(_ size: CMVideoDimensions) -> Int {
    Int(size.width) * Int(size.height)
}

func text(_ size: CMVideoDimensions) -> String {
    "\(size.width)x\(size.height)"
}

/// The largest still this format gives.
func largestPhoto(_ format: AVCaptureDevice.Format) -> CMVideoDimensions? {
    format.supportedMaxPhotoDimensions.max { area($0) < area($1) }
}

/// The format giving the largest still; of equals the first, which is the one
/// with the calmer frame rate.
func bestFormat(_ device: AVCaptureDevice) -> AVCaptureDevice.Format? {
    var best: AVCaptureDevice.Format?
    var bestArea = 0
    for format in device.formats {
        let size = largestPhoto(format).map(area) ?? 0
        if size > bestArea {
            best = format
            bestArea = size
        }
    }
    return best
}

/// Switches the camera to `format`; false when the camera would not take it.
func use(_ format: AVCaptureDevice.Format, on device: AVCaptureDevice) -> Bool {
    if format == device.activeFormat { return true }
    do {
        try device.lockForConfiguration()
        device.activeFormat = format
        device.unlockForConfiguration()
        return true
    } catch {
        return false
    }
}

// MARK: - Access

func requireCameraAccess() {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
        return
    case .notDetermined:
        let answered = DispatchSemaphore(value: 0)
        var isGranted = false
        AVCaptureDevice.requestAccess(for: .video) { granted in
            isGranted = granted
            answered.signal()
        }
        answered.wait()
        if isGranted { return }
    default:
        break
    }
    fail(
        "camera-denied",
        "Camera access is off for iPhone camera. Turn it on in System Settings > Privacy & Security > Camera, then try again."
    )
}

// MARK: - Capture

final class Snapper: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var waiter: DispatchSemaphore?
    var data: Data?
    var failure: Error?
    var width = 0
    var height = 0

    /// Waits for the next frame the phone sends; false when none came in time.
    func nextFrame(within seconds: Double) -> Bool {
        let arrived = DispatchSemaphore(value: 0)
        lock.lock()
        waiter = arrived
        lock.unlock()
        return arrived.wait(timeout: .now() + seconds) == .success
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        lock.lock()
        let arrived = waiter
        waiter = nil
        lock.unlock()
        arrived?.signal()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        failure = error
        if error == nil {
            data = photo.fileDataRepresentation()
            width = Int(photo.resolvedSettings.photoDimensions.width)
            height = Int(photo.resolvedSettings.photoDimensions.height)
        }
        finished.signal()
    }
}

/// Re-encodes as an upright JPEG no longer than `maxDim` on its long edge.
func jpeg(from data: Data, maxDim: Int) -> (data: Data, width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxDim,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        return nil
    }
    let out = NSMutableData()
    guard
        let destination = CGImageDestinationCreateWithData(
            out, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    let quality: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
    CGImageDestinationAddImage(destination, image, quality as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return (out as Data, image.width, image.height)
}

func capture(out: String, wanted: String?, settle: Double, maxDim: Int?, isPlain: Bool) {
    requireCameraAccess()
    // From here nobody is being asked anything: never leave the caller waiting.
    DispatchQueue.global().asyncAfter(deadline: .now() + 50) {
        fail("timeout", "Taking the photo took too long.")
    }

    let devices = iphoneCameras()
    if devices.isEmpty {
        fail(
            "no-iphone",
            "No iPhone camera found. Connect the iPhone with a cable (or keep it nearby, unlocked once, with Wi-Fi and Bluetooth on) and check Settings > General > AirPlay & Continuity > Continuity Camera on the iPhone."
        )
    }
    guard let device = pick(wanted, from: devices) else {
        let names = devices.map { "\($0.localizedName) (\($0.modelID))" }.joined(separator: ", ")
        fail("no-match", "No iPhone camera matches \"\(wanted ?? "")\". Found: \(names).")
    }

    let session = AVCaptureSession()
    let photoOutput = AVCapturePhotoOutput()
    let frames = AVCaptureVideoDataOutput()
    let snapper = Snapper()
    var isWatchingFrames = false

    session.beginConfiguration()
    if isPlain, session.canSetSessionPreset(.photo) {
        session.sessionPreset = .photo
    }
    do {
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            fail("busy", "The iPhone camera could not be opened. Another app may be using it.")
        }
        session.addInput(input)
    } catch {
        fail("busy", "The iPhone camera could not be opened: \(error.localizedDescription)")
    }
    guard session.canAddOutput(photoOutput) else {
        fail("capture-failed", "This iPhone camera does not offer still photos.")
    }
    session.addOutput(photoOutput)
    if session.canAddOutput(frames) {
        frames.setSampleBufferDelegate(snapper, queue: DispatchQueue(label: "iphone-snap.frames"))
        session.addOutput(frames)
        isWatchingFrames = true
    }
    // Choosing the format here keeps the session from choosing another as it
    // starts, which is what a preset does.
    if !isPlain, let best = bestFormat(device) {
        _ = use(best, on: device)
    }
    session.commitConfiguration()

    let trouble = NotificationCenter.default.addObserver(
        forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
    ) { note in
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
        fail("capture-failed", "The camera stopped: \(error?.localizedDescription ?? "unknown error")")
    }
    defer { NotificationCenter.default.removeObserver(trouble) }

    session.startRunning()
    guard session.isRunning else {
        fail("busy", "The iPhone camera did not start. Wake the iPhone and try again.")
    }

    // The phone needs a moment to wake and connect; wait for real frames.
    if isWatchingFrames {
        if !snapper.nextFrame(within: 15) {
            session.stopRunning()
            fail(
                "timeout",
                "The iPhone did not send a picture in time. Wake it, keep it near the Mac, and try again."
            )
        }
    } else {
        Thread.sleep(forTimeInterval: 2)
    }

    // A phone can offer more once it is connected than it listed before: look
    // again, and move to a larger still when there is one.
    if !isPlain, let best = bestFormat(device),
        (largestPhoto(best).map(area) ?? 0) > (largestPhoto(device.activeFormat).map(area) ?? 0),
        use(best, on: device), isWatchingFrames
    {
        _ = snapper.nextFrame(within: 5)
    }

    // Exposure and focus settle.
    Thread.sleep(forTimeInterval: settle)

    let settings: AVCapturePhotoSettings
    if photoOutput.availablePhotoCodecTypes.contains(.jpeg) {
        settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
    } else {
        settings = AVCapturePhotoSettings()
    }
    // The size asked for has to be one the format in use offers now, read at
    // this moment: any other is refused with an exception.
    if !isPlain, let largest = largestPhoto(device.activeFormat) {
        photoOutput.maxPhotoDimensions = largest
        settings.maxPhotoDimensions = largest
    }
    let videoSize = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
    photoOutput.capturePhoto(with: settings, delegate: snapper)

    if snapper.finished.wait(timeout: .now() + 20) == .timedOut {
        session.stopRunning()
        fail("timeout", "The iPhone did not return the photo in time.")
    }
    session.stopRunning()

    if let failure = snapper.failure {
        fail("capture-failed", "The photo failed: \(failure.localizedDescription)")
    }
    guard var data = snapper.data else {
        fail("capture-failed", "The iPhone returned no picture.")
    }
    var width = snapper.width
    var height = snapper.height

    let isJPEG = data.count > 2 && data[data.startIndex] == 0xff && data[data.startIndex + 1] == 0xd8
    if maxDim != nil || !isJPEG {
        let limit = maxDim ?? max(width, height, 1)
        guard let scaled = jpeg(from: data, maxDim: limit) else {
            fail("capture-failed", "The photo could not be converted to JPEG.")
        }
        data = scaled.data
        width = scaled.width
        height = scaled.height
    }

    let url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
    do {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    } catch {
        fail("write-failed", "The photo could not be saved to \(url.path): \(error.localizedDescription)")
    }

    emit([
        "ok": true,
        "path": url.path,
        "width": width,
        "height": height,
        "bytes": data.count,
        "device": device.localizedName,
        "model": device.modelID,
        "video": text(videoSize),
        "isPlain": isPlain,
    ])
}

// MARK: - Taking the photo on the phone

/// One thing a nearby iPhone offers this Mac: take a photo, scan a document.
/// macOS lists them under "Import from iPhone" for the view that has the
/// keyboard, each a menu item whose action starts it on the phone.
struct PhoneAction {
    let item: NSMenuItem
    let kind: String
    let deviceName: String
    let model: String
    let deviceID: String

    /// What tells one phone from another.
    var phone: String { deviceID.isEmpty ? "\(deviceName)|\(model)" : deviceID }
    var title: String { model.isEmpty ? deviceName : "\(deviceName) (\(model))" }

    func matches(_ wanted: String) -> Bool {
        let asked = wanted.lowercased()
        let id = deviceID.lowercased()
        // The camera id this Mac gives the phone and this one share a stem.
        if id.count >= 28, asked.count >= 28, id.hasPrefix(asked.prefix(28)) { return true }
        return id == asked || model.lowercased().contains(asked)
            || deviceName.lowercased().contains(asked)
    }
}

/// Reads a property by name when the object has it. The menu items carry what
/// they stand for, which names the phone; nothing here fails without it.
func keyed(_ object: Any?, _ key: String) -> Any? {
    guard let object = object as? NSObject, object.responds(to: NSSelectorFromString(key)) else {
        return nil
    }
    return object.value(forKey: key)
}

func phoneActions(in menu: NSMenu?) -> [PhoneAction] {
    var found: [PhoneAction] = []
    var header = ""
    var position = 0
    for item in menu?.items ?? [] {
        if item.isSeparatorItem {
            header = ""
            position = 0
            continue
        }
        guard let represented = item.representedObject else {
            header = item.title
            position = 0
            continue
        }
        let service = keyed(represented, "sidecarService")
        let name = keyed(service, "name") as? String ?? ""
        let device = (keyed(service, "devices") as? [Any])?.first
        let identifier = keyed(device, "identifier")
        let byPosition = ["photo", "scan", "sketch"][min(position, 2)]
        let kind =
            name.contains("TakePhoto") ? "photo"
            : name.contains("Scan") ? "scan"
            : name.contains("Sketch") ? "sketch" : byPosition
        found.append(
            PhoneAction(
                item: item,
                kind: kind,
                deviceName: keyed(device, "name") as? String ?? header,
                model: keyed(device, "model") as? String ?? "",
                deviceID: (identifier as? String) ?? (identifier as? UUID)?.uuidString ?? ""))
        position += 1
    }
    return found
}

/// What the phone sent: a picture, or a scan as a PDF.
struct Piece {
    let data: Data
    let isPDF: Bool
    let preview: CGImage?
}

/// The picture as it should be seen, its rotation applied.
func upright(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
    let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: max(width, height, 1),
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

func pieces(from pasteboard: NSPasteboard) -> [Piece] {
    let pictures = ["public.jpeg", "public.heic", "public.heif", "public.png", "public.tiff"].map {
        NSPasteboard.PasteboardType($0)
    }
    let pdf = NSPasteboard.PasteboardType("com.adobe.pdf")
    var found: [Piece] = []

    func take(_ data: Data?, isPDF: Bool) -> Bool {
        guard let data, !data.isEmpty else { return false }
        if isPDF {
            let page = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            found.append(Piece(data: data, isPDF: true, preview: page))
            return true
        }
        guard let image = upright(data) else { return false }
        found.append(Piece(data: data, isPDF: false, preview: image))
        return true
    }

    // Each item as data, a picture before a PDF.
    for item in pasteboard.pasteboardItems ?? [] {
        if pictures.contains(where: { take(item.data(forType: $0), isPDF: false) }) { continue }
        _ = take(item.data(forType: pdf), isPDF: true)
    }
    // Files the pasteboard points at.
    if found.isEmpty {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        for url in urls where url.isFileURL {
            let data = try? Data(contentsOf: url)
            _ = take(data, isPDF: url.pathExtension.lowercased() == "pdf")
        }
    }
    // The pasteboard as a whole, then whatever AppKit can make a picture of.
    if found.isEmpty {
        if !pictures.contains(where: { take(pasteboard.data(forType: $0), isPDF: false) }) {
            _ = take(pasteboard.data(forType: pdf), isPDF: true)
        }
    }
    if found.isEmpty, let image = NSImage(pasteboard: pasteboard) {
        _ = take(image.tiffRepresentation, isPDF: false)
    }
    return found
}

func isJPEG(_ data: Data) -> Bool {
    data.count > 2 && data[data.startIndex] == 0xff && data[data.startIndex + 1] == 0xd8
}

func encodeJPEG(_ image: CGImage) -> Data? {
    let out = NSMutableData()
    guard
        let destination = CGImageDestinationCreateWithData(
            out, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    let quality: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
    CGImageDestinationAddImage(destination, image, quality as CFDictionary)
    return CGImageDestinationFinalize(destination) ? out as Data : nil
}

/// The window's body: its own background, so a picture of it reads as it looks.
final class Backdrop: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

/// Shows the photo and takes the crop: drag for a rectangle, double-click to
/// clear it. It is also the view macOS hands the phone's photo to.
final class Canvas: NSView, NSServicesMenuRequestor {
    var image: CGImage? {
        didSet {
            selection = nil
            needsDisplay = true
        }
    }
    var onReceive: ((NSPasteboard) -> Bool)?
    private(set) var asks = 0
    private var selection: NSRect?
    private var anchor: NSPoint?

    override var acceptsFirstResponder: Bool { true }

    override func validRequestor(
        forSendType sendType: NSPasteboard.PasteboardType?,
        returnType: NSPasteboard.PasteboardType?
    ) -> Any? {
        asks += 1
        if let returnType, NSImage.imageTypes.contains(returnType.rawValue) { return self }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pboard: NSPasteboard) -> Bool {
        trace("readSelection types=\((pboard.types ?? []).map(\.rawValue)) items=\(pboard.pasteboardItems?.count ?? 0)")
        return onReceive?(pboard) ?? false
    }

    /// Where the picture sits: as large as fits, centred.
    private var pictureFrame: NSRect {
        guard let image else { return .zero }
        let room = bounds.insetBy(dx: 8, dy: 8)
        let scale = min(room.width / CGFloat(image.width), room.height / CGFloat(image.height))
        let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        return NSRect(
            x: room.midX - size.width / 2, y: room.midY - size.height / 2,
            width: size.width, height: size.height)
    }

    /// The crop in the picture's own pixels, counted from its top left; nil
    /// when nothing is selected.
    var cropRect: CGRect? {
        guard let image, let selection else { return nil }
        let frame = pictureFrame
        guard frame.width > 0 else { return nil }
        let scale = CGFloat(image.width) / frame.width
        let height = selection.height * scale
        let fromBottom = (selection.minY - frame.minY) * scale
        let rect = CGRect(
            x: (selection.minX - frame.minX) * scale,
            y: CGFloat(image.height) - fromBottom - height,
            width: selection.width * scale,
            height: height
        ).integral
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let inside = rect.intersection(whole)
        return inside.width >= 16 && inside.height >= 16 ? inside : nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        selection = nil
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.underPageBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        let frame = pictureFrame
        context.interpolationQuality = .high
        context.draw(image, in: frame)
        guard let selection else { return }
        let shade = NSBezierPath(rect: frame)
        shade.appendRect(selection)
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill()
        shade.fill()
        NSColor.white.setStroke()
        let edge = NSBezierPath(rect: selection)
        edge.lineWidth = 1.5
        edge.stroke()
    }

    private func inPicture(_ event: NSEvent) -> NSPoint {
        let point = convert(event.locationInWindow, from: nil)
        let frame = pictureFrame
        return NSPoint(
            x: min(max(point.x, frame.minX), frame.maxX),
            y: min(max(point.y, frame.minY), frame.maxY))
    }

    override func mouseDown(with event: NSEvent) {
        guard image != nil else { return }
        selection = nil
        anchor = event.clickCount >= 2 ? nil : inPicture(event)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let point = inPicture(event)
        selection = NSRect(
            x: min(anchor.x, point.x), y: min(anchor.y, point.y),
            width: abs(point.x - anchor.x), height: abs(point.y - anchor.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        anchor = nil
        if let selection, selection.width < 8 || selection.height < 8 {
            self.selection = nil
            needsDisplay = true
        }
    }
}

final class Importer: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let out: String
    private let wanted: String
    private let firstKind: String
    private let isDry: Bool
    private let selfTest: String?
    private let snapshot: String?
    private let isAutoAdd: Bool
    private var window: NSWindow!
    private let canvas = Canvas()
    private let status = NSTextField(wrappingLabelWithString: "Looking for your iPhone...")
    private let phonePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let photoButton = NSButton(title: "Take Photo", target: nil, action: nil)
    private let scanButton = NSButton(title: "Scan Document", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let addButton = NSButton(title: "Add to Claude", target: nil, action: nil)
    private let importItem = NSMenuItem(title: "Import from iPhone", action: nil, keyEquivalent: "")
    private let fileMenu = NSMenu(title: "File")
    private var actions: [PhoneAction] = []
    private var phones: [String] = []
    private var used: PhoneAction?
    private var received: [Piece] = []
    private var looks = 0
    private var hasStarted = false

    init(
        out: String, wanted: String, kind: String, isDry: Bool,
        selfTest: String?, snapshot: String?, isAutoAdd: Bool
    ) {
        self.out = out
        self.wanted = wanted
        self.firstKind = kind
        self.isDry = isDry
        self.selfTest = selfTest
        self.snapshot = snapshot
        self.isAutoAdd = isAutoAdd
    }

    // macOS hands the phone's photo to whoever answers this for the window
    // that has the keyboard: the canvas when it holds the keyboard, and
    // through the app's delegate when something else in the window does.
    @objc(validRequestorForSendType:returnType:)
    func validRequestor(
        forSendType sendType: NSPasteboard.PasteboardType?,
        returnType: NSPasteboard.PasteboardType?
    ) -> Any? {
        if let returnType, NSImage.imageTypes.contains(returnType.rawValue) { return canvas }
        return nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        canvas.onReceive = { [weak self] pasteboard in self?.receive(pasteboard) ?? false }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        trace("launched kind=\(firstKind) wanted=\(wanted)")
        if let selfTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.runSelfTest(selfTest)
            }
        } else {
            look()
        }
        // Nobody waits on a window forever.
        DispatchQueue.main.asyncAfter(deadline: .now() + 540) {
            fail("timeout", "No photo arrived from the iPhone in time.")
        }
    }

    // macOS fills "Import from iPhone" only in an app's main menu, for the
    // view that has the keyboard. The menu bar never shows (this app has no
    // Dock icon); the items are found there and their actions sent directly.
    private func buildMenu() {
        let main = NSMenu(title: "Main")
        let appItem = NSMenuItem(title: "iPhone camera", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "iPhone camera")
        let quit = NSMenuItem(title: "Quit", action: #selector(cancel), keyEquivalent: "q")
        quit.target = self
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        main.addItem(appItem)
        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        fileItem.submenu = fileMenu
        importItem.identifier = NSMenuItem.importFromDeviceIdentifier
        importItem.submenu = NSMenu(title: "Import from iPhone")
        fileMenu.addItem(importItem)
        main.addItem(fileItem)
        NSApp.mainMenu = main
    }

    private func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "iPhone camera"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.minSize = NSSize(width: 620, height: 440)

        status.font = .systemFont(ofSize: 13)
        status.textColor = .secondaryLabelColor
        let wired: [(NSButton, Selector)] = [
            (photoButton, #selector(takePhoto)), (scanButton, #selector(scanDocument)),
            (cancelButton, #selector(cancel)), (addButton, #selector(add)),
        ]
        for (button, action) in wired {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        cancelButton.keyEquivalent = "\u{1b}"
        addButton.keyEquivalent = "\r"
        addButton.isEnabled = false
        phonePopup.isHidden = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [
            phonePopup, photoButton, scanButton, spacer, cancelButton, addButton,
        ])
        row.orientation = .horizontal
        row.spacing = 8
        canvas.setContentHuggingPriority(.defaultLow, for: .vertical)
        canvas.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        let column = NSStackView(views: [status, canvas, row])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        column.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        column.translatesAutoresizingMaskIntoConstraints = false
        let content = Backdrop()
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            column.topAnchor.constraint(equalTo: content.topAnchor),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            status.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -32),
            canvas.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -32),
            row.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -32),
            canvas.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
        ])
        window.contentView = content
        window.center()
    }

    /// Asks macOS which phones are about. They take a moment to be found, so
    /// it looks again for a few seconds before saying there is none.
    private func refreshActions() {
        NSApp.mainMenu?.update()
        fileMenu.update()
        importItem.submenu?.update()
        actions = phoneActions(in: importItem.submenu)
    }

    private var isReady: Bool {
        NSApp.isActive && window.isKeyWindow && window.firstResponder === canvas
    }

    private func look() {
        refreshActions()

        // The photo is handed to the window that has the keyboard, so nothing
        // is asked of the phone before this window does: a request sent
        // sooner is taken by the phone and its photo delivered to nobody.
        if actions.isEmpty || (!isReady && looks < 14) {
            looks += 1
            if !isReady {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(canvas)
            }
            if looks < 24 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    self?.look()
                }
                return
            }
        }
        trace("looked \(looks)x: actions=\(actions.count) ready=\(isReady) asks=\(canvas.asks)")

        if actions.isEmpty {
            if isDry { fail("no-iphone", "No iPhone offered to take a photo.") }
            status.stringValue =
                "No iPhone found. Keep it nearby and unlocked, with Wi-Fi and Bluetooth on and signed in to the same Apple Account, then press Take Photo."
            return
        }

        var titles: [String] = []
        phones = []
        for action in actions where !phones.contains(action.phone) {
            phones.append(action.phone)
            titles.append(action.title)
        }
        phonePopup.removeAllItems()
        for title in titles {
            phonePopup.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        phonePopup.isHidden = phones.count < 2

        // Which phone: the one asked for, else the one used last, else the
        // only one. With several and none of those, the person picks.
        let remembered = UserDefaults.standard.string(forKey: "phone") ?? ""
        let asked = wanted.isEmpty ? nil : actions.first { $0.matches(wanted) }?.phone
        let chosen =
            asked ?? (phones.contains(remembered) ? remembered : nil)
            ?? (phones.count == 1 ? phones.first : nil)
        if let chosen, let index = phones.firstIndex(of: chosen) {
            phonePopup.selectItem(at: index)
        }

        if isDry {
            let before = canvas.asks
            if let first = actions.first(where: { $0.kind == "photo" }) { validate(first) }
            emit([
                "ok": true,
                "phones": actions.filter { $0.kind == "photo" }.map {
                    ["name": $0.deviceName, "model": $0.model, "id": $0.deviceID]
                },
                "chosen": chosen ?? "",
                "isReady": isReady,
                "asksBefore": before,
                "asksAfterValidating": canvas.asks,
            ])
            exit(0)
        }

        if hasStarted { return }
        hasStarted = true
        if chosen == nil {
            status.stringValue = "Choose which iPhone to use, then press Take Photo."
        } else {
            start(firstKind)
        }
    }

    /// Has macOS settle who receives the result of this item, as opening the
    /// menu over it would.
    private func validate(_ action: PhoneAction) {
        importItem.submenu?.update()
        _ = (action.item.target as AnyObject?)?.validateMenuItem?(action.item)
    }

    private func start(_ kind: String) {
        // The items are macOS's own and it replaces them after each use: read
        // them again every time.
        refreshActions()
        if actions.isEmpty {
            status.stringValue =
                "No iPhone found. Keep it nearby and unlocked, with Wi-Fi and Bluetooth on, then press Take Photo."
            trace("start \(kind): no actions")
            return
        }
        let index = max(phonePopup.indexOfSelectedItem, 0)
        guard index < phones.count,
            let action = actions.first(where: { $0.phone == phones[index] && $0.kind == kind }),
            let selector = action.item.action
        else {
            status.stringValue = "This iPhone does not offer that right now. Try again in a moment."
            trace("start \(kind): no action for phone \(index) of \(phones.count)")
            return
        }
        used = action
        UserDefaults.standard.set(action.phone, forKey: "phone")
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        validate(action)
        status.stringValue =
            kind == "scan"
            ? "Scan the document on your iPhone, then tap Save."
            : "Take the photo on your iPhone, then tap Use Photo. Its camera screen has the preview, zoom and flash."
        let isSent = NSApp.sendAction(selector, to: action.item.target, from: action.item)
        trace("start \(kind) on \(action.title): sent=\(isSent) ready=\(isReady) asks=\(canvas.asks)")
        if !isSent {
            status.stringValue = "The iPhone could not be asked. Press Take Photo to try again."
        }
    }

    /// Stands in for the phone: hands the canvas a picture from a file, as
    /// macOS would, so the review and the save can be checked without one.
    private func runSelfTest(_ path: String) {
        guard let data = FileManager.default.contents(atPath: path) else {
            fail("usage", "--selftest needs a readable picture")
        }
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType("public.jpeg"))
        let isTaken = canvas.readSelection(from: pasteboard)
        trace("selftest: taken=\(isTaken) addEnabled=\(addButton.isEnabled)")
        window.layoutIfNeeded()
        let laid: [(String, NSView)] = [
            ("status", status), ("canvas", canvas), ("photo", photoButton), ("scan", scanButton),
            ("cancel", cancelButton), ("add", addButton), ("popup", phonePopup),
        ]
        for (name, view) in laid {
            let frame = view.convert(view.bounds, to: nil)
            trace("layout \(name): \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)) hidden=\(view.isHidden) title=\((view as? NSButton)?.title ?? (view as? NSTextField)?.stringValue ?? "")")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            if let snapshot, let view = window.contentView,
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: snapshot))
            }
            if isAutoAdd {
                add()
            } else {
                emit(["ok": isTaken, "selftest": true])
                exit(0)
            }
        }
    }

    private func receive(_ pasteboard: NSPasteboard) -> Bool {
        let found = pieces(from: pasteboard)
        trace("received \(found.count) piece(s): \(found.map { "\($0.data.count)B pdf=\($0.isPDF) preview=\($0.preview.map { "\($0.width)x\($0.height)" } ?? "none")" })")
        guard !found.isEmpty else {
            status.stringValue =
                "The iPhone sent nothing this Mac could read. Press Take Photo to try again."
            return false
        }
        received = found
        canvas.image = found.first?.preview
        addButton.isEnabled = true
        photoButton.title = "Retake"
        status.stringValue =
            found.count > 1
            ? "\(found.count) pages arrived. Press Return to add them to Claude."
            : "Drag on the photo to crop it; double-click clears the crop. Press Return to add it to Claude."
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return true
    }

    @objc private func takePhoto() { start("photo") }
    @objc private func scanDocument() { start("scan") }

    @objc private func cancel() {
        fail("cancelled", "No photo was added.")
    }

    func windowDidBecomeKey(_ notification: Notification) {
        trace("window became key")
    }

    func windowWillClose(_ notification: Notification) {
        cancel()
    }

    @objc private func add() {
        guard !received.isEmpty else { return }
        let base = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
        let stem = base.deletingPathExtension().path
        let crop = received.count == 1 ? canvas.cropRect : nil
        var paths: [String] = []
        var width = 0
        var height = 0
        do {
            try FileManager.default.createDirectory(
                at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
            for (index, piece) in received.enumerated() {
                let name = index == 0 ? stem : "\(stem)-\(index + 1)"
                if piece.isPDF {
                    try piece.data.write(to: URL(fileURLWithPath: "\(name).pdf"), options: .atomic)
                    paths.append("\(name).pdf")
                    continue
                }
                guard var image = piece.preview else { continue }
                var data = piece.data
                if let crop, let cut = image.cropping(to: crop), let encoded = encodeJPEG(cut) {
                    image = cut
                    data = encoded
                } else if !isJPEG(data), let encoded = encodeJPEG(image) {
                    data = encoded
                }
                try data.write(to: URL(fileURLWithPath: "\(name).jpg"), options: .atomic)
                paths.append("\(name).jpg")
                if index == 0 {
                    width = image.width
                    height = image.height
                }
            }
        } catch {
            status.stringValue = "The photo could not be saved: \(error.localizedDescription)"
            trace("add: \(error.localizedDescription)")
            return
        }
        guard let first = paths.first else {
            status.stringValue = "The photo could not be saved."
            trace("add: nothing written")
            return
        }
        trace("add: wrote \(paths)")
        emit([
            "ok": true,
            "path": first,
            "paths": paths,
            "width": width,
            "height": height,
            "isCropped": crop != nil,
            "device": used?.deviceName ?? "",
            "model": used?.model ?? "",
        ])
        exit(0)
    }
}

// MARK: - Arguments

var arguments = Array(CommandLine.arguments.dropFirst())
let verb = arguments.isEmpty ? "" : arguments.removeFirst()

func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

// The camera framework refuses a setting it does not like by raising an
// exception, which Swift cannot catch: say why before the process ends, so
// the caller reads a reason and not silence.
NSSetUncaughtExceptionHandler { exception in
    emit([
        "ok": false,
        "code": "exception",
        "message": "The camera refused the photo: \(exception.reason ?? exception.name.rawValue)",
    ])
    exit(1)
}

switch verb {
case "list":
    emit(["ok": true, "devices": iphoneCameras().map(describe)])
    exit(0)
case "import":
    resultFile = option("--result")
    traceFile = resultFile.map { $0 + ".log" }
    if let traceFile { try? Data().write(to: URL(fileURLWithPath: traceFile)) }
    guard let out = option("--out") else {
        fail("usage", "import needs --out <file.jpg>")
    }
    let importer = Importer(
        out: out,
        wanted: option("--device") ?? "",
        kind: option("--kind") == "scan" ? "scan" : "photo",
        isDry: arguments.contains("--dry"),
        selfTest: option("--selftest"),
        snapshot: option("--snapshot"),
        isAutoAdd: arguments.contains("--auto-add"))
    let app = NSApplication.shared
    app.delegate = importer
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(importer) { app.run() }
case "capture":
    resultFile = option("--result")
    guard let out = option("--out") else {
        fail("usage", "capture needs --out <file.jpg>")
    }
    let settle = min(max(Double(option("--settle") ?? "") ?? 1.5, 0), 10)
    let maxDim = Int(option("--max-dim") ?? "").flatMap { $0 >= 64 ? $0 : nil }
    let wanted = option("--device")
    let isPlain = arguments.contains("--plain")
    DispatchQueue.global(qos: .userInitiated).async {
        capture(out: out, wanted: wanted, settle: settle, maxDim: maxDim, isPlain: isPlain)
        exit(0)
    }
    dispatchMain()
default:
    fail("usage", "usage: iphone-snap import --out <file.jpg> [--device <text>] [--kind photo|scan] [--result <file.json>] | capture --out <file.jpg> [--device <text>] [--plain] [--result <file.json>] | list")
}
