# Android Device Hub Implementation Plan

> **For agentic workers:** Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A macOS app that lists connected Android phones in a sidebar and shows the selected phone's live screen in the detail pane.

**Ticket:** none (commits use `type(scope): message`)

**Architecture:** `DeviceMonitor` (adb `track-devices`) feeds a SwiftUI `NavigationSplitView`. Each started device gets a `ScrcpySession` that runs scrcpy-server through adb, reads the H.264 stream over a forwarded TCP socket and enqueues access units on an `AVSampleBufferDisplayLayer`.

**Tech Stack:** Swift, SwiftUI, AVFoundation, CoreMedia, Network/BSD sockets, XcodeGen. No packages.

**Spec:** `docs/superpowers/specs/2026-11-30-android-device-hub-platform-spec.md`

## Global Constraints

- App name `Android Device Hub`, target and scheme `AndroidDeviceHub`, bundle id `com.thuanpx.AndroidDeviceHub`, macOS deployment target `26.0`, App Sandbox off.
- No third-party packages. No tests. No `NS…UsageDescription` keys.
- Defaults: adb `/opt/homebrew/bin/adb`, scrcpy-server `/opt/homebrew/share/scrcpy/scrcpy-server` (scrcpy 4.1); both editable in Settings (`@AppStorage` keys `adbPath`, `serverPath`).
- Screenshots go through `NSSavePanel` (permission-free); nothing else touches user files.
- SwiftUI to `mobile-wf:mwf-ios-swiftui-pro` rules with the iOS profile's overrides (no tests, deployment target unchanged). Concurrency code to `mobile-wf:mwf-ios-swift-concurrency-pro` rules.
- Build gate (macOS): `xcodebuild -scheme AndroidDeviceHub -destination 'platform=macOS' build` → `** BUILD SUCCEEDED **`.
- Start with a clean `git init` in the repo root; `.gitignore` ignores `*.xcodeproj` and `build/`.

---

### Task 1: Project, domain model, adb device list (Domain + Data)

