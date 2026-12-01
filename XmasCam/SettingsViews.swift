import SwiftUI

// MARK: - Theme

extension Color {
    static let ice = Color(red: 0.36, green: 0.68, blue: 1.0)
    static let festive = Color(red: 0.88, green: 0.2, blue: 0.22)
    static let pine = Color(red: 0.16, green: 0.62, blue: 0.38)
    static let gold = Color(red: 0.96, green: 0.72, blue: 0.2)
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let cardBorder = Color(nsColor: .separatorColor)
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case snow, decorations, setup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .snow: "Snow"
        case .decorations: "Decorations"
        case .setup: "Setup"
        }
    }
    var icon: String {
        switch self {
        case .snow: "snowflake"
        case .decorations: "sparkles"
        case .setup: "video"
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @Binding var tab: SidebarTab

    var body: some View {
        VStack(spacing: 0) {
            EffectsSwitch()
                .padding([.horizontal, .top], 14)
            StatusBanner(tab: $tab)
                .padding([.horizontal, .top], 10)
            TabBar(selection: $tab)
                .padding(14)
            Divider()
            ScrollView {
                VStack(spacing: 12) {
                    switch tab {
                    case .snow: SnowTab()
                    case .decorations: DecorationsTab()
                    case .setup: SetupTab()
                    }
                }
                .padding(14)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct StatusBanner: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @Binding var tab: SidebarTab

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(pipeline.virtualCameraConnected ? Color.green : Color.orange)
                .frame(width: 10, height: 10)
                .shadow(color: pipeline.virtualCameraConnected ? .green : .orange, radius: 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(pipeline.virtualCameraConnected ? "Live as “XmasCam”" : "Virtual camera not connected")
                    .font(.subheadline.weight(.semibold))
                Text(pipeline.virtualCameraConnected
                     ? "Pick XmasCam as the camera in your meeting app"
                     : "Set it up once and it works in every app")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !pipeline.virtualCameraConnected && tab != .setup {
                Button("Set up") { tab = .setup }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardBorder.opacity(0.6)))
    }
}

struct TabBar: View {
    @Binding var selection: SidebarTab
    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SidebarTab.allCases) { tab in
                Button {
                    withAnimation(.snappy(duration: 0.25)) { selection = tab }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon).font(.system(size: 15, weight: .medium))
                        Text(tab.title).font(.caption.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .foregroundStyle(selection == tab ? Color.primary : Color.secondary)
                    .background {
                        if selection == tab {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.cardBackground)
                                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "tab", in: highlight)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
    }
}

// MARK: - Building blocks

struct Card<Content: View>: View {
    let title: String
    let icon: String
    var tint: Color = .ice
    var isOn: Binding<Bool>? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24, height: 24)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
                Text(title).font(.headline)
                Spacer()
                if let isOn {
                    Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
            if isOn?.wrappedValue ?? true {
                content
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardBorder.opacity(0.6)))
        .animation(.easeInOut(duration: 0.2), value: isOn?.wrappedValue)
    }
}

/// A slider with labelled ends and a plain-English readout instead of a number.
struct NiceSlider: View {
    let title: String
    @Binding var value: Float
    var range: ClosedRange<Float> = 0...1
    var low: String
    var high: String
    var describe: (Float) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(describe(value))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            HStack(spacing: 8) {
                end(low)
                Slider(value: $value, in: range).controlSize(.small)
                end(high)
            }
        }
    }

    /// Ends starting with "sf:" are SF Symbols, everything else is text.
    @ViewBuilder private func end(_ s: String) -> some View {
        if s.hasPrefix("sf:") {
            Image(systemName: String(s.dropFirst(3))).font(.caption).foregroundStyle(.secondary).frame(minWidth: 16)
        } else {
            Text(s).font(.caption2).foregroundStyle(.secondary)
        }
    }

    static func levels(_ names: [String], in range: ClosedRange<Float> = 0...1) -> (Float) -> String {
        { v in
            let t = (v - range.lowerBound) / (range.upperBound - range.lowerBound)
            return names[min(names.count - 1, max(0, Int(t * Float(names.count))))]
        }
    }
}

