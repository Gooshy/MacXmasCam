import AVFoundation
import SwiftUI

@main
struct XmasCamApp: App {
    @StateObject private var pipeline = CameraPipeline()
    @StateObject private var installer = ExtensionInstaller()

    var body: some Scene {
        Window("XmasCam", id: "main") {
            ContentView()
                .environmentObject(pipeline)
                .environmentObject(installer)
                .onAppear { pipeline.start() }
        }
        .defaultSize(width: 1240, height: 700)
    }
}

struct ContentView: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @EnvironmentObject var installer: ExtensionInstaller
    @State private var tab = 0

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                Color.black
                ZStack {
                    PreviewView(layer: pipeline.displayLayer, mirrored: pipeline.params.mirrorPreview)
                    EditOverlay()
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if pipeline.cameraDenied {
                    Text("Camera access denied. Enable it in System Settings → Privacy & Security → Camera.")
                        .foregroundStyle(.white).padding()
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Label(String(format: "%.0f fps", pipeline.fps), systemImage: "speedometer")
                        Label(pipeline.virtualCameraConnected ? "Sending to XmasCam" : "Virtual camera not connected",
                              systemImage: pipeline.virtualCameraConnected ? "video.fill" : "video.slash")
                    }
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    if pipeline.editMode != .none {
                        Text(editHint)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.yellow.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                            .foregroundStyle(.black)
                    }
                }
                .padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    Text("Snow").tag(0)
                    Text("Decorations").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(10)
                if tab == 0 { SnowSettings() } else { DecorationSettings() }
            }
            .frame(width: 340)
        }
    }

    private var editHint: String {
        switch pipeline.editMode {
        case .none: ""
        case .outline: "Click an object (picture, guitar…) to put lights round it"
        case .draped: "Click along the edge. Click the first point again to close the loop"
        case .wrapped: "Click along the guitar neck (or whatever) from one end to the other"
        case .ornaments: "Click to hang an ornament"
        }
    }
}

// MARK: - Snow tab

