<p align="center"><img src="Design/icon-256.png" width="128" alt="XmasCam icon"></p>

<h1 align="center">MacXmasCam</h1>

A native macOS virtual camera that turns your video calls into a winter scene:

- **Snow that piles up on your room.** XmasCam learns what's behind you and finds the
  surfaces in it (shelf tops, monitors, picture frames). Falling snow settles on them and
  builds into drifts.
- **Snow stays behind you.** Your outline is detected every frame, so flakes and drifts sit
  in the room and never cover you.
- **Corner snow banks you can push around.** Banks build up in the bottom corners while it
  snows. Move your hands through them to plough the snow aside; it slowly refills.
- **Christmas lights and ornaments.** Click an object in the preview to string twinkling lights
  round it, draw a string along an edge, wrap one round a guitar neck, or hang baubles that
  sway on the wall.

It shows up as a camera called **XmasCam** in Zoom, Google Meet, Microsoft Teams, FaceTime,
Slack, OBS and anything else that uses the system camera.

Everything runs on-device. XmasCam makes no network connections.

---

## Requirements

- A Mac running macOS 14 Sonoma or later (developed and tested on Apple Silicon)
- Xcode 15 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- **A paid Apple Developer account.** Virtual cameras are *system extensions*, and macOS only
  loads those when they're signed with a team that has the System Extension capability.

## Getting started

1. **Add your Apple ID to Xcode**: *Xcode → Settings → Accounts*.

2. **Set your signing details.** Copy the example config and fill in your own values:

   ```sh
   cp Config/Local.xcconfig.example Config/Local.xcconfig
   ```

   ```
   DEVELOPMENT_TEAM = ABCDE12345            // your Team ID
   XMASCAM_BUNDLE_PREFIX = com.yourname.xmascam
   ```

   Your Team ID is under *Membership* at developer.apple.com. The bundle prefix just needs to
   be unique to you. `Config/Local.xcconfig` is gitignored.

3. **Build, install and launch:**

   ```sh
   ./build.sh
   ```

   This generates the Xcode project, builds a signed Release build, copies it to
   `/Applications` (macOS only installs camera extensions from there) and opens it. The first
   time, Xcode may register your Mac as a development device on your account.

4. **Install the virtual camera.** In the app's **Setup** tab, follow the checklist: click
   **Install**, then **Open** to approve it in
   *System Settings → General → Login Items & Extensions → Camera Extensions*.

5. **Pick "XmasCam" as your camera** in your meeting app. Keep the XmasCam app running: it
   does the processing. If the app isn't running, the camera shows a placeholder.

> **Just want to look?** `./build.sh --preview` builds an ad-hoc signed copy with no Apple
> account. The preview window works, but the virtual camera can't be installed.

## Using it

The status card at the top of the sidebar shows whether the virtual camera is live.

### Snow tab

| Control | What it does |
|---|---|
| **Weather presets** | One click for Flurry, Steady, Heavy or Blizzard |
| Amount, Flake size, Wind | How much snow falls, how big the flakes are, and which way it blows |
| Build-up speed | How quickly landed snow builds up |
| Pile shape | From *powdery* (slides off) to *sticky* (tall, clumpy drifts) |
| Melting | Slowly erodes piles so they reach a balance instead of growing forever |
| Snow for a minute | Instantly settle a minute's worth of snow, handy just before a call |
| Corner drifts | Snow banks in the bottom corners that build while it snows. Push them with your hands |
| Fine-tune → Surface detection | How readily edges in your room count as surfaces |
| Fine-tune → Highlight surfaces & hands | Debug overlay: surfaces in red, tracked hand joints in green |
| Fine-tune → Let snow land on me | Off by default. Turn it on for snow on your head and shoulders |
| Fine-tune → Re-learn the room | Forget the room and learn it again, for example after moving the camera |

### Setup tab

Virtual camera install checklist (it updates itself as you go), camera source, preview mirroring,
and **Smooth 60 fps**, which runs cameras that support it (such as a Logitech Brio at 720p60) at
60 fps. XmasCam prefers an external webcam and remembers the one you choose.

When you update the app, it updates the virtual camera automatically if the extension changed.

### Decorations tab

Pick a tool under *Add to the scene*, then click or drag in the preview:

- **Around an object**: click the object (a picture, a guitar, a lamp). XmasCam uses
  Vision's subject lifting to find its outline and strings lights all the way round it.
- **Rectangle**: drag a box (round a picture frame, a window, a shelf) and
  lights run neatly round its edge.
- **Follow points**: click points along any path. The wire hangs between them.
  Click the first point again to close a loop.
- **Wrap around**: click from one end of a guitar neck (or a banister,
  plant stem…) to the other. Set *Wrap thickness* to match it. Bulbs on the far side are dimmer.
- **Ornaments**: click to hang baubles. Choose a colour (or random) and a size.

Pick a light **pattern** (twinkle, flash, chase, steady, or a light show that cycles
through them), a **colour scheme** and a **brightness**. Everything you place is listed under
*On the wall*, where you can delete items one at a time. Decorations and settings are saved
between launches.

Decorations are pinned to positions in the frame, so if you move the camera, place them again.

### Santa's sleigh

Every now and again Santa flies across the back of the room on a gentle S-curve. The reindeer
gallop in pairs and follow the curve one after another, Rudolph's nose glows, and a sparkle trail
streams from the sleigh. Use **Fly now** to summon him on cue. You can also set how often he
appears, his size, speed, the amount of sparkle, how many reindeer pull the sleigh, and whether
Rudolph leads.

### Turning effects on and off (Stream Deck, keyboard, scripts)

