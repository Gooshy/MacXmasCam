import CoreMediaIO
import CoreVideo
import CoreGraphics
import CoreText
import Foundation
import IOKit.audio
import os.log

// The virtual camera exposes two streams:
//  * a *source* stream that meeting apps (Zoom, Teams, Meet…) read from
//  * a *sink* stream that the XmasCam app writes processed frames into
// Frames arriving on the sink are forwarded straight to the source. When the
// app isn't running (no frames from it for 0.5 s), a placeholder frame is shown instead.

let kFrameRate: Int32 = 30
let kWidth: Int32 = 1280
let kHeight: Int32 = 720
let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "XmasCam.Extension", category: "camera")

@inline(__always) func hostTimeNanos() -> UInt64 {
    let t = CMClockGetTime(CMClockGetHostTimeClock())
    return UInt64(max(0, CMTimeGetSeconds(t)) * Double(NSEC_PER_SEC))
}

// MARK: - Device

final class ExtensionDeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var streamSource: ExtensionStreamSource!
    private var streamSink: ExtensionStreamSink!

    private let queue = DispatchQueue(label: "xmascam.extension", qos: .userInteractive)
    private var sourceClients = 0
    private var sinkActive = false
    private var sinkClient: CMIOExtensionClient?
    private var lastSinkFrame: UInt64 = 0
    private var timer: DispatchSourceTimer?
    private var placeholder: CVPixelBuffer?
    private var placeholderFormat: CMFormatDescription?

    init(localizedName: String) {
        super.init()
        let deviceID = UUID(uuidString: "6A1F3E2C-7B9D-4C8E-A5F1-2D3B4C5D6E7F")!
        device = CMIOExtensionDevice(localizedName: localizedName, deviceID: deviceID,
                                     legacyDeviceID: deviceID.uuidString, source: self)

        var formatDescription: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCVPixelFormatType_32BGRA,
                                       width: kWidth, height: kHeight, extensions: nil,
                                       formatDescriptionOut: &formatDescription)
        // Offer 30 and 60 fps; the XmasCam app sends whichever its camera is running at.
        let frame30 = CMTime(value: 1, timescale: 30), frame60 = CMTime(value: 1, timescale: 60)
        let streamFormat = CMIOExtensionStreamFormat(formatDescription: formatDescription!,
                                                     maxFrameDuration: frame30,
                                                     minFrameDuration: frame60,
                                                     validFrameDurations: [frame30, frame60])

        streamSource = ExtensionStreamSource(localizedName: "XmasCam.Video",
                                             streamID: UUID(uuidString: "6A1F3E2C-7B9D-4C8E-A5F1-2D3B4C5D6E80")!,
                                             streamFormat: streamFormat, owner: self)
        streamSink = ExtensionStreamSink(localizedName: "XmasCam.Video.Sink",
                                         streamID: UUID(uuidString: "6A1F3E2C-7B9D-4C8E-A5F1-2D3B4C5D6E81")!,
                                         streamFormat: streamFormat, owner: self)
        do {
            try device.addStream(streamSource.stream)
            try device.addStream(streamSink.stream)
        } catch {
            fatalError("Failed to add streams: \(error.localizedDescription)")
        }
        placeholder = makePlaceholder()
        if let placeholder {
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: placeholder,
                                                         formatDescriptionOut: &placeholderFormat)
        }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let props = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) { props.transportType = kIOAudioDeviceTransportTypeVirtual }
        if properties.contains(.deviceModel) { props.model = "XmasCam Virtual Camera" }
        return props
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    // MARK: Source (meeting apps reading)

    func startStreaming() {
        queue.async {
            self.sourceClients += 1
            guard self.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / Double(kFrameRate), leeway: .milliseconds(2))
            timer.setEventHandler { self.sendPlaceholderIfIdle() }
            timer.resume()
            self.timer = timer
        }
    }

    func stopStreaming() {
        queue.async {
            self.sourceClients = max(0, self.sourceClients - 1)
            if self.sourceClients == 0 {
                self.timer?.cancel()
                self.timer = nil
            }
        }
    }

    private func sendPlaceholderIfIdle() {
        let now = hostTimeNanos()
        // App frames arrived recently: they drive the output, nothing to do.
        guard now &- lastSinkFrame > 500_000_000 else { return }
        guard let placeholder, let placeholderFormat else { return }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: kFrameRate),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        let err = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: placeholder,
                                                           formatDescription: placeholderFormat,
                                                           sampleTiming: &timing, sampleBufferOut: &sampleBuffer)
        if err == noErr, let sampleBuffer {
            streamSource.stream.send(sampleBuffer, discontinuity: [], hostTimeInNanoseconds: now)
        }
    }

    // MARK: Sink (XmasCam app writing)

    func startSink(client: CMIOExtensionClient) {
        queue.async {
            self.sinkClient = client
            self.sinkActive = true
            self.consumeNext()
        }
    }

    func stopSink() {
        queue.async {
            self.sinkActive = false
            self.sinkClient = nil
        }
    }

    private func consumeNext() {
        guard sinkActive, let client = sinkClient else { return }
        streamSink.stream.consumeSampleBuffer(from: client) { [weak self] sampleBuffer, sequence, _, _, _ in
            guard let self else { return }
            self.queue.async {
                guard let sampleBuffer else {
                    self.queue.asyncAfter(deadline: .now() + .milliseconds(5)) { self.consumeNext() }
                    return
                }
                let now = hostTimeNanos()
                self.lastSinkFrame = now
                if self.sourceClients > 0 {
                    self.streamSource.stream.send(sampleBuffer, discontinuity: [], hostTimeInNanoseconds: now)
                }
                let output = CMIOExtensionScheduledOutput(sequenceNumber: sequence, hostTimeInNanoseconds: now)
                self.streamSink.stream.notifyScheduledOutputChanged(output)
                self.consumeNext()
            }
        }
    }

    // MARK: Placeholder

    private func makePlaceholder() -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        CVPixelBufferCreate(kCFAllocatorDefault, Int(kWidth), Int(kHeight), kCVPixelFormatType_32BGRA,
                            attrs as CFDictionary, &pixelBuffer)
        guard let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer),
                                  width: Int(kWidth), height: Int(kHeight), bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return pixelBuffer }

        let w = CGFloat(kWidth), h = CGFloat(kHeight)
        ctx.setFillColor(CGColor(red: 0.05, green: 0.08, blue: 0.15, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // A light dusting of static flakes.
        var seed: UInt64 = 42
        func rand() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1)
        }
        for _ in 0..<220 {
            let r = 1 + rand() * 3
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.35 + rand() * 0.5))
            ctx.fillEllipse(in: CGRect(x: rand() * w, y: rand() * h, width: r, height: r))
        }

        func drawCentered(_ text: String, size: CGFloat, y: CGFloat, alpha: CGFloat) {
            let font = CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
            let attributed = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
            ])
            let line = CTLineCreateWithAttributedString(attributed)
            let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            ctx.textPosition = CGPoint(x: (w - bounds.width) / 2, y: y)
            CTLineDraw(line, ctx)
        }
        drawCentered("❄︎ XmasCam", size: 64, y: h / 2 + 10, alpha: 1)
        drawCentered("Open the XmasCam app to start the snow", size: 30, y: h / 2 - 50, alpha: 0.7)
        return pixelBuffer
    }
}

