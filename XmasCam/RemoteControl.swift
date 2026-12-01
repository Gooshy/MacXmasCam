import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Ways to control XmasCam without touching its window, for a Stream Deck, scripts or keyboard:
///
/// * Global hotkeys (work while other apps are in front):
///     ⌃⌥⌘E  toggle all effects
///     ⌃⌥⌘F  fly Santa's sleigh now
/// * URLs: `xmascam://toggle`, `xmascam://on`, `xmascam://off`, `xmascam://fly`
///   (`open -g xmascam://toggle` from a script keeps XmasCam in the background)
/// * The ❄︎ menu bar item.
enum RemoteCommand: String {
    case toggle, on, off, fly

    func perform(on pipeline: CameraPipeline) {
        switch self {
        case .toggle: pipeline.params.effectsOn.toggle()
        case .on: pipeline.params.effectsOn = true
        case .off: pipeline.params.effectsOn = false
        case .fly: pipeline.flySleighNow()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let pipeline = CameraPipeline()
    let installer = ExtensionInstaller()
    private var hotKeys: GlobalHotKeys?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Handle xmascam:// URLs ourselves so they never open extra windows.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        pipeline.start()
        let modifiers = UInt32(cmdKey | optionKey | controlKey)
        hotKeys = GlobalHotKeys([
            (UInt32(kVK_ANSI_E), modifiers, { [weak self] in self.map { RemoteCommand.toggle.perform(on: $0.pipeline) } }),
            (UInt32(kVK_ANSI_F), modifiers, { [weak self] in self.map { RemoteCommand.fly.perform(on: $0.pipeline) } }),
        ])
    }

    /// Keep running (and sending snow to the virtual camera) when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc private func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: string), url.scheme == "xmascam" else { return }
        let name = (url.host ?? url.path).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        RemoteCommand(rawValue: name)?.perform(on: pipeline)
    }
}

/// System-wide hotkeys via Carbon's RegisterEventHotKey (no Accessibility permission needed).
final class GlobalHotKeys {
    private var refs: [EventHotKeyRef?] = []
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?

    init(_ bindings: [(keyCode: UInt32, modifiers: UInt32, action: () -> Void)]) {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard let userData else { return noErr }
            let me = Unmanaged<GlobalHotKeys>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { me.actions[id.id]?() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)

        for (index, binding) in bindings.enumerated() {
            let id = UInt32(index + 1)
            var ref: EventHotKeyRef?
            RegisterEventHotKey(binding.keyCode, binding.modifiers, EventHotKeyID(signature: OSType(0x5843_4D53), id: id),
                                GetApplicationEventTarget(), 0, &ref)
            refs.append(ref)
            actions[id] = binding.action
        }
    }

    deinit {
        refs.compactMap { $0 }.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// MARK: - Menu bar

struct MenuBarIcon: View {
    @ObservedObject var pipeline: CameraPipeline
    var body: some View {
        Image(systemName: pipeline.params.effectsOn ? "snowflake" : "snowflake.slash")
    }
}

struct MenuBarContent: View {
    @ObservedObject var pipeline: CameraPipeline
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Toggle("Effects", isOn: $pipeline.params.effectsOn)
            .keyboardShortcut("e", modifiers: [.command, .option, .control])
        Button("Fly the sleigh now") { pipeline.flySleighNow() }
            .keyboardShortcut("f", modifiers: [.command, .option, .control])
        Divider()
        Text(pipeline.virtualCameraConnected ? "Virtual camera: live" : "Virtual camera: not connected")
        Divider()
        Button("Open XmasCam…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit XmasCam") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
