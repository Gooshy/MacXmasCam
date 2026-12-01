import AVFoundation
import SwiftUI

@main
struct XmasCamApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("XmasCam", id: "main") {
            ContentView()
                .environmentObject(appDelegate.pipeline)
                .environmentObject(appDelegate.installer)
        }
        .defaultSize(width: 1280, height: 760)

        MenuBarExtra {
            MenuBarContent(pipeline: appDelegate.pipeline)
        } label: {
            MenuBarIcon(pipeline: appDelegate.pipeline)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @State private var tab: SidebarTab = .snow

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .top) {
                Color.black
                ZStack {
                    PreviewView(layer: pipeline.displayLayer, mirrored: pipeline.params.mirrorPreview)
                    EditOverlay()
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(Color.gold, lineWidth: pipeline.editMode == .none ? 0 : 2)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if pipeline.cameraDenied {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash.fill").font(.largeTitle)
                        Text("XmasCam needs camera access").font(.headline)
                        Text("Turn it on in System Settings → Privacy & Security → Camera.").font(.callout)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if !pipeline.params.effectsOn {
                    Label("Effects off · ⌃⌥⌘E", systemImage: "snowflake.slash")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 16)
                }

                if let hint = editHint {
                    Label(hint, systemImage: "hand.point.up.left.fill")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(Capsule().fill(Color.gold))
                        .foregroundStyle(.black)
                        .shadow(radius: 6)
                        .padding(.top, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.snappy, value: pipeline.editMode)

            Divider()

            Sidebar(tab: $tab)
                .frame(width: 370)
        }
    }

    private var editHint: String? {
        switch pipeline.editMode {
        case .none: nil
        case .outline: "Click an object to light it up"
        case .rectangle: "Drag a box"
        case .draped: "Click points · click the first one again to close"
        case .wrapped: "Click along the neck, end to end"
        case .ornaments: "Click to hang an ornament"
        }
    }
}

// MARK: - Preview click handling

/// Transparent layer over the preview that turns clicks into decoration placement.
struct EditOverlay: View {
    @EnvironmentObject var pipeline: CameraPipeline
    @State private var dragStart: CGPoint?
    @State private var dragNow: CGPoint?

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                if let a = dragStart, let b = dragNow {
                    let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                    ctx.stroke(Path(rect), with: .color(.yellow), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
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
            }, including: pipeline.editMode == .rectangle ? .none : .all)
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { value in
                    dragStart = value.startLocation
                    dragNow = value.location
                }
                .onEnded { value in
                    let n = { (p: CGPoint) in CGPoint(x: p.x / geo.size.width, y: p.y / geo.size.height) }
                    pipeline.addRectangle(from: n(value.startLocation), to: n(value.location))
                    dragStart = nil
                    dragNow = nil
                }, including: pipeline.editMode == .rectangle ? .all : .none)
        }
        // Mirror together with the preview so clicks land where you see things.
        .scaleEffect(x: pipeline.params.mirrorPreview ? -1 : 1, y: 1)
        .allowsHitTesting(pipeline.editMode != .none)
        .onHover { inside in
            if pipeline.editMode != .none { inside ? NSCursor.crosshair.push() : NSCursor.pop() }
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