// MARK: - Source stream

final class ExtensionStreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private unowned let owner: ExtensionDeviceSource
    private let streamFormat: CMIOExtensionStreamFormat

    init(localizedName: String, streamID: UUID, streamFormat: CMIOExtensionStreamFormat, owner: ExtensionDeviceSource) {
        self.owner = owner
        self.streamFormat = streamFormat
        super.init()
        stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID, direction: .source,
                                     clockType: .hostTime, source: self)
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }
    var activeFormatIndex: Int = 0
    var frameDuration = CMTime(value: 1, timescale: 30)

    var availableProperties: Set<CMIOExtensionProperty> { [.streamActiveFormatIndex, .streamFrameDuration] }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { props.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { props.frameDuration = frameDuration }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let index = streamProperties.activeFormatIndex { activeFormatIndex = index }
        if let duration = streamProperties.frameDuration { frameDuration = duration }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }
    func startStream() throws { owner.startStreaming() }
    func stopStream() throws { owner.stopStreaming() }
}

// MARK: - Sink stream

final class ExtensionStreamSink: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private unowned let owner: ExtensionDeviceSource
    private let streamFormat: CMIOExtensionStreamFormat
    private var client: CMIOExtensionClient?

    init(localizedName: String, streamID: UUID, streamFormat: CMIOExtensionStreamFormat, owner: ExtensionDeviceSource) {
        self.owner = owner
        self.streamFormat = streamFormat
        super.init()
        stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID, direction: .sink,
                                     clockType: .hostTime, source: self)
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }
    var activeFormatIndex: Int = 0
    var frameDuration = CMTime(value: 1, timescale: 30)

    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration, .streamSinkBufferQueueSize,
         .streamSinkBuffersRequiredForStartup, .streamSinkBufferUnderrunCount, .streamSinkEndOfData]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { props.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { props.frameDuration = frameDuration }
        if properties.contains(.streamSinkBufferQueueSize) { props.sinkBufferQueueSize = 1 }
        if properties.contains(.streamSinkBuffersRequiredForStartup) { props.sinkBuffersRequiredForStartup = 1 }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let index = streamProperties.activeFormatIndex { activeFormatIndex = index }
        if let duration = streamProperties.frameDuration { frameDuration = duration }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        self.client = client
        return true
    }

    func startStream() throws {
        guard let client else { return }
        owner.startSink(client: client)
    }

    func stopStream() throws { owner.stopSink() }
}

// MARK: - Provider

final class ExtensionProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: ExtensionDeviceSource!

    init(clientQueue: DispatchQueue?) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        deviceSource = ExtensionDeviceSource(localizedName: "XmasCam")
        do {
            try provider.addDevice(deviceSource.device)
        } catch {
            fatalError("Failed to add device: \(error.localizedDescription)")
        }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let props = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { props.manufacturer = "XmasCam" }
        return props
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}
