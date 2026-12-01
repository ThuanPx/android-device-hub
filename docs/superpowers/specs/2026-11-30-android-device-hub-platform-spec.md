# Android Device Hub — Platform Spec (macOS)

## Brainstorm Session Info

- **Plugin version:** mobile-wf 3.1.0
- **Initial prompt:** tôi muốn làm 1 app  cho macos, nó để quản lý các app device android. lấy ý tưởng từ Device Hub [Image #1] , nó giải quyết bài toán là khi tôi muốn dùng 2 cái máy thật thì phải bật 2 cái scrcpy như này [Image #2] . thì tôi muốn 1 ứng dụng có thể quản lý toàn bộ thiết bị máy android thật , liệu có khả thi ?

## Intent

One macOS window that lists every connected real Android device and shows the selected device's screen inside that window, replacing one scrcpy window per phone. Look and layout follow Apple's Device Hub / Simulator window (sidebar + detail).

## Goals

- Live device list from adb (USB, later Wi-Fi) with search.
- Select a device, press Start, see its screen in the detail pane; Stop ends it.
- Toolbar: screenshot, Home / Back / Recents, zoom in / out / fit.
- Switching device in the sidebar switches the detail pane; a started device keeps streaming in the background.

## Non-goals (MVP)

- Touch, swipe, keyboard input to the device.
- Several devices visible at once (grid), per-device windows, Wi-Fi pairing, recording, logcat, APK install, audio.
- Bundling adb or scrcpy-server.

## Anti-goals

- Spawning separate scrcpy windows (the problem being solved).
- Embedding another process's window (not supported by macOS).

## Constraints

- App name **Android Device Hub**, Swift, SwiftUI, macOS deployment target **26.0**.
- No third-party packages. Apple frameworks only.
- adb and scrcpy-server are read from the Homebrew install (`/opt/homebrew/bin/adb`, `/opt/homebrew/share/scrcpy/scrcpy-server`, scrcpy 4.1); paths editable in Settings. App Sandbox off (the app launches adb).
- No ticket ID: commit messages are `type(scope): message`.
- No tests.
- Project generated with XcodeGen (`project.yml`); xcodegen is installed.

## Approaches

See Brainstorm Q&A.

## Design (decided)

- **DeviceMonitor** runs `adb track-devices -l`, publishes `[AndroidDevice]` (serial, model, state, Android release from `getprop ro.build.version.release`).
- **ScrcpySession** per started device: `adb push` scrcpy-server to `/data/local/tmp/scrcpy-server.jar`, `adb forward tcp:<port> localabstract:scrcpy_<scid>`, start the server with `adb shell` (video only, no control, no audio, H.264), connect a TCP socket, read packets, hand H.264 access units to the view.
- **Display:** access units (Annex B → length-prefixed) are enqueued as `CMSampleBuffer` on an `AVSampleBufferDisplayLayer`; the system decodes with VideoToolbox. No custom decoder.
- **Toolbar actions:** Home/Back/Recents via `adb -s <serial> shell input keyevent`; screenshot via `adb -s <serial> exec-out screencap -p` saved through `NSSavePanel`.
- **UI:** `NavigationSplitView`: sidebar with search and device rows (model, serial, Android version, selected highlight); detail shows a device frame, name, "Android <ver>", **Start**; once started shows the live screen.

## Left to the builder

Exact view layout values, icon SF Symbols, port allocation, error text wording.

## Quality / standards

- SwiftUI to `mobile-wf:mwf-ios-swiftui-pro` rules with the iOS profile overrides (no tests, deployment target unchanged).
- Concurrency code to `mobile-wf:mwf-ios-swift-concurrency-pro` rules.
- No permissions (no `NS…UsageDescription` keys): screenshots are written through `NSSavePanel`; adb is spawned by a non-sandboxed app.
- No dependency is added.

## Verification

- Build: `xcodebuild -scheme AndroidDeviceHub -destination 'platform=macOS' build` → `** BUILD SUCCEEDED **`.
- Manual on this Mac with the two attached phones (Redmi `25078RA3EY`, SM-A226B):
  1. Launch: both devices appear in the sidebar; unplug one, it disappears; replug, it returns.
  2. Select a device, press Start: its screen appears in the detail pane within a few seconds and follows the phone's UI.
  3. Home / Back / Recents buttons act on the phone; screenshot saves a PNG that opens.
  4. Start both devices, switch between them in the sidebar: each still streams.
  5. Stop, quit the app: no `scrcpy-server` process left on the phone (`adb shell pgrep -f scrcpy`).
- Verification rows picked: unplug/replug (error/offline state), window resize with Dark Mode default.
- Rows left out: Dynamic Type, VoiceOver depth, rotation/iPad/split view (macOS desktop app), background→foreground restore (no persisted state).

## Brainstorm Q&A

### Clarifying Questions

**Q:** Cách hiển thị màn hình máy trong MVP (nhúng cửa sổ scrcpy / tự viết client / chỉ mở cửa sổ scrcpy rời).
**A:** "mỗi app là 1 cửa sổ như này được không?" (with a Device Hub screenshot)

**Q:** Nguồn adb và scrcpy-server (system / bundle).
**A:** system

**Q:** Điều khiển (input) trong MVP.
**A:** view (xem + Home/Back/Recents + chụp ảnh)

**Q:** Bố cục.
**A:** sidebar

**Q:** Mã ticket / tên app.
**A:** ticket: (empty); tên app: Android Device Hub

**Q:** Ý A (cả app một cửa sổ, chọn máy ở sidebar) hay ý B (mỗi máy một cửa sổ)?
**A:** 1 > A

**Q:** Mã ticket?
**A:** ko cần ticket

**Q:** macOS tối thiểu?
**A:** 26

### Approaches

**Option 1 — Embed scrcpy's window into the app:** least code; macOS has no supported way to embed another process's window, so it is fragile. Rejected.

**Option 2 — Own scrcpy-server client in Swift (recommended, picked):** push and run scrcpy-server through adb, read the H.264 stream over a forwarded socket, display with `AVSampleBufferDisplayLayer` (system VideoToolbox decode). Everything inside one window; adding touch input later is natural. Trade-off: the wire protocol is tied to scrcpy 4.1 and must be implemented and kept in step with the server version.

**Option 3 — Launch separate scrcpy windows, app only controls:** fastest; keeps one window per phone, i.e. the original problem. Rejected.