struct Hint: View {
    let text: String
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Snow tab

struct SnowPreset: Identifiable {
    let name: String
    let icon: String
    let intensity: Float, flakeSize: Float, wind: Float, accumulation: Float
    var id: String { name }

    static let all = [
        SnowPreset(name: "Flurry", icon: "snowflake", intensity: 0.28, flakeSize: 0.4, wind: 0.05, accumulation: 0.2),
        SnowPreset(name: "Steady", icon: "cloud.snow", intensity: 0.5, flakeSize: 0.5, wind: 0, accumulation: 0.35),
        SnowPreset(name: "Heavy", icon: "cloud.snow.fill", intensity: 0.8, flakeSize: 0.62, wind: 0.1, accumulation: 0.55),
        SnowPreset(name: "Blizzard", icon: "wind.snow", intensity: 1, flakeSize: 0.42, wind: 0.75, accumulation: 0.5),
    ]

    func matches(_ p: SnowParams) -> Bool {
        abs(p.intensity - intensity) < 0.02 && abs(p.wind - wind) < 0.02 && abs(p.flakeSize - flakeSize) < 0.02
    }

    func apply(to p: inout SnowParams) {
        p.intensity = intensity; p.flakeSize = flakeSize; p.wind = wind; p.accumulation = accumulation
    }
}

struct SnowTab: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @State private var showFineTune = false