The switch at the top of the sidebar turns every effect on or off, fading over half a second.
When effects are off, your camera passes straight through. It also works from anywhere:

| How | Toggle effects | Fly the sleigh |
|---|---|---|
| Global shortcut (works in any app) | ⌃⌥⌘E | ⌃⌥⌘F |
| URL (`open -g …` from a script) | `xmascam://toggle` (or `on`, `off`) | `xmascam://fly` |
| Menu bar | ❄︎ → Effects | ❄︎ → Fly the sleigh now |

**Stream Deck:** add a **Hotkey** action (*System → Hotkey*) and press ⌃⌥⌘E. Add another for
⌃⌥⌘F to summon Santa. This keeps XmasCam in the background. The Stream Deck *Website*/*Open*
actions also work with the `xmascam://` URLs, but may bring XmasCam to the front.

XmasCam keeps running from the menu bar when you close its window.

## How it works

```
 Webcam ─▶ Vision person segmentation + hand pose
              │
              ▼
      Room model ("clean plate") ─▶ surface detection
              │
              ▼
      Snow simulation (particles + 320×180 grid)  ·  Corner drift height field
              │
              ▼
      Core Image compositing: room → settled snow → ornaments → lights → flakes → you → corner drifts
              │
              ├─▶ Preview window
              └─▶ CoreMediaIO sink stream ─▶ Camera extension ─▶ Zoom / Meet / Teams…
```

**Learning the room.** Each frame is downscaled to a 320×180 grid. A pixel is folded into a
running-average picture of the room only when nobody is near it, and is never trusted until it
has actually been seen that way. Strong, mostly horizontal edges in that picture become surfaces
after a Sobel filter, thinning and a temporal filter that removes flicker.

**Snow.** Flakes are particles at two depths with sway and wind. When one meets a surface or
existing snow it may settle into the grid. Settled snow behaves like sticky sand: it falls if
whatever held it up disappears, slumps sideways to an angle of repose, and slowly melts from
exposed tops. Surfaces in a band just above you are ignored, so snow never piles on your head
(unless you turn that on). The grid is blurred and re-thresholded into soft shapes with lit
white tops and cool blue-grey shadows.

**Corner drifts** are a 1-D height field that grows toward a curved profile while it's
snowing. Each tracked hand joint is treated as a circle. Snow under it is shoved past the
hand's edge, and a slope limit lets the heap slump back naturally.

**Lights** are laid out along your clicked paths (with a sag for hanging wires, or a helix for
wrapped ones) and drawn with Core Graphics. A blurred copy is added back on top so they glow
onto the wall.

**The virtual camera** is a CoreMediaIO Camera Extension with two streams. The app writes
finished frames into a *sink* stream, and the extension forwards them to a *source* stream that
meeting apps read. This is the approach Apple recommends for macOS 12.3 and later. It doesn't
use the old DAL plug-ins.

### Project layout

| File | Responsibility |
|---|---|
| `XmasCam/CameraPipeline.swift` | Capture, Vision requests, per-frame orchestration, decoration editing, persistence |
| `XmasCam/SnowSimulation.swift` | Room learning, surface detection, flakes and settled snow; `SnowParams` |
| `XmasCam/CornerDrifts.swift` | Corner snow banks and hand ploughing |
| `XmasCam/Lights.swift` | Light string layout and animation, ornaments |
| `XmasCam/SantaSleigh.swift` | Santa, sleigh and reindeer artwork, flight path, sparkle trail |
| `XmasCam/RemoteControl.swift` | Master switch controls: global hotkeys, `xmascam://` URLs, menu bar |
| `XmasCam/SnowRenderer.swift` | Core Image compositing |
| `XmasCam/VirtualCameraSink.swift` | Pushes frames to the extension via CoreMediaIO |
| `XmasCam/ExtensionInstaller.swift` | Activates or deactivates the system extension |
| `XmasCam/XmasCamApp.swift` | Window layout, preview and click handling |
| `XmasCam/SettingsViews.swift` | The sidebar: tabs, presets, sliders, decoration tools |
| `XmasCamExtension/ExtensionProvider.swift` | The camera extension: device, source and sink streams, placeholder frame |
| `project.yml` | XcodeGen project definition. Edit this, not the generated `.xcodeproj` |
| `Config/` | Shared and local (gitignored) build settings |
| `Design/` | App icon source art and `make-icon.swift`, which trims it into the icon |

## Troubleshooting

- **"XmasCam" doesn't appear in my meeting app.** Check the extension is enabled with
  `systemextensionsctl list`, and that it's approved in System Settings. Restart the meeting app
  after installing.
- **The meeting app shows "Open the XmasCam app".** The extension is working, but the app isn't
  running or can't reach it. Open XmasCam and check the badge says *Sending to XmasCam*.
- **Snow piles on odd things (posters, wall texture).** Lower *Surface sensitivity*, and use
  *Show detected surfaces* to see what it found.
- **A shelf gets no snow.** Raise *Surface sensitivity*. Step out of shot so it can see the shelf.
- **Build fails with "No Accounts" or "No profiles".** Add your Apple ID in Xcode, and check
  `Config/Local.xcconfig` has your Team ID.
- **Uninstalling.** Click *Uninstall* in the app (or run
  `systemextensionsctl uninstall <TEAMID> <bundle prefix>.XmasCam.Extension`), then delete the app.

## Contributing

Issues and pull requests are welcome. Please don't commit `Config/Local.xcconfig` or anything
from `build/`. The `.gitignore` already excludes them.

## License

[MIT](LICENSE)
