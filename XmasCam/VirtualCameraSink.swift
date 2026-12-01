import CoreMedia
import CoreMediaIO
import Foundation
import QuartzCore

/// Pushes frames into the XmasCam camera extension's sink stream via CoreMediaIO.
/// Only ever called from the video queue.
final class VirtualCameraSink {
    let deviceName: String
    private(set) var isConnected = false {
        didSet { if oldValue != isConnected { onConnectionChange?(isConnected) } }
    }
    var onConnectionChange: ((Bool) -> Void)?

    private var deviceID: CMIOObjectID = 0
    private var streamID: CMIOStreamID = 0
    private var queue: CMSimpleQueue?
    private var lastCheck: CFTimeInterval = 0

    init(deviceName: String = "XmasCam") {
        self.deviceName = deviceName
    }

    func send(_ sampleBuffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        if now - lastCheck > 2 {
            lastCheck = now
            if isConnected && !devices().contains(deviceID) { disconnect() }
            if !isConnected { connect() }
        }
        guard isConnected, let queue else { return }
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return }
        let element = Unmanaged.passRetained(sampleBuffer).toOpaque()
        if CMSimpleQueueEnqueue(queue, element: element) != noErr {
            Unmanaged<CMSampleBuffer>.fromOpaque(element).release()
        }
    }

    func disconnect() {
        if isConnected { CMIODeviceStopStream(deviceID, streamID) }
        queue = nil
        isConnected = false
    }

    private func connect() {
        for device in devices() where name(of: device) == deviceName {
            let streams = objectIDs(of: device, selector: kCMIODevicePropertyStreams)
            // Find our sink by name ("XmasCam.Video.Sink"); direction values aren't reliable across
            // macOS versions (camera-extension sinks report 0 here, sources 1).
            guard let sink = streams.first(where: { (name(of: $0) ?? "").hasSuffix(".Sink") })
                    ?? (streams.count > 1 ? streams[1] : nil) else { continue }

            var queueRef: Unmanaged<CMSimpleQueue>?
            guard CMIOStreamCopyBufferQueue(sink, { _, _, _ in }, nil, &queueRef) == noErr,
                  let q = queueRef?.takeRetainedValue() else { continue }
            guard CMIODeviceStartStream(device, sink) == noErr else { continue }

            deviceID = device
            streamID = sink
            queue = q
            isConnected = true
            return
        }
    }

    // MARK: CoreMediaIO helpers

    private func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private func devices() -> [CMIOObjectID] {
        objectIDs(of: CMIOObjectID(kCMIOObjectSystemObject), selector: kCMIOHardwarePropertyDevices)
    }

    private func objectIDs(of object: CMIOObjectID, selector: Int) -> [CMIOObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &ids) == noErr else { return [] }
        return ids
    }

    private func name(of object: CMIOObjectID) -> String? {
        var addr = address(kCMIOObjectPropertyName)
        var cfName: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &cfName) == noErr else { return nil }
        return cfName?.takeRetainedValue() as String?
    }

    private func uint32(of object: CMIOObjectID, selector: Int) -> UInt32? {
        var addr = address(selector)
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr
        else { return nil }
        return value
    }
}