**Files:**
- Create: `project.yml`, `.gitignore`
- Create: `AndroidDeviceHub/App/AndroidDeviceHubApp.swift` (placeholder `WindowGroup { Text("Android Device Hub") }` replaced in Task 3)
- Create: `AndroidDeviceHub/Domain/AndroidDevice.swift`
- Create: `AndroidDeviceHub/Data/Adb.swift`
- Create: `AndroidDeviceHub/Data/DeviceMonitor.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `struct AndroidDevice: Identifiable, Hashable { let id: String /* serial */; var model: String; var state: State; var androidVersion: String?; enum State { case device, offline, unauthorized, other(String) } }`
  - `struct Adb { let path: String; func run(_ args: [String]) async throws -> Data; func runText(_ args: [String]) async throws -> String; func process(_ args: [String]) -> Process /* unstarted, for streaming */ }` — `run` throws `AdbError.failed(code: Int32, stderr: String)`.
  - `@MainActor @Observable final class DeviceMonitor { private(set) var devices: [AndroidDevice]; func start(); func stop() }`

- [ ] **Step 1: Create `project.yml`** — XcodeGen macOS application target `AndroidDeviceHub`, sources `AndroidDeviceHub`, deployment target macOS 26.0, `ENABLE_APP_SANDBOX: NO`, `GENERATE_INFOPLIST_FILE: YES`, `SWIFT_VERSION: 6.0`, scheme `AndroidDeviceHub`. Run `xcodegen generate`.
- [ ] **Step 2: Create `.gitignore` and the placeholder app file**, run `git init`.
- [ ] **Step 3: Add `AndroidDevice`** as in Interfaces, in `Domain/AndroidDevice.swift` (no SwiftUI import).
- [ ] **Step 4: Add `Adb`** in `Data/Adb.swift`: `run` launches `path` with the args via `Process`, collects stdout, throws on non-zero exit; `process(_:)` returns an unstarted `Process` with stdout/stderr pipes attached.
- [ ] **Step 5: Add `DeviceMonitor`** in `Data/DeviceMonitor.swift`: `start()` launches `adb track-devices -l` (length-prefixed output: 4 hex digits length, then the listing, repeated), parses each snapshot into `[AndroidDevice]` (serial, `state` from the second column, `model:` token with `_` → space), publishes on the main actor; for each device in state `device`, fetches `getprop ro.build.version.release` once and fills `androidVersion`. If the adb process exits, restart after 2 s (also runs `adb start-server`). `stop()` terminates the process.
- [ ] **Step 6: Build to verify it compiles** — Run: build gate; Expected: `** BUILD SUCCEEDED **`
- [ ] **Step 7: Commit** — `git add .` then `git commit -m "feat(devices): scaffold project and adb device monitor"`

---

### Task 2: scrcpy video session and H.264 display (Data)

**Files:**
- Create: `AndroidDeviceHub/Data/ScrcpySession.swift`
- Create: `AndroidDeviceHub/Data/H264Packetizer.swift`
- Create: `AndroidDeviceHub/Data/VideoDisplayView.swift` (AppKit layer host; the only AppKit view here)

**Interfaces:**
- Consumes: `Adb`, `AndroidDevice.id`.
- Produces:
  - `@MainActor @Observable final class ScrcpySession { enum Status { case idle, starting, running, failed(String) }; let serial: String; private(set) var status: Status; private(set) var videoSize: CGSize; let displayLayer: AVSampleBufferDisplayLayer; init(serial: String, adb: Adb, serverPath: String); func start() async; func stop() }`
  - `struct VideoDisplayView: NSViewRepresentable { let layer: AVSampleBufferDisplayLayer }` (hosts the layer, `videoGravity = .resizeAspect`)

- [ ] **Step 1: Add `H264Packetizer`** — `struct H264Packetizer` with `mutating func makeSampleBuffer(annexB: Data, pts: Int64, isConfig: Bool) -> CMSampleBuffer?`. A config packet holds SPS+PPS in Annex B: store them and build a `CMVideoFormatDescription` with `CMVideoFormatDescriptionCreateFromH264ParameterSets` (4-byte NAL length); return nil for it. Other packets: replace each start code with a 4-byte big-endian NAL length, wrap in a `CMBlockBuffer`, create a `CMSampleBuffer` with the stored format description, `presentationTimeStamp` from `pts` (µs), and attach `kCMSampleAttachmentKey_DisplayImmediately = true`.
- [ ] **Step 2: Add `ScrcpySession.start()`** — (a) `adb -s <serial> push <serverPath> /data/local/tmp/scrcpy-server.jar`; (b) pick a free local TCP port and a random 8-hex `scid`; `adb -s <serial> forward tcp:<port> localabstract:scrcpy_<scid>`; (c) launch `adb -s <serial> shell CLASSPATH=/data/local/tmp/scrcpy-server.jar app_process / com.genymobile.scrcpy.Server 4.1 scid=<scid> tunnel_forward=true video=true audio=false control=false video_codec=h264 send_frame_meta=true cleanup=false` as a long-running `Process` (keep it for `stop()`); (d) connect to `127.0.0.1:<port>`, retrying every 100 ms for up to 5 s until the first byte (a dummy byte) arrives; (e) read the 64-byte device name, then 12 bytes codec meta (codec id u32, width u32, height u32, big-endian) → `videoSize`; (f) loop reading packets: 12-byte header (u64 big-endian `pts_and_flags`, bit 63 config, bit 62 key frame, remaining 62 bits pts; u32 size) then `size` bytes → `H264Packetizer` → enqueue with `displayLayer.sampleBufferRenderer.enqueue(_:)` only when `isReadyForMoreMediaData`, else drop non-key frames. Reading runs off the main actor; status updates return to it. Any failure sets `.failed(message)` and tears down.
- [ ] **Step 3: Add `ScrcpySession.stop()`** — terminate the server `Process`, close the socket, `adb -s <serial> forward --remove tcp:<port>`, `displayLayer.flushAndRemoveImage()`, status `.idle`. Also stop on `deinit`-equivalent app termination via `NSApplication.willTerminateNotification` registered by the owner in Task 3.
- [ ] **Step 4: Add `VideoDisplayView`** as in Interfaces.
- [ ] **Step 5: Build to verify it compiles** — Run: build gate; Expected: `** BUILD SUCCEEDED **`
- [ ] **Step 6: Commit** — `git add AndroidDeviceHub/Data` then `git commit -m "feat(stream): scrcpy video session with H.264 display layer"`

---

### Task 3: Device Hub window, toolbar, settings (Presentation)

**Files:**
- Modify: `AndroidDeviceHub/App/AndroidDeviceHubApp.swift` (replace placeholder)
- Create: `AndroidDeviceHub/Presentation/DeviceHubViewModel.swift`
- Create: `AndroidDeviceHub/Presentation/DeviceHubView.swift`
- Create: `AndroidDeviceHub/Presentation/DeviceSidebarView.swift`
- Create: `AndroidDeviceHub/Presentation/DeviceDetailView.swift`
- Create: `AndroidDeviceHub/Presentation/SettingsView.swift`

**Interfaces:**
- Consumes: `DeviceMonitor.devices`, `Adb`, `ScrcpySession` (`start`, `stop`, `status`, `videoSize`, `displayLayer`), `VideoDisplayView`.
- Produces: the app's window and `Settings` scene.
  - `@MainActor @Observable final class DeviceHubViewModel { var selection: AndroidDevice.ID?; var searchText: String; var zoom: Double /* 0 = fit */; var filteredDevices: [AndroidDevice]; func session(for: AndroidDevice) -> ScrcpySession; func sendKey(_ key: AndroidKey, to: AndroidDevice) async; func screenshotData(for: AndroidDevice) async throws -> Data }`, `enum AndroidKey: Int { case home = 3, back = 4, recents = 187 }`.

- [ ] **Step 1: Add `DeviceHubViewModel`** as in Interfaces: owns `DeviceMonitor`, a `[AndroidDevice.ID: ScrcpySession]` map created on first `session(for:)` using `Adb(path:)` and `serverPath` from `@AppStorage`; `sendKey` runs `adb -s <id> shell input keyevent <rawValue>`; `screenshotData` runs `adb -s <id> exec-out screencap -p`. Sessions of devices that disappear from the list are stopped. On `NSApplication.willTerminateNotification` stop all sessions.
- [ ] **Step 2: Add `DeviceSidebarView`** — `List(selection:)` of `filteredDevices`, `.searchable`, row = phone symbol, model, serial (secondary), Android version at the trailing edge; section header "Available"; offline/unauthorized devices dimmed with the state as the secondary text.
- [ ] **Step 3: Add `DeviceDetailView`** — idle: centered device frame (rounded rectangle), model, "Android <version>", **Start** button (`.borderedProminent`-free, plain capsule like the reference); running: `VideoDisplayView` sized by `videoSize` aspect and `zoom`; `.failed`: message + Retry; Stop in the toolbar.
- [ ] **Step 4: Add `DeviceHubView` and the toolbar** — `NavigationSplitView { sidebar } detail: { detail }`, navigation title = selected model, subtitle = "Android <version>". Toolbar items (disabled unless the session is running): Home, Back, Recents (`AndroidKey`), screenshot (calls `screenshotData`, then `NSSavePanel` with default name `<model>-<yyyyMMdd-HHmmss>.png`, writes the PNG), zoom out / zoom in / fit, Stop.
- [ ] **Step 5: Add `SettingsView` and `AndroidDeviceHubApp`** — `WindowGroup { DeviceHubView() }` with `.preferredColorScheme(.dark)`-free default appearance and `defaultSize(width: 1000, height: 700)`; `Settings { SettingsView() }` with two `TextField`s bound to `adbPath`, `serverPath` (defaults from Global Constraints).
- [ ] **Step 6: Build to verify it compiles** — Run: build gate; Expected: `** BUILD SUCCEEDED **`
- [ ] **Step 7: Manual check on this Mac with both phones attached** — Run the built app. Expected: (1) both phones appear in the sidebar, unplug/replug updates the list; (2) select one, press Start: its screen appears within a few seconds and follows the phone UI; (3) Home / Back / Recents act on the phone; screenshot opens a save panel and the PNG opens; (4) Start the second phone, switch between them: both still stream; (5) Stop, quit the app, then `adb -s <serial> shell pgrep -f scrcpy` prints nothing; (6) resize the window, screen scales without distortion. Rows not applicable: Dynamic Type, rotation/iPad, state restore. If any step cannot be run, say "not verified on device".
- [ ] **Step 8: Commit** — `git add AndroidDeviceHub` then `git commit -m "feat(ui): device hub window with sidebar, toolbar and settings"`