struct SnowSettings: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @EnvironmentObject var installer: ExtensionInstaller

    var body: some View {
        Form {
            Section("Camera") {
                Picker("Source", selection: $pipeline.selectedCameraID) {
                    ForEach(pipeline.cameras, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                }
                Toggle("Mirror preview", isOn: $pipeline.params.mirrorPreview)
            }
            Section("Snowfall") {
                ParamSlider(title: "Intensity", value: $pipeline.params.intensity)
                ParamSlider(title: "Wind", value: $pipeline.params.wind, range: -1...1)
                ParamSlider(title: "Flake size", value: $pipeline.params.flakeSize)
            }
            Section("Piling up") {
                ParamSlider(title: "Accumulation", value: $pipeline.params.accumulation)
                ParamSlider(title: "Stickiness", value: $pipeline.params.stickiness)
                ParamSlider(title: "Melt", value: $pipeline.params.melt)
                ParamSlider(title: "Surface sensitivity", value: $pipeline.params.sensitivity)
                Toggle("Snow settles on me", isOn: $pipeline.params.snowOnPerson)
                Toggle("Show detected surfaces & hands", isOn: $pipeline.params.showSurfaces)
            }
            Section {
                Toggle("Corner snow drifts", isOn: $pipeline.params.cornerDrifts)
                ParamSlider(title: "Drift size", value: $pipeline.params.driftSize)
                    .disabled(!pipeline.params.cornerDrifts)
            } header: {
                Text("Corner drifts")
            } footer: {
                Text("Push them out of the way with your hands.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Fast-forward 1 min") { pipeline.fastForward(seconds: 60) }
                    Button("Clear snow") { pipeline.resetSnow() }
                }
                Button("Re-learn room") { pipeline.relearnRoom() }
                    .help("Use after moving the camera. Step out of shot for a few seconds for best results.")
            }
            Section("Virtual camera") {
                HStack {
                    Button("Install") { installer.install() }
                    Button("Uninstall") { installer.uninstall() }
                }
                .disabled(installer.busy)
                if !installer.status.isEmpty {
                    Text(installer.status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Decorations tab

struct DecorationSettings: View {
    @EnvironmentObject var pipeline: CameraPipeline

    var body: some View {
        Form {
            Section {
                Toggle("Show decorations", isOn: $pipeline.params.lightsOn)
                Picker("Pattern", selection: $pipeline.params.lightPattern) {
                    ForEach(LightPattern.allCases) { Text($0.label).tag($0) }
                }
                Picker("Colours", selection: $pipeline.params.lightColors) {
                    ForEach(LightColors.allCases) { Text($0.label).tag($0) }
                }
                ParamSlider(title: "Brightness", value: $pipeline.params.lightBrightness)
            } header: {
                Text("Christmas lights")
            }

            if pipeline.editMode == .none {
                Section("Add") {
                    Button { pipeline.beginEditing(.outline) } label: {
                        Label("Lights round an object…", systemImage: "wand.and.rays")
                    }
                    Button { pipeline.beginEditing(.draped) } label: {
                        Label("Lights along an edge…", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    }
                    Button { pipeline.beginEditing(.wrapped) } label: {
                        Label("Lights wrapped round something…", systemImage: "tornado")
                    }
                    Button { pipeline.beginEditing(.ornaments) } label: {
                        Label("Hang ornaments…", systemImage: "circle.circle")
                    }
                }
            } else {
                Section("Placing") {
                    if !pipeline.editStatus.isEmpty {
                        Text(pipeline.editStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    if pipeline.editMode == .wrapped || pipeline.editMode == .draped {
                        Text("\(pipeline.draftLight?.points.count ?? 0) points").font(.caption).foregroundStyle(.secondary)
                    }
                    if pipeline.editMode == .wrapped, pipeline.draftLight != nil {
                        ParamSlider(title: "Wrap thickness", value: wrapWidth, range: 0.004...0.06)
                    }
                    if pipeline.editMode == .ornaments {
                        Picker("Colour", selection: $pipeline.ornamentColor) {
                            Text("Random").tag(OrnamentColor?.none)
                            ForEach(OrnamentColor.allCases) { Text($0.label).tag(OrnamentColor?.some($0)) }
                        }
                        ParamSlider(title: "Size", value: $pipeline.ornamentSize, range: 0.008...0.04)
                    }
                    HStack {
                        Button("Done") { pipeline.endEditing() }.keyboardShortcut(.defaultAction)
                        if pipeline.editMode == .draped || pipeline.editMode == .wrapped {
                            Button("Undo point") { pipeline.undoDraftPoint() }
                        }
                        Button("Cancel") { pipeline.cancelEditing() }.keyboardShortcut(.cancelAction)
                    }
                }
            }

            Section("On the wall") {
                if pipeline.lightStrings.isEmpty && pipeline.ornaments.isEmpty {
                    Text("Nothing yet").foregroundStyle(.secondary)
                }
                ForEach(Array(pipeline.lightStrings.enumerated()), id: \.element.id) { i, string in
                    HStack {
                        Label(name(for: string, number: i + 1), systemImage: "lightbulb.fill")
                        Spacer()
                        Button { pipeline.removeLights(string.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
                ForEach(Array(pipeline.ornaments.enumerated()), id: \.element.id) { i, ornament in
                    HStack {
                        Label("\(ornament.color.label) ornament", systemImage: "circle.fill")
                            .foregroundStyle(Color(red: ornament.color.rgb.0, green: ornament.color.rgb.1, blue: ornament.color.rgb.2))
                        Spacer()
                        Button { pipeline.removeOrnament(ornament.id) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
                if !pipeline.lightStrings.isEmpty || !pipeline.ornaments.isEmpty {
                    Button("Remove everything", role: .destructive) { pipeline.removeAllDecorations() }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var wrapWidth: Binding<Float> {
        Binding(get: { pipeline.draftLight?.wrapWidth ?? 0.016 },
                set: { pipeline.draftLight?.wrapWidth = $0 })
    }

    private func name(for string: LightString, number: Int) -> String {
        switch string.kind {
        case .outline: "Lights round object \(number)"
        case .draped: string.closed ? "Lights loop \(number)" : "Lights along edge \(number)"
        case .wrapped: "Wrapped lights \(number)"
        }
    }
}

// MARK: - Preview click handling

/// Transparent layer over the preview that turns clicks into decoration placement.
struct EditOverlay: View {
    @EnvironmentObject var pipeline: CameraPipeline

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                guard let draft = pipeline.draftLight else { return }
                for (i, p) in draft.points.enumerated() {
                    let c = CGPoint(x: p.x * size.width, y: p.y * size.height)
                    let r: CGFloat = i == 0 ? 6 : 4
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                               with: .color(.yellow), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { value in
                pipeline.handleTap(CGPoint(x: value.location.x / geo.size.width,
                                           y: value.location.y / geo.size.height))
            })
        }
        // Mirror together with the preview so clicks land where you see things.
        .scaleEffect(x: pipeline.params.mirrorPreview ? -1 : 1, y: 1)
        .allowsHitTesting(pipeline.editMode != .none)
        .onHover { inside in
            if pipeline.editMode != .none { inside ? NSCursor.crosshair.push() : NSCursor.pop() }
        }
    }
}

// MARK: - Shared views

struct ParamSlider: View {
    let title: String
    @Binding var value: Float
    var range: ClosedRange<Float> = 0...1

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
        }
    }
}

struct PreviewView: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    let mirrored: Bool

    func makeNSView(context: Context) -> PreviewNSView {
        let view = PreviewNSView()
        view.attach(layer)
        return view
    }

    func updateNSView(_ view: PreviewNSView, context: Context) {
        view.mirrored = mirrored
    }
}

final class PreviewNSView: NSView {
    private var displayLayer: AVSampleBufferDisplayLayer?
    var mirrored = false { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach(_ layer: AVSampleBufferDisplayLayer) {
        displayLayer = layer
        self.layer?.addSublayer(layer)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let displayLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.bounds = bounds
        displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        displayLayer.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        CATransaction.commit()
    }
}
