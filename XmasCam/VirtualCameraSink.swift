import CoreMedia
import CoreMediaIO
import Foundation
import QuartzCore
import os

private let log = Logger(subsystem: "XmasCam", category: "sink")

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
    private var lastDrained: CFTimeInterval = 0

    private var lastMissingLog: CFTimeInterval = 0
    /// Set from CoreMediaIO's notification thread when the device list changes.
    private let devicesChanged = OSAllocatedUnfairLock(initialState: false)

    init(deviceName: String = "XmasCam") {
        self.deviceName = deviceName
        // Let CoreMediaIO deliver notifications on its own thread (otherwise this process's view of
        // devices can go stale, e.g. after the extension is updated), and watch for device changes.
        var runLoopAddress = address(0x726E_6C70) // kCMIOHardwarePropertyRunLoop ('rnlp'), not exposed to Swift
        var noRunLoop: OpaquePointer? = nil      // a NULL CFRunLoopRef
        CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &runLoopAddress, 0, nil,
                                  UInt32(MemoryLayout<OpaquePointer?>.size), &noRunLoop)
        var devicesAddress = address(kCMIOHardwarePropertyDevices)
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &devicesAddress, nil) { [devicesChanged] _, _ in
            devicesChanged.withLock { $0 = true }
        }
    }

    func send(_ sampleBuffer: CMSampleBuffer) {
        let now = CACurrentMediaTime()
        let changed = devicesChanged.withLock { flag -> Bool in defer { flag = false }; return flag }
        if changed {
            log.notice("camera devices changed; reconnecting")
            disconnect()
            lastCheck = 0
        }
        if now - lastCheck > 2 {
            lastCheck = now
            // If the extension was replaced or restarted, our sink stream silently stops running
            // (the device can even keep the same ID). Reconnect whenever that happens.
            if isConnected && (!devices().contains(deviceID)
                               || uint32(of: deviceID, selector: kCMIODevicePropertyDeviceIsRunningSomewhere) != 1) {
                log.notice("virtual camera stream stopped; reconnecting")
                disconnect()
            }
            if !isConnected { connect() }
        }
        guard isConnected, let queue else { return }
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else {
            // Nobody has taken a frame for 2 s: the extension was restarted or replaced. Reconnect.
            if now - lastDrained > 2 {
                log.notice("sink stalled; reconnecting")
                disconnect()
                lastCheck = 0
            }
            return
        }
        lastDrained = now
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
        let all = devices()
        if !all.contains(where: { name(of: $0) == deviceName }), CACurrentMediaTime() - lastMissingLog > 30 {
            lastMissingLog = CACurrentMediaTime()
            log.notice("no \(self.deviceName, privacy: .public) device among \(all.count, privacy: .public) cameras yet")
        }
        for device in all where name(of: device) == deviceName {
            let streams = objectIDs(of: device, selector: kCMIODevicePropertyStreams)
            // Find our sink by name ("XmasCam.Video.Sink"); direction values aren't reliable across
            // macOS versions (camera-extension sinks report 0 here, sources 1).
            guard let sink = streams.first(where: { (name(of: $0) ?? "").hasSuffix(".Sink") })
                    ?? (streams.count > 1 ? streams[1] : nil) else { continue }

            var queueRef: Unmanaged<CMSimpleQueue>?
            let queueStatus = CMIOStreamCopyBufferQueue(sink, { _, _, _ in }, nil, &queueRef)
            guard queueStatus == noErr, let q = queueRef?.takeRetainedValue() else {
                log.error("copy buffer queue failed: \(queueStatus, privacy: .public)")
                continue
            }
            let startStatus = CMIODeviceStartStream(device, sink)
            guard startStatus == noErr else {
                log.error("start stream failed: \(startStatus, privacy: .public)")
                continue
            }
            log.notice("connected to device \(device, privacy: .public) sink \(sink, privacy: .public)")

            deviceID = device
            streamID = sink
            queue = q
            lastDrained = CACurrentMediaTime()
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
