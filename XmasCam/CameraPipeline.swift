import AVFoundation
import Combine
import CoreImage
import QuartzCore
import Vision
import os

/// Webcam → person segmentation → snow simulation → composite → virtual camera + preview.
final class CameraPipeline: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published private(set) var cameras: [AVCaptureDevice] = []
    @Published var selectedCameraID: String = "" {
        didSet {
            guard oldValue != selectedCameraID else { return }
            if !selectedCameraID.isEmpty { UserDefaults.standard.set(selectedCameraID, forKey: "cameraID") }
            configureSession()
        }
    }
    @Published var params = SnowParams() {
        didSet {
            paramsLock.withLock { sharedParams = params }
            if oldValue.smooth60 != params.smooth60 { configureSession() }
            if let data = try? JSONEncoder().encode(params) { UserDefaults.standard.set(data, forKey: "snowParams") }
        }
    }
    @Published var lightStrings: [LightString] = [] {
        didSet {
            syncLights()
            if let data = try? JSONEncoder().encode(lightStrings) { UserDefaults.standard.set(data, forKey: "lightStrings") }
        }
    }
    /// The string currently being placed by clicking in the preview.
    @Published var draftLight: LightString? { didSet { syncLights() } }
    @Published var ornaments: [Ornament] = [] {
        didSet {
            syncLights()
            if let data = try? JSONEncoder().encode(ornaments) { UserDefaults.standard.set(data, forKey: "ornaments") }
        }
    }

    enum EditMode: Equatable { case none, draped, wrapped, outline, rectangle, ornaments }
    @Published private(set) var editMode: EditMode = .none
    @Published private(set) var editStatus = ""
    @Published var ornamentColor: OrnamentColor? = nil     // nil = random
    @Published var ornamentSize: Float = 0.018
    @Published private(set) var fps: Double = 0
    @Published private(set) var virtualCameraConnected = false
    @Published private(set) var cameraDenied = false
    /// What the camera is actually doing, e.g. "1280×720 at 60 fps".
    @Published private(set) var cameraMode = ""

    let displayLayer = AVSampleBufferDisplayLayer()

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "xmascam.session")
    private let videoQueue = DispatchQueue(label: "xmascam.video", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private let paramsLock = NSLock()
    private var sharedParams = SnowParams()
    private var sharedLights: [LightString] = []
    private var sharedOrnaments: [Ornament] = []
    private var lastPixelBuffer: CVPixelBuffer?      // video queue only; used to outline objects

    private let sim = SnowSimulation(width: 320, height: 180)
    private let renderer = SnowRenderer(simWidth: 320, simHeight: 180)
    private let drifts = CornerDrifts(columns: 320, frameSize: CGSize(width: 1280, height: 720))
    private let sink = VirtualCameraSink()
    private let sleigh = SantaSleigh(size: CGSize(width: 1280, height: 720))
    private let handPose: VNDetectHumanHandPoseRequest = {
        let r = VNDetectHumanHandPoseRequest()
        r.maximumHandCount = 2
        return r
    }()
    private var lightsTime: Float = 0
    private let segmentation: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()
    private let sequenceHandler = VNSequenceRequestHandler()

    private var started = false
    private var effectsMix: Float = 1
    private let visionQueue = DispatchQueue(label: "xmascam.vision", qos: .userInitiated)
    private let visionLock = NSLock()
    private var visionBusy = false
    private var visionPass = 0
    private var latestMask: CVPixelBuffer?
    private var latestHands: [HandCircle] = []
    private var lastVisionDuration: CFTimeInterval = 0
    private var stageTimes: [CFTimeInterval] = [0, 0, 0, 0]
    private var stageFrames = 0
    private var lastTimingLog: CFTimeInterval = 0
    private let perfLog = Logger(subsystem: "XmasCam", category: "perf")
    private var lastFrameTime: CFTimeInterval = 0
    private var fpsFrames = 0
    private var fpsWindowStart: CFTimeInterval = 0

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "snowParams"),
           let saved = Self.decodeMergingDefaults(data) {
            params = saved
        }
        if let data = UserDefaults.standard.data(forKey: "lightStrings"),
           let saved = try? JSONDecoder().decode([LightString].self, from: data) {
            lightStrings = saved
        }
        if let data = UserDefaults.standard.data(forKey: "ornaments"),
           let saved = try? JSONDecoder().decode([Ornament].self, from: data) {
            ornaments = saved
        }
        paramsLock.withLock { sharedParams = params }
        syncLights()
        displayLayer.videoGravity = .resizeAspect
        sink.onConnectionChange = { [weak self] connected in
            self?.perfLog.notice("virtual camera \(connected ? "connected" : "disconnected", privacy: .public)")
            DispatchQueue.main.async { self?.virtualCameraConnected = connected }
        }
    }

    func start() {
        guard !started else { return }
        started = true
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                guard granted else { self.cameraDenied = true; return }
                self.refreshCameras()
                self.chooseCamera()
            }
        }
        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshCameras()
        }
        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshCameras()
        }
    }

    func refreshCameras() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
            mediaType: .video, position: .unspecified)
        // Never offer our own virtual camera as an input: instant feedback loop.
        cameras = discovery.devices.filter { !$0.localizedName.contains("XmasCam") }
        // If the camera in use was unplugged, move to the next best one.
        if !selectedCameraID.isEmpty, !cameras.contains(where: { $0.uniqueID == selectedCameraID }) { chooseCamera() }
        // A camera you chose before (e.g. your Brio) was just plugged back in: switch back to it.
        if let saved = UserDefaults.standard.string(forKey: "cameraID"), saved != selectedCameraID,
           cameras.contains(where: { $0.uniqueID == saved }) {
            selectedCameraID = saved
        }
    }

    /// The camera you picked last time if it's connected, otherwise an external webcam, otherwise the built-in one.
    private func chooseCamera() {
        let saved = UserDefaults.standard.string(forKey: "cameraID")
        let pick = cameras.first { $0.uniqueID == saved }
            ?? cameras.first { $0.deviceType == .external }
            ?? cameras.first { $0.deviceType == .builtInWideAngleCamera }
            ?? cameras.first
        guard let pick, pick.uniqueID != selectedCameraID else { return }
        let remembered = saved
        selectedCameraID = pick.uniqueID
        // Falling back temporarily shouldn't overwrite the camera you actually prefer.
        if let remembered, pick.uniqueID != remembered, !cameras.contains(where: { $0.uniqueID == remembered }) {
            UserDefaults.standard.set(remembered, forKey: "cameraID")
        }
    }

    /// Saved settings laid over the current defaults, so settings added in newer versions keep their defaults.
    private static func decodeMergingDefaults(_ data: Data) -> SnowParams? {
        guard let defaults = try? JSONEncoder().encode(SnowParams()),
              var merged = try? JSONSerialization.jsonObject(with: defaults) as? [String: Any],
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        merged.merge(saved) { _, new in new }
        guard let json = try? JSONSerialization.data(withJSONObject: merged) else { return nil }
        return try? JSONDecoder().decode(SnowParams.self, from: json)
    }

    // MARK: Simulation controls

    func flySleighNow() { videoQueue.async { self.sleigh.launchNow() } }

    func resetSnow() { videoQueue.async { self.sim.reset(); self.drifts.clear() } }
    func relearnRoom() { videoQueue.async { self.sim.relearnScene(); self.sim.reset() } }
    func fastForward(seconds: Float) {
        videoQueue.async {
            let p = self.paramsLock.withLock { self.sharedParams }
            self.sim.fastForward(seconds: seconds, params: p)
            self.drifts.fill(size: p.driftSize)
        }
    }

    // MARK: Lights editing

    private func syncLights() {
        var all = lightStrings
        if let draftLight { all.append(draftLight) }
        paramsLock.withLock { sharedLights = all; sharedOrnaments = ornaments }
    }

    func beginEditing(_ mode: EditMode) {
        finishLights()
        editMode = mode
        editStatus = ""
        if !params.lightsOn { params.lightsOn = true }
        switch mode {
        case .draped: beginLights(.draped)
        case .wrapped: beginLights(.wrapped)
        default: break
        }
    }

    func endEditing() {
        finishLights()
        editMode = .none
        editStatus = ""
    }

    func cancelEditing() {
        draftLight = nil
        editMode = .none
        editStatus = ""
    }

    /// A click in the preview. `point` is normalised (0…1, origin top-left), unmirrored.
    func handleTap(_ point: CGPoint) {
        switch editMode {
        case .none, .rectangle: break
        case .draped, .wrapped: addDraftPoint(point)
        case .ornaments:
            ornaments.append(Ornament(position: point, color: ornamentColor ?? OrnamentColor.allCases.randomElement()!,
                                      size: ornamentSize))
        case .outline: outlineObject(at: point)
        }
    }

    /// A dragged box (normalised corners, unmirrored): lights run tightly round its edge.
    func addRectangle(from a: CGPoint, to b: CGPoint) {
        let minX = min(a.x, b.x), maxX = max(a.x, b.x), minY = min(a.y, b.y), maxY = max(a.y, b.y)
        guard maxX - minX > 0.01, maxY - minY > 0.01 else { return }
        lightStrings.append(LightString(kind: .outline,
                                        points: [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
                                                 CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)],
                                        closed: true))
    }

    func removeLights(_ id: UUID) { lightStrings.removeAll { $0.id == id } }
    func removeOrnament(_ id: UUID) { ornaments.removeAll { $0.id == id } }
    func removeAllDecorations() { lightStrings = []; ornaments = [] }

    /// Find the object under `point` with Vision's subject lifting, trace its outline, and string lights round it.
    private func outlineObject(at point: CGPoint) {
        editStatus = "Looking for an object there…"
        videoQueue.async {
            guard let buffer = self.lastPixelBuffer else { return }
            let points = Self.outline(in: buffer, at: point, transform: self.renderer.fillTransform(for:),
                                      outputSize: self.renderer.outputSize)
            DispatchQueue.main.async {
                guard let points, points.count >= 3 else {
                    self.editStatus = "Couldn't pick out an object there. Try another spot, or draw the lights by hand."
                    return
                }
                self.lightStrings.append(LightString(kind: .outline, points: points, closed: true))
                self.editStatus = "Added lights round it. Click another object, or press Done."
            }
        }
    }

    private static func outline(in buffer: CVPixelBuffer, at point: CGPoint,
                                transform: (CGRect) -> CGAffineTransform, outputSize: CGSize) -> [CGPoint]? {
        let w = CGFloat(CVPixelBufferGetWidth(buffer)), h = CGFloat(CVPixelBufferGetHeight(buffer))
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        let toOutput = transform(extent)
        // Output (top-left normalised) → source pixels (bottom-left).
        let outPx = CGPoint(x: point.x * outputSize.width, y: (1 - point.y) * outputSize.height)
        let src = outPx.applying(toOutput.inverted())
        let nx = src.x / w, ny = src.y / h
        guard (0...1).contains(nx), (0...1).contains(ny) else { return nil }

        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer)
        guard (try? handler.perform([request])) != nil, let observation = request.results?.first else { return nil }

        // Which instance is under the click?
        let instances = observation.instanceMask
        CVPixelBufferLockBaseAddress(instances, .readOnly)
        let mw = CVPixelBufferGetWidth(instances), mh = CVPixelBufferGetHeight(instances)
        let mx = min(mw - 1, max(0, Int(nx * CGFloat(mw)))), my = min(mh - 1, max(0, Int((1 - ny) * CGFloat(mh))))
        let rowBytes = CVPixelBufferGetBytesPerRow(instances)
        var label = 0
        if let base = CVPixelBufferGetBaseAddress(instances) {
            // Search a small neighbourhood so clicking a thin edge still works.
            outer: for r in 0...6 {
                for dy in -r...r {
                    for dx in -r...r {
                        let x = mx + dx, y = my + dy
                        guard x >= 0, y >= 0, x < mw, y < mh else { continue }
                        let v = Int(base.load(fromByteOffset: y * rowBytes + x, as: UInt8.self))
                        if v != 0 { label = v; break outer }
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(instances, .readOnly)
        guard label != 0,
              let mask = try? observation.generateMask(forInstances: IndexSet(integer: label)) else { return nil }

        // Trace the mask's outline.
        let contours = VNDetectContoursRequest()
        contours.detectsDarkOnLight = false
        contours.maximumImageDimension = 512
        let maskImage = CIImage(cvPixelBuffer: mask)
        guard (try? VNImageRequestHandler(ciImage: maskImage).perform([contours])) != nil,
              let result = contours.results?.first else { return nil }
        guard let largest = result.topLevelContours.max(by: { $0.pointCount < $1.pointCount }),
              let simplified = try? largest.polygonApproximation(epsilon: 0.003) else { return nil }

        return simplified.normalizedPoints.map { p in
            let o = CGPoint(x: CGFloat(p.x) * w, y: CGFloat(p.y) * h).applying(toOutput)
            return CGPoint(x: o.x / outputSize.width, y: 1 - o.y / outputSize.height)
        }
    }

    func beginLights(_ kind: LightString.Kind) {
        var draft = LightString(kind: kind)
        if kind == .wrapped, let last = lightStrings.last(where: { $0.kind == .wrapped }) { draft.wrapWidth = last.wrapWidth }
        draftLight = draft
        if !params.lightsOn { params.lightsOn = true }
    }

    /// `point` is normalised (0…1, origin top-left) in unmirrored output coordinates.
    func addDraftPoint(_ point: CGPoint) {
        guard var draft = draftLight else { return }
        if draft.kind == .draped, draft.points.count >= 3,
           hypot(point.x - draft.points[0].x, (point.y - draft.points[0].y) * 9 / 16) < 0.02 {
            draft.closed = true
            draftLight = draft
            finishLights()
            beginLights(.draped)     // ready for the next one
            return
        }
        draft.points.append(point)
        draftLight = draft
    }

    func undoDraftPoint() {
        guard var draft = draftLight, !draft.points.isEmpty else { return }
        draft.points.removeLast()
        draftLight = draft
    }

    func finishLights() {
        if let draft = draftLight, draft.points.count >= 2 { lightStrings.append(draft) }
        draftLight = nil
    }


    // MARK: Capture

    private func configureSession() {
        let id = selectedCameraID
        let wants60 = params.smooth60
        sessionQueue.async {
            guard let device = AVCaptureDevice(uniqueID: id),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }
            self.session.beginConfiguration()
            self.session.inputs.forEach { self.session.removeInput($0) }
            if self.session.canAddInput(input) { self.session.addInput(input) }
            self.session.sessionPreset = self.session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
            if !self.session.outputs.contains(self.output) {
                self.output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                self.output.alwaysDiscardsLateVideoFrames = true
                self.output.setSampleBufferDelegate(self, queue: self.videoQueue)
                if self.session.canAddOutput(self.output) { self.session.addOutput(self.output) }
            }
            self.session.commitConfiguration()
            self.lockFrameRate(device, fps: wants60 ? 60 : 30)
            if !self.session.isRunning { self.session.startRunning() }
            self.videoQueue.async { self.sim.relearnScene() }
        }
    }

    /// Lock a steady frame rate. Built-in cameras otherwise drop to ~15 fps in dim light to brighten the image.
    /// For 60 fps, pick the smallest 16:9 format of at least 1280×720 that can do it (e.g. a Logitech Brio's 720p60).
    private func lockFrameRate(_ device: AVCaptureDevice, fps: Double) {
        func supports(_ f: AVCaptureDevice.Format, _ rate: Double) -> AVFrameRateRange? {
            f.videoSupportedFrameRateRanges.first { $0.maxFrameRate >= rate - 0.5 && $0.minFrameRate <= rate + 0.5 }
        }
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }

        var note = ""
        if fps > 30 {
            let candidates = device.formats.filter { f in
                let d = dims(f)
                return d.width >= 1280 && d.height >= 720 && supports(f, fps) != nil
            }
            let best = candidates.min { a, b in
                let da = dims(a), db = dims(b)
                let wideA = abs(Double(da.width) / Double(da.height) - 16.0 / 9) < 0.01
                let wideB = abs(Double(db.width) / Double(db.height) - 16.0 / 9) < 0.01
                if wideA != wideB { return wideA }
                return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
            }
            if let best, let range = supports(best, fps) {
                device.activeFormat = best
                device.activeVideoMinFrameDuration = range.minFrameDuration
                device.activeVideoMaxFrameDuration = range.minFrameDuration
                let d = dims(best)
                publishCameraMode("\(d.width)×\(d.height) at \(Int(range.maxFrameRate.rounded())) fps")
                return
            }
            note = " (this camera can't do 60)"
        }
        if let range = supports(device.activeFormat, 30) {
            let target = CMTime(value: 1, timescale: 30)
            let clamped = max(min(target, range.maxFrameDuration), range.minFrameDuration)
            device.activeVideoMinFrameDuration = clamped
            device.activeVideoMaxFrameDuration = clamped
        }
        let d = dims(device.activeFormat)
        publishCameraMode("\(d.width)×\(d.height) at 30 fps\(note)")
    }

    private func publishCameraMode(_ mode: String) {
        DispatchQueue.main.async { self.cameraMode = mode }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let (p, lightStrings, ornaments) = paramsLock.withLock { (sharedParams, sharedLights, sharedOrnaments) }
        lastPixelBuffer = pixelBuffer

        let now = CACurrentMediaTime()
        let dt = lastFrameTime == 0 ? 1.0 / 30.0 : min(max(now - lastFrameTime, 1.0 / 120.0), 0.1)
        lastFrameTime = now

        // Master switch: fade effects over half a second; when fully off, pass the camera straight
        // through and skip all the work (the snow and decorations stay as they were).
        let target: Float = p.effectsOn ? 1 : 0
        let fadeStep = Float(dt) / 0.5
        effectsMix = effectsMix < target ? min(target, effectsMix + fadeStep) : max(target, effectsMix - fadeStep)
        if effectsMix <= 0 {
            if let out = renderer.passthrough(camera: renderer.aspectFill(CIImage(cvPixelBuffer: pixelBuffer))),
               let frame = makeSampleBuffer(out) {
                deliver(frame, now: now)
            }
            return
        }

        var marks: [CFTimeInterval] = [CACurrentMediaTime()]
        // 1. Where is the person? Vision runs on its own queue (it's the slowest step) and we use
        //    its most recent result, so it never holds up the frame rate.
        let source = CIImage(cvPixelBuffer: pixelBuffer)
        startVision(on: pixelBuffer, sourceExtent: source.extent, trackHands: p.cornerDrifts)
        let (maskBuffer, latestHands) = visionLock.withLock { (latestMask, latestHands) }
        marks.append(CACurrentMediaTime())

        // 2. Normalise camera + mask to 1280×720.
        let camera = renderer.aspectFill(source)
        let mask: CIImage
        if let maskBuffer {
            let m = CIImage(cvPixelBuffer: maskBuffer)
            let scaled = m.transformed(by: CGAffineTransform(scaleX: source.extent.width / m.extent.width,
                                                             y: source.extent.height / m.extent.height))
            mask = renderer.aspectFill(scaled)
        } else {
            mask = CIImage(color: .black).cropped(to: renderer.bounds)
        }

        // 3. Learn the room, step the snow.
        renderer.sampleScene(camera: camera, mask: mask)
        marks.append(CACurrentMediaTime())
        sim.updateScene(lum: renderer.lumBytes, mask: renderer.maskBytes, sensitivity: p.sensitivity)
        sim.step(params: p, dt: Float(dt))
        let hands = p.cornerDrifts ? latestHands : []
        if p.cornerDrifts { drifts.step(params: p, hands: hands, dt: Float(dt)) }
        lightsTime += Float(dt)
        sleigh.step(params: p, dt: Float(dt))
        marks.append(CACurrentMediaTime())

        // 4. Composite and ship.
        guard let out = renderer.compose(camera: camera, mask: mask, sim: sim, drifts: drifts,
                                         lightStrings: lightStrings, ornaments: ornaments, sleigh: sleigh, time: lightsTime, mix: effectsMix, hands: hands, params: p),
              let frame = makeSampleBuffer(out) else { return }
        marks.append(CACurrentMediaTime())
        for k in 0..<4 { stageTimes[k] += marks[k + 1] - marks[k] }
        stageFrames += 1
        if stageFrames == 300 {
            let ms = stageTimes.map { String(format: "%.1f", $0 / 300 * 1000) }
            let interval = String(format: "%.1f", (now - lastTimingLog) / 300 * 1000)
            let visionMs = String(format: "%.1f", visionLock.withLock { lastVisionDuration } * 1000)
            perfLog.notice("timing ms visionAsync=\(visionMs, privacy: .public) wait=\(ms[0], privacy: .public) sample=\(ms[1], privacy: .public) sim=\(ms[2], privacy: .public) compose=\(ms[3], privacy: .public) frameInterval=\(interval, privacy: .public)")
            stageTimes = [0, 0, 0, 0]; stageFrames = 0; lastTimingLog = now
        }
        deliver(frame, now: now)
    }

    /// Send a finished frame to the virtual camera and the preview.
    private func deliver(_ frame: CMSampleBuffer, now: CFTimeInterval) {
        sink.send(frame)

        let videoRenderer = displayLayer.sampleBufferRenderer
        if videoRenderer.status == .failed { videoRenderer.flush() }
        videoRenderer.enqueue(frame)

        fpsFrames += 1
        if now - fpsWindowStart >= 1 {
            let value = Double(fpsFrames) / (now - fpsWindowStart)
            fpsFrames = 0
            fpsWindowStart = now
            DispatchQueue.main.async { self.fps = value }
        }
    }

    private func startVision(on pixelBuffer: CVPixelBuffer, sourceExtent: CGRect, trackHands: Bool) {
        let busy = visionLock.withLock { () -> Bool in
            if visionBusy { return true }
            visionBusy = true
            return false
        }
        guard !busy else { return }
        visionQueue.async {
            let start = CACurrentMediaTime()
            self.visionPass += 1
            // Hands move less critically than your outline: track them every other pass.
            let doHands = trackHands && self.visionPass % 2 == 0
            let requests: [VNRequest] = doHands ? [self.segmentation, self.handPose] : [self.segmentation]
            try? self.sequenceHandler.perform(requests, on: pixelBuffer)
            let mask = self.segmentation.results?.first?.pixelBuffer
            let hands = doHands ? self.handCircles(sourceExtent: sourceExtent) : nil
            let duration = CACurrentMediaTime() - start
            self.visionLock.withLock {
                if let mask { self.latestMask = mask }
                if let hands { self.latestHands = hands } else if !trackHands { self.latestHands = [] }
                self.lastVisionDuration = duration
                self.visionBusy = false
            }
        }
    }

    /// Every confidently-detected hand joint as a circle in output pixels.
    private func handCircles(sourceExtent: CGRect) -> [HandCircle] {
        guard let observations = handPose.results else { return [] }
        let transform = renderer.fillTransform(for: sourceExtent)
        var circles: [HandCircle] = []
        for observation in observations {
            guard let joints = try? observation.recognizedPoints(.all) else { continue }
            let points = joints.values.filter { $0.confidence > 0.3 }.map {
                CGPoint(x: $0.location.x * sourceExtent.width, y: $0.location.y * sourceExtent.height).applying(transform)
            }
            guard points.count >= 4 else { continue }
            let xs = points.map(\.x), ys = points.map(\.y)
            let span = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
            let radius = min(max(span * 0.22, 16), 70)
            circles += points.map { HandCircle(center: $0, radius: radius) }
        }
        return circles
    }

    private func makeSampleBuffer(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                     formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                 formatDescription: format, sampleTiming: &timing,
                                                 sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sampleBuffer
    }
}