    var body: some View {
        Card(title: "Weather", icon: "cloud.snow.fill") {
            HStack(spacing: 6) {
                ForEach(SnowPreset.all) { preset in
                    let selected = preset.matches(pipeline.params)
                    Button {
                        withAnimation { preset.apply(to: &pipeline.params) }
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: preset.icon).font(.system(size: 17))
                            Text(preset.name).font(.caption2.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.ice : Color.primary.opacity(0.05)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            NiceSlider(title: "Amount", value: $pipeline.params.intensity, low: "sf:snowflake", high: "sf:cloud.snow.fill",
                       describe: NiceSlider.levels(["None", "Light", "Moderate", "Heavy", "Blizzard"]))
            NiceSlider(title: "Flake size", value: $pipeline.params.flakeSize, low: "sf:circle.fill", high: "sf:circle.circle.fill",
                       describe: NiceSlider.levels(["Tiny", "Small", "Normal", "Large", "Huge"]))
            NiceSlider(title: "Wind", value: $pipeline.params.wind, range: -1...1, low: "sf:arrow.left", high: "sf:arrow.right") { w in
                let strength = abs(w) < 0.08 ? "Calm" : abs(w) < 0.4 ? "Breeze" : abs(w) < 0.75 ? "Windy" : "Gale"
                return strength == "Calm" ? strength : strength + (w < 0 ? " ←" : " →")
            }
        }

        Card(title: "Settling snow", icon: "mountain.2.fill") {
            NiceSlider(title: "Build-up speed", value: $pipeline.params.accumulation, low: "Slow", high: "Fast",
                       describe: NiceSlider.levels(["Very slow", "Slow", "Medium", "Fast", "Very fast"]))
            NiceSlider(title: "Pile shape", value: $pipeline.params.stickiness, low: "Powdery", high: "Sticky",
                       describe: NiceSlider.levels(["Slides off", "Soft", "Drifts", "Clumpy", "Tall"]))
            NiceSlider(title: "Melting", value: $pipeline.params.melt, low: "Never", high: "Fast",
                       describe: NiceSlider.levels(["Off", "Slow", "Medium", "Fast"]))
            HStack {
                Button { pipeline.fastForward(seconds: 60) } label: {
                    Label("Snow for a minute", systemImage: "forward.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.ice)
                Button { pipeline.resetSnow() } label: {
                    Label("Clear", systemImage: "trash").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.regular)
            Hint(text: "“Snow for a minute” settles drifts straight away, handy just before a call.")
        }

        Card(title: "Corner drifts", icon: "hand.raised.fill", isOn: $pipeline.params.cornerDrifts) {
            NiceSlider(title: "Size", value: $pipeline.params.driftSize, low: "sf:minus", high: "sf:plus",
                       describe: NiceSlider.levels(["Small", "Medium", "Large", "Deep"]))
            Hint(text: "Banks build up in the bottom corners as it snows. Push them aside with your hands.")
        }

        Card(title: "Fine-tune", icon: "slider.horizontal.3", tint: .secondary) {
            DisclosureGroup(isExpanded: $showFineTune) {
                VStack(alignment: .leading, spacing: 14) {
                    NiceSlider(title: "Surface detection", value: $pipeline.params.sensitivity, low: "Fewer", high: "More",
                               describe: NiceSlider.levels(["Strict", "Balanced", "Eager"]))
                    Toggle("Highlight detected surfaces & hands", isOn: $pipeline.params.showSurfaces)
                    Toggle("Let snow land on me", isOn: $pipeline.params.snowOnPerson)
                    Button { pipeline.relearnRoom() } label: {
                        Label("Re-learn the room", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Hint(text: "After moving the camera, re-learn the room and step out of shot for a few seconds.")
                }
                .padding(.top, 10)
            } label: {
                Text(showFineTune ? "Surface detection and extras" : "Surface detection, debug view and more…")
                    .font(.callout).foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { showFineTune.toggle() } }
            }
        }
    }
}

// MARK: - Decorations tab

extension LightPattern {
    var icon: String {
        switch self {
        case .show: "sparkles"
        case .twinkle: "sparkle"
        case .flash: "bolt.fill"
        case .chase: "arrow.right.circle.fill"
        case .steady: "lightbulb.fill"
        }
    }
    var shortLabel: String { self == .show ? "Show" : label }
}

extension LightColors {
    var swatches: [Color] { palette.map { Color(red: $0.0, green: $0.1, blue: $0.2) } }
    var shortLabel: String {
        switch self {
        case .classic: "Classic"
        case .warmWhite: "Warm"
        case .candyCane: "Candy"
        case .icy: "Icy"
        }
    }
}

extension OrnamentColor {
    var swiftUIColor: Color { Color(red: rgb.0, green: rgb.1, blue: rgb.2) }
}

struct DecorationsTab: View {
    @EnvironmentObject var pipeline: CameraPipeline

    var body: some View {
        Card(title: "Lights & ornaments", icon: "sparkles", tint: .gold, isOn: $pipeline.params.lightsOn) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Pattern").font(.callout)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 6) {
                    ForEach(LightPattern.allCases) { pattern in
                        Chip(icon: pattern.icon, label: pattern.shortLabel, selected: pipeline.params.lightPattern == pattern,
                             tint: .gold) { pipeline.params.lightPattern = pattern }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Colours").font(.callout)
                HStack(spacing: 6) {
                    ForEach(LightColors.allCases) { colors in
                        let selected = pipeline.params.lightColors == colors
                        Button { pipeline.params.lightColors = colors } label: {
                            VStack(spacing: 5) {
                                HStack(spacing: 3) {
                                    ForEach(Array(colors.swatches.enumerated()), id: \.offset) { _, c in
                                        Circle().fill(c).frame(width: 8, height: 8).shadow(color: c, radius: 2)
                                    }
                                }
                                .frame(height: 12)
                                Text(colors.shortLabel).font(.caption2.weight(.medium))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(selected ? 0.12 : 0.04)))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.gold : .clear, lineWidth: 1.5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            NiceSlider(title: "Brightness", value: $pipeline.params.lightBrightness, low: "sf:sun.min", high: "sf:sun.max.fill",
                       describe: NiceSlider.levels(["Dim", "Soft", "Bright", "Dazzling"]))
        }

        SleighCard()

        if pipeline.editMode == .none {
            Card(title: "Add to the scene", icon: "plus", tint: .pine) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ToolCard(icon: "wand.and.rays", title: "Around an object", detail: "Click it, we find the outline") {
                        pipeline.beginEditing(.outline)
                    }
                    ToolCard(icon: "rectangle.dashed", title: "Rectangle", detail: "Drag a box round a frame") {
                        pipeline.beginEditing(.rectangle)
                    }
                    ToolCard(icon: "point.3.connected.trianglepath.dotted", title: "Follow points", detail: "Click a path to drape along") {
                        pipeline.beginEditing(.draped)
                    }
                    ToolCard(icon: "tornado", title: "Wrap around", detail: "Spiral up a guitar neck") {
                        pipeline.beginEditing(.wrapped)
                    }
                    ToolCard(icon: "circle.circle.fill", title: "Ornaments", detail: "Click to hang baubles") {
                        pipeline.beginEditing(.ornaments)
                    }
                }
            }
        } else {
            EditPanel()
        }

        OnTheWall()
    }
}

struct Chip: View {
    let icon: String
    let label: String
    let selected: Bool
    var tint: Color = .ice
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 13))
                Text(label).font(.system(size: 9, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(selected ? Color.black : Color.primary)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? tint : Color.primary.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ToolCard: View {
    let icon: String
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.pine)
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(hovering ? 0.09 : 0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct EditPanel: View {
    @EnvironmentObject var pipeline: CameraPipeline

    private var info: (title: String, icon: String, steps: String) {
        switch pipeline.editMode {
        case .outline: ("Around an object", "wand.and.rays",
                        "Click a picture, guitar or lamp in the preview. Lights go round its outline. Click more objects, then Done.")
        case .rectangle: ("Rectangle", "rectangle.dashed",
                          "Drag a box in the preview. Lights run round its edge. Draw as many as you like.")
        case .draped: ("Follow points", "point.3.connected.trianglepath.dotted",
                       "Click points in the preview. The wire hangs between them. Click your first point again to close a loop.")
        case .wrapped: ("Wrap around", "tornado",
                        "Click from one end of the guitar neck to the other, then set the thickness to match.")
        case .ornaments: ("Ornaments", "circle.circle.fill", "Click in the preview to hang a bauble.")
        case .none: ("", "", "")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: info.icon)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                    .frame(width: 26, height: 26)
                    .background(Color.gold, in: RoundedRectangle(cornerRadius: 7))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Placing: \(info.title)").font(.headline)
                    Text("Click in the preview on the left").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(info.steps).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !pipeline.editStatus.isEmpty {
                Label(pipeline.editStatus, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            if pipeline.editMode == .draped || pipeline.editMode == .wrapped {
                Text("\(pipeline.draftLight?.points.count ?? 0) points placed").font(.caption).foregroundStyle(.secondary)
            }
            if pipeline.editMode == .wrapped, pipeline.draftLight != nil {
                NiceSlider(title: "Thickness", value: wrapWidth, range: 0.004...0.06, low: "Thin", high: "Thick",
                           describe: NiceSlider.levels(["Pencil", "Neck", "Pole", "Trunk"], in: 0.004...0.06))
            }
            if pipeline.editMode == .ornaments {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Colour").font(.callout)
                    HStack(spacing: 7) {
                        swatch(nil)
                        ForEach(OrnamentColor.allCases) { swatch($0) }
                    }
                }
                NiceSlider(title: "Size", value: $pipeline.ornamentSize, range: 0.008...0.04, low: "sf:circle.fill", high: "sf:circle.circle.fill",
                           describe: NiceSlider.levels(["Small", "Medium", "Large", "Giant"], in: 0.008...0.04))
            }
            HStack {
                Button { pipeline.endEditing() } label: { Text("Done").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(.pine)
                    .keyboardShortcut(.defaultAction)
                if pipeline.editMode == .draped || pipeline.editMode == .wrapped {
                    Button { pipeline.undoDraftPoint() } label: { Image(systemName: "arrow.uturn.backward") }
                        .help("Undo last point")
                        .keyboardShortcut("z", modifiers: .command)
                }
                Button("Cancel") { pipeline.cancelEditing() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gold.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.gold, lineWidth: 1.5))
    }

    private var wrapWidth: Binding<Float> {
        Binding(get: { pipeline.draftLight?.wrapWidth ?? 0.016 },
                set: { pipeline.draftLight?.wrapWidth = $0 })
    }

    private func swatch(_ color: OrnamentColor?) -> some View {
        let selected = pipeline.ornamentColor == color
        return Button { pipeline.ornamentColor = color } label: {
            Group {
                if let color {
                    Circle().fill(RadialGradient(colors: [.white, color.swiftUIColor, color.swiftUIColor.opacity(0.6)],
                                                 center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 14))
                } else {
                    Circle().fill(AngularGradient(colors: OrnamentColor.allCases.map(\.swiftUIColor), center: .center))
                        .overlay(Image(systemName: "shuffle").font(.system(size: 9, weight: .bold)).foregroundStyle(.white))
                }
            }
            .frame(width: 24, height: 24)
            .overlay(Circle().strokeBorder(selected ? Color.primary : .clear, lineWidth: 2).padding(-3))
        }
        .buttonStyle(.plain)
        .help(color?.label ?? "Random")
    }
}

struct OnTheWall: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @State private var confirmClear = false

    var count: Int { pipeline.lightStrings.count + pipeline.ornaments.count }

    var body: some View {
        Card(title: count == 0 ? "On the wall" : "On the wall · \(count)", icon: "list.bullet", tint: .festive) {
            if count == 0 {
                Hint(text: "Nothing yet. Add lights or ornaments above and they'll be listed here.")
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(pipeline.lightStrings.enumerated()), id: \.element.id) { i, string in
                        DecorationRow(icon: icon(for: string), tint: .gold, title: name(for: string, number: i + 1)) {
                            pipeline.removeLights(string.id)
                        }
                    }
                    ForEach(pipeline.ornaments) { ornament in
                        DecorationRow(icon: "circle.fill", tint: ornament.color.swiftUIColor,
                                      title: "\(ornament.color.label) ornament") {
                            pipeline.removeOrnament(ornament.id)
                        }
                    }
                }
                Button(role: .destructive) { confirmClear = true } label: {
                    Label("Remove everything", systemImage: "trash")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.festive)
                .confirmationDialog("Remove all lights and ornaments?", isPresented: $confirmClear) {
                    Button("Remove all", role: .destructive) { pipeline.removeAllDecorations() }
                }
            }
        }
    }

    private func icon(for string: LightString) -> String {
        switch string.kind {
        case .outline: string.points.count == 4 ? "rectangle.dashed" : "wand.and.rays"
        case .draped: "point.3.connected.trianglepath.dotted"
        case .wrapped: "tornado"
        }
    }

    private func name(for string: LightString, number: Int) -> String {
        switch string.kind {
        case .outline: string.points.count == 4 ? "Rectangle of lights" : "Lights round an object"
        case .draped: string.closed ? "Loop of lights" : "String of lights"
        case .wrapped: "Wrapped lights"
        }
    }
}

struct DecorationRow: View {
    let icon: String
    let tint: Color
    let title: String
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint).frame(width: 18)
            Text(title).font(.callout)
            Spacer()
            Button(action: onDelete) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0.35)
            .help("Remove")
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovering ? 0.06 : 0)))
        .onHover { hovering = $0 }
    }
}

// MARK: - Setup tab

struct SetupTab: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @EnvironmentObject var installer: ExtensionInstaller

    var body: some View {
        Card(title: "Virtual camera", icon: "video.fill", tint: pipeline.virtualCameraConnected ? .pine : .orange) {
            let installed = installer.state == .awaitingApproval || installer.state == .enabled
            VStack(alignment: .leading, spacing: 12) {
                Step(number: 1, title: "Install the XmasCam camera", done: installed) {
                    Button(installer.busy ? "Installing…" : "Install") { installer.install() }
                        .disabled(installer.busy)
                }
                Step(number: 2, title: "Allow it in System Settings", done: installer.state == .enabled,
                     active: installer.state == .awaitingApproval) {
                    Button("Open") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .disabled(!installed)
                }
                Step(number: 3, title: pipeline.virtualCameraConnected ? "Connected and sending snow" : "Connecting…",
                     done: pipeline.virtualCameraConnected, active: installer.state == .enabled) { EmptyView() }
            }
            if !installer.status.isEmpty {
                Label(installer.status, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if pipeline.virtualCameraConnected {
                Hint(text: "Choose “XmasCam” as the camera in Zoom, Meet, Teams or FaceTime. Keep this app running during calls (closing the window is fine).")
            } else {
                Hint(text: "This updates by itself. There's no need to restart anything after allowing it.")
            }
            if installed {
                Button("Uninstall virtual camera", role: .destructive) { installer.uninstall() }
                    .buttonStyle(.borderless).font(.caption).foregroundStyle(.secondary)
                    .disabled(installer.busy)
            }
        }

        Card(title: "Camera", icon: "camera.fill") {
            Picker("Source", selection: $pipeline.selectedCameraID) {
                ForEach(pipeline.cameras, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
            }
            Toggle("Mirror the preview", isOn: $pipeline.params.mirrorPreview)
            Toggle("Smooth 60 fps", isOn: $pipeline.params.smooth60)
            Hint(text: pipeline.cameraMode.isEmpty
                 ? "Needs a camera that supports it, like a Logitech Brio. Uses more power."
                 : "Camera running at \(pipeline.cameraMode). 60 fps needs a camera that supports it, like a Logitech Brio.")
            Hint(text: "Mirroring only affects this window. Others in your call see you the right way round.")
            HStack {
                Text("Frame rate").font(.callout)
                Spacer()
                Text(String(format: "%.0f fps", pipeline.fps)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }

        Card(title: "Privacy", icon: "lock.fill", tint: .secondary) {
            Hint(text: "Everything happens on your Mac. Video never leaves this computer except through the camera you choose in your meeting app.")
        }
    }
}

struct Step<Accessory: View>: View {
    let number: Int
    let title: String
    let done: Bool
    var active: Bool = false
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(done ? Color.pine : active ? Color.orange.opacity(0.25) : Color.primary.opacity(0.08))
                    .frame(width: 22, height: 22)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.caption.weight(.semibold))
                }
            }
            Text(title).font(.callout).foregroundStyle(done ? .secondary : .primary)
            Spacer()
            if !done {
                if active && Accessory.self == EmptyView.self { ProgressView().controlSize(.small) }
                accessory.controlSize(.small)
            }
        }
    }
}

// MARK: - Santa's sleigh

struct SleighCard: View {
    @EnvironmentObject var pipeline: CameraPipeline

    var body: some View {
        Card(title: "Santa's sleigh", icon: "gift.fill", tint: .festive, isOn: $pipeline.params.sleighEnabled) {
            Button { pipeline.flySleighNow() } label: {
                Label("Fly now", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.festive)
            NiceSlider(title: "How often", value: $pipeline.params.sleighFrequency, low: "Rarely", high: "Often") { v in
                let seconds = Int(300 - 270 * v)
                return seconds >= 90 ? "About every \(Int((Double(seconds) / 60).rounded())) min" : "About every \(seconds) s"
            }
            NiceSlider(title: "Size", value: $pipeline.params.sleighSize, low: "sf:minus", high: "sf:plus",
                       describe: NiceSlider.levels(["Far away", "Small", "Medium", "Large", "Close"]))
            NiceSlider(title: "Speed", value: $pipeline.params.sleighSpeed, low: "sf:tortoise", high: "sf:hare",
                       describe: NiceSlider.levels(["Leisurely", "Steady", "Brisk", "Dashing"]))
            NiceSlider(title: "Sparkle trail", value: $pipeline.params.sleighSparkle, low: "sf:sparkle", high: "sf:sparkles",
                       describe: NiceSlider.levels(["Faint", "Twinkly", "Magical", "Dazzling"]))
            Stepper(value: $pipeline.params.reindeerCount, in: 0...8, step: 2) {
                HStack {
                    Text("Reindeer").font(.callout)
                    Spacer()
                    Text("\(pipeline.params.reindeerCount)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Toggle("Rudolph leads the way", isOn: $pipeline.params.rudolph)
        }
    }
}

// MARK: - Master switch

struct EffectsSwitch: View {
    @EnvironmentObject var pipeline: CameraPipeline

    var body: some View {
        let on = pipeline.params.effectsOn
        HStack(spacing: 12) {
            Image(systemName: on ? "snowflake" : "snowflake.slash")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(on ? Color.white : Color.secondary)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(on ? Color.ice : Color.primary.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(on ? "Effects on" : "Effects off").font(.headline)
                Text("⌃⌥⌘E · Stream Deck: Hotkey or xmascam://toggle")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer()
            Toggle("", isOn: $pipeline.params.effectsOn)
                .toggleStyle(.switch).labelsHidden()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(on ? Color.ice.opacity(0.6) : Color.cardBorder.opacity(0.6)))
        .animation(.easeInOut(duration: 0.2), value: on)
    }
}
