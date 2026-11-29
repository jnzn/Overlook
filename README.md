# Overlook

[![Xcode - Build](https://github.com/rcawston/Overlook/actions/workflows/objective-c-xcode.yml/badge.svg)](https://github.com/rcawston/Overlook/actions/workflows/objective-c-xcode.yml)

Overlook is a macOS-native remote console for GL.iNet GLKVM / Comet-style KVM devices.

![Overlook Screenshot](./OverlookScreenshot.png)

It focuses on *fast*, *low-friction* day-to-day “reach over and fix it” workflows:

- Low-latency WebRTC video streaming (Janus signaling).
- Full keyboard + mouse input capture.
- **Clipboard bridging**:
  - **Local → Remote paste** with `⇧⌘V` (types the clipboard into the remote machine).
  - **Remote → Local copy via ML OCR**: select text directly from the live video stream using Apple Vision and copy it to your Mac clipboard — or press `⇧⌘T`, drag a box over the text, and it is on your clipboard.

If you spend time in BIOS/UEFI, bootloaders, headless servers, or “the machine that’s *just* out of reach”, Overlook aims to make the remote console feel like a first-class Mac app.

---

## Highlights

### 1) Copy from the remote screen using ML OCR

Overlook includes an **OCR Selection Mode** that behaves like “Live Text” for a remote computer:

- Turn on OCR mode.
- Drag a box on the video stream.
- Overlook runs on-device OCR (Apple Vision framework), shows the recognized text, and you can copy it to your clipboard.

This is especially useful for:

- Capturing one-time passwords, serial numbers, IPs, MAC addresses.
- Copying terminal output from machines with no clipboard integration.
- Copying text in pre-boot environments.

**Note:** OCR is performed locally on your Mac.

### 2) Paste to the remote machine with `⇧⌘V`

Overlook intercepts `⇧⌘V` while input capture is enabled and sends the macOS clipboard to the remote via the device’s HID “print text” API. Plain `⌘C` and `⌘V` go to the remote like any other keystroke, so copy and paste work inside the remote machine's own apps.

This replaces the old “Paste to Remote” settings UI: **Edit › Paste Clipboard to Target** (`⇧⌘V`) does the same from the menu.

### 3) Low-latency WebRTC video

Overlook uses WebRTC for streaming and collects receiver stats (bitrate, fps, jitter buffer / playout delay, decode time, packet loss, ICE RTT).

These stats are surfaced in the window title, which makes diagnosing latency issues and tuning quality settings much easier.

### 4) Per-KVM settings

Each KVM's own settings are in its panel (the toolbar's gear). They're read from the device and written back to it, so they stay with the KVM whichever Mac connects, and they match GLKVM's web UI:

- **Video**: quality presets with the web UI's values (Low/Medium/High/Ultra-high/Lossless), or Custom for frame rate, quality, bitrate, GOP, zero delay and resolution; orientation; show cursor.
- **EDID**: presets named from their own data, **Fit this Mac** entries sized to this Mac's screen, or a custom EDID.
- **Mouse and keyboard**: mouse mode, the jiggler, mouse polling, sensitivity, scroll rate and direction, and the keymap.
- A change writes only what you changed; settings the web UI keeps for itself are left alone.

Settings for this Mac (audio devices, capture, input, network) are in **Overlook › Settings…** (`⌘,`).

## Additions / Changes / Improvements over upstream

### 5) Screenshots and recordings

- **Screenshot** (camera button, `⇧⌘S`): saves the frame on screen as a PNG at the stream's native resolution.
- **Record** (record button, `⇧⌘R`): saves the received stream as it plays. The button's menu picks what is kept — **Video and Audio** or **Video Only** (`.mp4`, H.264 by default or HEVC) or **Audio Only** (`.m4a`, AAC).
- Files land in `~/Pictures/Overlook` and `~/Movies/Overlook` under timestamped names (folders and codec are in Settings → Capture); a toast with **Show** appears after each save.
- **Capture region** (dashed-rectangle button): Drag a rectangle on the screen to only capture a portion of the window in screenshots and recordings. The region lasts until you turn it off or quit Overlook.

### 6) Diagnostic logs

- **Log Panel**: View low level details to help troubleshoot connectivity issues. **This window** shows the window's own connection (and the app's own events); **All devices** shows every window's, each line tagged with its device. In `~/Library/Logs/Overlook/connection.log` a connection's lines name the device after the category: `[ice] [192.168.0.131] …`.

### 7) Several KVMs at once

- **One window per device**: `⌘N` opens another console; connecting to a device that is already open brings its window forward. Keyboard and mouse go only to the window in front.
- **Nicknames and several addresses**: name a device, and give it a LAN address and a Tailscale name; **Connect ▾** picks one.
- **Video stays on the network you chose**: a LAN connect keeps video and audio on the LAN instead of drifting to Tailscale (Settings › Network).
- **Menu bar**: lists every connected window, and plays audio from the window in front or from all of them.

### 8) Full screen and the window

- **Fit this Mac**: EDID entries sized to this Mac's screen, full screen below the notch or a maximized window, with an offer to refit when you connect.
- **Full-screen controls** (`⌃⌥⌘B`): the toolbar as a bar below the notch.
- **Window Size**: 0.5× to 2× of the video, 1× being pixel for pixel, and Fit to Screen.
- **Clean view** (`⌃⌘C`): only the video, for sharing the window in a meeting.
- **View only** (`⇧⌘M`): watch without sending any input; dragging the video moves the window.

### 9) Keyboard and reboots

- **⌘C and ⌘V go to the target**; Overlook's own copy and paste are `⇧⌘C` and `⇧⌘V`.
- **Send macOS shortcuts to the target**: ⌘Tab, ⌘Space and Mission Control reach the target (needs Accessibility).
- **Keyboard › Send Ctrl+Alt+Delete.**
- **Target reboots**: when the target stops sending a picture, the session stays up with "No Signal from Target", and **Tap Boot Key** taps Del, F2, F10, F11, F12 or Esc four times a second for 15 seconds, to reach the BIOS.
- **Wake the target's display** on connect (optional, Settings › General).

### 10) Numerous bug fixes / improvements

#### Security

- **Certificate trust**: every device connection (HTTP API, HID WebSocket, Janus signaling) accepted any TLS certificate.
- **Token storage**: device auth tokens — full keyboard and mouse control — were kept in UserDefaults, readable by any process running as the user.
- **Auth errors**: any connection failure (timeout, refusal, 5xx) was reported as "Authentication failed" and prompted for a password; a wrong password surfaced as a generic connection error.
- **Password retention**: typed passwords stayed in view state after a connect sheet closed, and reappeared in the field next time.
- **Save password**: when the device still took the saved token, a connect skipped the sign-in, so a password typed with Save password on was silently not saved (Manual Connect to a device whose token was still good, for example). The password is now checked by signing in with it: saved when the device takes it, reported as wrong when it does not.
- **Tailscale install**: installTailscale() downloaded a binary over the network, chmod +x'd it in a temp directory and ran it. The installer, and the unused Tailscale manager it was part of, are gone.
- **Global key monitor**: the menu bar agent's global keyDown monitor was never stored or removed, so it received every keystroke system-wide for the life of the process. It is gone altogether now: the menu bar has no global shortcuts (see “Menu bar menu” under Keyboard shortcuts).
- **libwebrtc**: pinned to an early-2023 M109 build with memory-safety fixes outstanding. It is now stasel/WebRTC 154.

#### Signaling and connection

- **Keepalive timer mode**: Janus keepalives ran on .default, so an open menu, a window drag, or a scroll tracking loop stopped them long enough for the server to reap the session.
- **Keepalive failures**: send errors were swallowed ("next user action will reconnect"), so a dead session just sat there.
- **Janus notifications**: hangup, timeout, media, slowlink and error were dropped by an early janusType != "event" bail, so a server-side disconnect never carried a reason.
- **App Nap**: no activity assertion, so occluding the window widened every timer's coalescing window — including the keepalive's.
- **Sleep/wake**: sockets don't survive sleep and nothing noticed until a read failed, which a black-holed path can delay for minutes.
- **Network path changes**: a Wi-Fi/Ethernet switch or a Tailscale direct↔DERP transition looked like an unexplained drop.
- **STUN**: a public STUN server was queried even for LAN, link-local and Tailscale peers, adding a round trip to every connect and stalling where UDP/3478 is filtered outbound.
- **Janus transactions**: waitForJanusTransaction waited forever when the device never answered.
- **Stale listeners**: a signaling listener belonging to a torn-down socket could act on its successor's state.
- **URLSession leak**: the signaling session retains itself until invalidated and was leaked on every connect.
- **Superseded connects**: an attempt superseded by a newer connect tore down its successor from its own error path.
- **Janus waiter**: create and attach registered their waiter only after sending, so a fast answer on the LAN was missed and the connect timed out after 8 s.
- **Stale candidates**: a candidate gathered just before a reconnect could be trickled to the new connection's video handle.
- **Stale stats**: a stats tick that outlived its connection wrote the old peer's counters over the new one's: a kbps spike, and the old connection's numbers shown for the new one.
- **Signaling sends**: keepalives, candidates and the SDP answer went to the socket all at once with no deadline. They now go one at a time, each with a deadline, and a missed deadline reconnects.
- **Unknown senders**: a candidate or offer from a handle other than the current audio or video one was applied to the video peer. It is now dropped and logged.
- **Old video tracks**: the video view stayed attached to every earlier connection's video track, so late frames from it fed the next connection's freeze detection, frame rate and screenshots.
- **Media network**: on a LAN connect, video started on the LAN and the KVM moved it to Tailscale about half a second in: a brief freeze, and a 3–6 s outage if Tailscale dropped. Video and audio now stay on the network of the address connected through (Settings › Network › Video and audio addresses), and only the KVM's private-range LAN addresses are used.
- **STUN for Tailscale names**: a bare MagicDNS name such as `mdesktopkvm` or a `*.ts.net` name still queried Google's STUN server. They are now treated as directly reachable, like 100.x addresses.
- **WebRTC (Native) mode**: connecting to a KVM set to the WebRTC (Native) video mode failed with a generic signaling error. It now says which setting to change on the KVM.
- **Target reboots**: when the target lost its picture (a reboot, sleep), the stall looked like a broken stream and Overlook reconnected over and over. It now asks the KVM first; while the target sends no picture the session stays up with "No Signal from Target".
- **Late tracks**: a track from a torn-down connection was handled off the main thread and could change the new connection's audio and playout settings.

#### Input and HID

- **Relative mode**: the vertical delta was inverted.
- **Sub-pixel deltas**: fractional movement was rounded away, so slow movement never moved the remote cursor.
- **Cursor capture**: the local cursor was never captured in relative mode, so deltas stopped at the screen edge.
- **Mouse mode sync**: the mode was read once on connect from the WebUI config — a stored preference, not the gadget's live mode — and the toggle only wrote that config back; kvmd silently drops relative reports sent to a gadget in absolute mode.
- **Device event stream**: an unbounded buffer that was never drained.
- **HID ordering**: each key and mouse event was sent in its own task, so they raced and reached the device out of order.
- **HID socket recovery**: a dropped socket stayed dropped until the device was reconnected by hand.
- **HID socket after a device restart**: after a drop the HID socket was tried for a few seconds at most, then left until the next keystroke, which was lost; Reconnect rebuilt only the video. kvmd runs its video streamer only while a socket that asks for the stream is open, and this socket is that one, so after a longer kvmd or nginx restart Reconnect ended at "Video stream stalled". The socket now asks for the stream by name (`stream=1`) and is tried every 5 s for as long as the session is connected; every video reconnect opens it first if it has died; and Reconnect signs in again (with the saved password, or the password prompt) when kvmd has forgotten the session's token.
- **Stuck keys**: keys and buttons held when the socket closed stayed held on the target.
- **Device switching**: switching devices from the menu bar kept a live HID socket open to the previous device.
- **Quit**: quitting with a key or button held left it held on the target, and the video session lingered on the device until its keepalive expired.
- **⌘Q**: reached the target as Meta+Q while input was captured, leaving no keyboard way to quit.
- **HID send deadlines**: a frame the HID socket never took stalled all input behind it, and quit waited on it. Each frame now has a deadline, and a socket whose pongs stop coming back is closed and reconnected.
- **ISO, JIS and F18–F20 keys**: the extra ISO key, JIS Yen and Ro, and F18–F20 were dropped. On an ISO keyboard the key left of 1 and the key by left Shift are swapped back, so each reaches the target at its position.
- **Shortcuts on other layouts**: Overlook's chords were matched by key position, so on Dvorak or AZERTY `⇧⌘C`, `⇧⌘V` and `⌘Q` were on the wrong keys. They now follow the letters the layout types, as menu shortcuts do.
- **Exact-modifier shortcuts**: Overlook's chords fired whenever ⌘ was held, so `⌃⌘V`, `⌥⌘C` or `⇧⌘V` never reached the target.
- **Held chords**: holding `⌘V` pasted the clipboard again on every key repeat, and holding `⌘C` toggled copy mode on and off. Each chord now acts once per press.
- **Help key**: the Mac's Help key, where a PC keyboard has Insert, was sent as "Help", which the device drops. It is now sent as Insert.
- **Caps Lock and modifiers**: macOS reports Caps Lock once per toggle, so forwarding it as a press and a release made the target toggle on every other press; releasing one Shift while holding the other read as a press. Each toggle is now a full press, and left and right modifiers are tracked separately.
- **Input from other windows**: with two console windows, typing in one could reach both targets, and keys could reach a target from a sheet open over its window. Input now comes only from the window in front.
- **Keypad =**: sent as NumpadEqual, which kvmd drops. It is now sent as Equal.
- **Slow wheel notches**: one slow notch arrived as a fraction of a line and rounded to nothing. Every notch now scrolls.
- **Horizontal scrolling**: went to the target backwards; the Mac and USB disagree on which way is positive.
- **Natural Scrolling**: this Mac's Natural Scrolling was passed on, so a target with its own setting applied a second one. Overlook now sends the physical direction and the target applies its own preference.
- **Trackpad scrolling**: a trackpad's point deltas went out as wheel steps, so trackpad scrolling ran far too fast on the target. They are now gathered at 10 points per wheel step.
- **Shortcuts that stop sending keys**: such a shortcut was also passed on to its own menu item, which could undo it straight away.

#### Audio

- **Microphone entitlement**: the hardened-runtime build carried no audio-input entitlement, so a Release build could never be granted the microphone.
- **Mic without audio**: the device only carries the mic on its audio session, so Microphone with Audio off negotiated a session with no audio m-line and the mic went nowhere.
- **Stereo**: the SDP answer omitted stereo=1, so the device's stereo audio was decoded as mono.
- **CoreAudio sample rate**: a chosen input/output was asked for 48 kHz regardless of its nominal rate, so a 44.1 kHz DAC or a 16 kHz Bluetooth headset failed to initialize.
- **CoreAudio playback**: the custom device played mono.
- **CoreAudio capture buffer**: the capture buffer was reused with a byte size that shrank to the first callback's frame count.
- **Audio toggles**: Audio and Microphone reset to off at every launch while the device choices persisted.
- **Handle collision**: video offered on the audio handle was also rendered, so the two sessions fought over the view.
- **Audio unit setup**: a playout or recording unit that failed setup stayed stored, so the next call reported success and audio never played or captured. A failed unit is now discarded and the next call sets it up again.

#### Device settings

- **Settings writes**: the device replaces its whole settings file on each write, and Overlook sent only the keys it knows, so every change erased the keys the device's web UI keeps for itself. A change now reads the device's settings first and writes them back with only its own keys changed.
- **Long paste**: `⌘V` text was cut at 1,024 characters by the device, and a long paste timed out partway through typing.
- **Mouse jiggler**: the toggle only wrote the web UI's record of its own switch, so the device's jiggler never started or stopped. It now drives the jiggler and shows what the device reports.
- **Mouse jiggler on newer firmware**: newer GL.iNet firmware is reported to switch the jiggler with `hid/set_jiggler_config`, which the public kvmd source does not have. Overlook tries it first, falls back to `hid/set_params` when the device answers 404 or 405, and remembers which one the device took for the rest of the connection.
- **Quality presets**: Overlook's presets didn't match the web UI's (Insane instead of Lossless, and different values), and a missing or unreadable quality showed as Medium. They now match, an unknown quality shows Custom, and on the 4K EDID every preset halves the GOP as the web UI does.
- **EDID labels**: the picker's names didn't match the EDID data: "Samsung" 1920×1200 is Epson, and refresh rates were rounded (59.95 shown as 60). Labels are now read from each EDID, and GL.iNet's own presets are named GLKVM.
- **EDID data**: the 2560×1664 AOC entry was missing a byte, so the device received it shifted by one from the serial number on.

#### Devices and discovery

- **Nicknames and addresses**: a saved device can have a nickname, shown wherever the device is named, and several addresses (a LAN address and a Tailscale name, for example). **Connect** uses the last address used; its **Connect via** menu picks a specific one. A connect tries only that one address.
- **192.168.200.x**: Scan always swept 192.168.200.x (the GLKVM's setup network) and listed anything answering on .1 or .5 as a GLKVM. It is now swept only when the Mac is on that network.
- **Interfaces swept**: Scan swept VM bridges and Internet Sharing networks, and guessed at common subnets when it found none. It now sweeps only the Mac's own Ethernet and Wi-Fi (en*) networks.
- **Local Network**: the app did not declare its local network use or the Bonjour services it browses, which macOS 15 requires.
- **Duplicate results**: one KVM could be listed several times after a scan (two Bonjour services, a sweep hit, ports 443 and 80). Each host is now listed once.
- **Tailscale addresses**: a connect by a Tailscale address (100.x) or a full `*.ts.net` name failed with NSURLErrorDomain -1200: App Transport Security refused the device's self-signed certificate before Overlook's own check was asked. The Info.plist now names Tailscale's address ranges and `ts.net` as ATS exceptions, and the certificate pin (see Certificate trust) is the check there, as on the LAN.
- **Scan results**: Scan listed any host answering on the swept ports, such as a router or a NAS, and anything advertising a KVM Bonjour service. A host is now listed only when it answers as kvmd, and a sweep takes about 10 s instead of about a minute.
- **Linking an open device**: **Add address** on a device already open in another window left two windows connected to one device. That window now comes forward and the linking window disconnects.

#### Telemetry and UI

- **Latency**: the Connections panel pinged over a WebRTC data channel nothing on the device answers, so it read 0 forever.
- **ICE RTT**: the selected candidate pair was found by a selected flag libwebrtc never sets, so ICE RTT was always blank.
- **Stats re-render**: ~15 scalar stats published several times per second re-evaluated the whole view hierarchy and leaked SwiftUI observation state — 101% CPU, footprint climbing past 450 MB.
- **Status menu**: items auto-enabled, so Disconnect's isEnabled never took effect; the connection sink also read the connected device back from the manager before `@Published` had updated it, so the status line was one step stale.
- **Connect sheets**: Return did nothing in the Manual Connect and Password sheets.
- **Release builds**: hardened-runtime library validation rejected the vendor-signed WebRTC.framework, so any Release build signed without a Team ID died at launch with a dyld Team ID mismatch.
- **Scan cancellation**: a scan could not be cancelled, and results from an abandoned scan still landed in the device list.
- **Scan probes**: 64 concurrent probes tripped router rate limiting and starved the mDNS browsers; each dead address cost up to six HTTP timeouts.
- **OCR busy state**: an OCR that found no text left the busy state set.
- **Empty OCR result**: a drag over an area with no text opened an empty Recognized Text sheet. It now shows a "No text found" notice instead.
- **Disconnected title**: a disconnected window was titled "Overlook - Overlook / Disconnected". It now names the device chosen in that window ("Overlook - mdesktop / Disconnected"), or is just "Overlook" when none is.
- **Unused code**: removed `HardwareControlManager` and `ContentControlBar`, which nothing used.
- **Reading order**: Copy Text from Area copied pieces of text in the order Vision found them, splitting lines at wide gaps. Text is now copied top to bottom, left to right, one line per screen line.
- **Capture menu**: Save Screenshot and Start Recording were enabled without video, then showed a "No video" notice. They are now greyed out until the window's video is showing.
- **Quick screenshots**: two screenshots in the same second got the same name, and the second overwrote the first. The second is now saved as "(2)".
- **OCR hang**: detecting text could leave its caller waiting forever if the OCR manager went away mid-call.

---

## What devices are supported?

Overlook is built around GL.iNet’s GLKVM/Comet HTTP + WebRTC stack.

In code, devices are modeled as `KVMDevice` and discovered/managed by `KVMDeviceManager`.

If you have:

- GL.iNet Comet / GLKVM
- A GLKVM-compatible device exposing Janus signaling at `wss://<host>:<port>/janus/ws`

…Overlook is intended to work.

For now, it's only designed for local network use or direct IP connections (e.g. over VPN).

---

## Installation

### Requirements

- macOS 14+ (deployment target in project is macOS 14.0).
- Xcode (use the repository’s `Overlook.xcodeproj`).
- Network access to your KVM device.

### WebRTC dependency

Overlook uses the Swift Package:

- `https://github.com/stasel/WebRTC` (pinned in `Package.resolved`)

### Build

1. Open `Overlook.xcodeproj` in Xcode.
2. Select the `Overlook` scheme.
3. Build + Run.

Product → Test (`⌘U`) runs the unit tests in `OverlookTests`; from a shell,
`xcodebuild -project Overlook.xcodeproj -scheme Overlook -destination 'platform=macOS' test`.
The tests run inside the app and use scratch defaults suites and an in-memory keychain stand-in,
so they leave your saved devices, settings and keychain alone.

### Release builds and code signing

The embedded `WebRTC.framework` carries its publisher's code signature. The app is built with the
hardened runtime, whose library validation only accepts frameworks signed with the app's own
Team ID — so an archive signed without one (Xcode's "Sign to Run Locally" / ad-hoc, which is what
`DEVELOPMENT_TEAM = ""` gives you) used to die at launch with a dyld error ("mapping process and
mapped file (non-platform) have different Team IDs"). Xcode disables the hardened runtime for
ad-hoc *Debug* runs, which is why Build + Run never showed it.

`Overlook.entitlements` therefore carries `com.apple.security.cs.disable-library-validation`.
With a real Team ID (Developer ID export, as in `.github/workflows/release.yml`) Xcode re-signs the
framework and the exception is not needed, but it does no harm and notarization accepts it.

### Install a build in /Applications

`scripts/install-local.sh` builds the Release configuration, verifies the signature, quits any
running copy, and installs the app as `/Applications/Overlook.app` (pass another folder as the
first argument, e.g. `~/Applications`). The Xcode equivalent is Product → Archive, then
Distribute App → Custom → Copy App, and dragging the exported `Overlook.app` into Applications.

An ad-hoc signature changes with every build, so after each install the login keychain asks once
whether Overlook may read its saved device tokens and passwords — choose Always Allow. Setting a
Team under Signing & Capabilities gives the app a stable identity and ends the prompts.

---

## Quick Start (How to use Overlook)

### 1) Discover or add a device

Overlook finds KVMs by Bonjour and by sweeping the Mac's own Ethernet and Wi-Fi networks, and lists only hosts that answer as a GLKVM. You can also add one by address.

From the main window:

- Click **Scan** to search your network (click again to cancel).
- Or click **Manual Connect…** to enter a host name or IP address, with a port if it isn't 443.
- **Edit…** next to a saved device gives it a nickname and more addresses (a LAN address and a Tailscale name, say).

From the menu bar:

- Use the Overlook status item to scan and connect quickly.

### 2) Connect

Select a device, then click **Connect** (the last address used), or pick an address from **Connect ▾**.

On connect, Overlook will:

- Check the device's certificate. The first one seen is remembered; a different one later is refused with a warning.
- Sign in (a saved token or password, or the password prompt).
- Start WebRTC video (and audio, if on), and the keyboard and mouse link.
- If you connected through a new address whose certificate matches a saved device, ask "This is <device>": **Add address** or **Keep separate**.
- If the KVM's EDID was fitted for another Mac's screen, offer **Refit for this Mac**.

### 3) Control the remote machine

Once connected:

- Mouse movement, clicks, dragging, and scroll are forwarded.
- Keyboard is captured and forwarded.
- `⌘C` and `⌘V` go to the target. Overlook's own copy and paste are `⇧⌘C` and `⇧⌘V`. To send `⌘Tab`, `⌘Space` and Mission Control too, see "macOS shortcuts on the target".
- Standard UX flows like fullscreen work well for “monitor replacement” usage.

#### Full-screen controls

In full screen the video fills the screen below the notch, and the controls are out of sight. There are two ways to reach them:

- **With the pointer: push it to the top of the screen.** The menu bar, the title bar and the toolbar slide down together, over the video, as in Safari, Xcode or Finder. They stay while the pointer is on them, so the toolbar's buttons can be clicked, and slide away when it leaves. The toolbar takes no room from the video. (In relative mode, release a captured pointer with `⌃⌥` first.)
- **With the keyboard: press `⌃⌥⌘B`**, or choose **View › Show Full-Screen Controls**. A bar with the same controls (Connections, capture, OCR, the log and Settings) appears at the top of the screen, centered, just below the notch. Moving the pointer does not bring it up or take it away. It stays until you press `⌃⌥⌘B` again, press **Esc**, click anywhere off the bar (on the video, say), or leave full screen. Neither that Esc nor that click is sent to the target. While a menu from the bar is open, such as the record button's, Esc and a click close the menu and the bar stays. If the pointer is captured in relative mode, bringing up the bar releases it, so the bar can be clicked.

#### Fit this Mac

The KVM's panel › Video › EDID starts with **Fit this Mac**: **Full screen** (the screen below the notch) and **Maximized window**, each with the size and refresh it will send. **Fit using** picks how they're sized:

- **Points** (default): no scaling needed on the target, 60 Hz.
- **Pixels – Sharp**: Retina detail, at up to 30 Hz. Needs about 200% display scaling on the target.
- **Pixels – Smooth**: the largest size that runs at 60 Hz.

Sizes are worked out for the window's screen, as multiples of 16, with a thin black border for what's left over. Choosing one makes the target re-detect its display. When you connect from a Mac whose screen differs from the one the KVM was fitted for, Overlook offers **Refit for this Mac**.

#### When the target reboots

When the target stops sending a picture (a reboot, sleep, a cable pulled), Overlook keeps the session and shows **No Signal from Target**, and checks about once a second for the picture to come back.

To reach the BIOS or boot menu, click **Tap Del** on that popup (the arrow picks Del, F2, F10, F11, F12 or Esc), or use **Keyboard › Tap Boot Key**. Overlook taps the key four times a second for 15 seconds, with a countdown at the bottom of the video. Pressing any key, **Stop**, or **Keyboard › Stop Tapping** ends it early. The last key used is remembered per KVM.

#### View only

To watch a target without touching it, turn on **view only**: press `⇧⌘M`, choose **View › View Only**, or click the eye in the toolbar (between Connections and Fit window to guest). It is per window, and lit or checked while on, and the window title ends in " / View only".

- No key, click, scroll, paste, boot-key tap or Ctrl+Alt+Delete reaches the target. Turning it on releases anything held there and lets go of a captured pointer.
- Dragging on the video moves the window.
- Screenshots, recording, OCR selection and Copy Text from Area work as usual.
- Press `⇧⌘M` again, choose the menu item, or click the eye to send input again.
- Every new connection starts with input on. Reconnect keeps view only on.

#### Clean view

To share only the target's screen in a video meeting, turn on **clean view**: press `⌃⌘C` or choose **View › Clean View**. The title bar, the traffic lights, the toolbar and the window's shadow go, and the window is the video and nothing else. Nothing is drawn over it.

- The video stays where it was on screen, and the stream does not reconnect.
- Drag the top few points of the window to move it. Everything below that goes to the target as usual. Drag an edge to resize; the video keeps its shape.
- The window is still listed as "Overlook - *device*", so a meeting app's window picker finds it.
- Press `⌃⌘C` again or choose the menu item to leave. The window gets its old frame and chrome back; if you moved or resized it in clean view, the chrome comes back around the video where it is now.
- Clean view is not available in full screen, and entering full screen leaves it.

#### Window size

**Window › Window Size** sizes the window to the video: **0.5×**, **0.75×**, **1× pixel for pixel**, **1.5×**, **2×** and **Fit to Screen**.

- Each item shows the size the video gets, in points; the title bar and toolbar go on top. The size the window has now is checked.
- 1× is pixel for pixel: one pixel of the target's screen to one pixel of this Mac's, so on a Retina display a 1920 × 1080 target is 960 × 540 points. The other multiples are of that.
- **Fit to Screen** is the largest size at the video's shape that fits the screen (without the menu bar and Dock).
- A size that does not fit the screen is greyed out, marked "won't fit".
- The window keeps its top-left corner, and moves only as far as it must to stay on screen.
- Not available until there is video, or in full screen. In clean view the sizes are of the whole window.

#### Send Ctrl+Alt+Delete

**Keyboard › Send Ctrl+Alt+Delete** sends Ctrl+Alt+Delete to the target, for a Windows sign-in screen, say: Left Control, Left Alt and Delete (the forward delete key) go down in that order, are held briefly, and come up in reverse order, in line with every other key. It is greyed out unless the window is connected, and while it is view only. It has no shortcut.

### 4) More than one device

Each window is a console of its own. **File › New Window** (`⌘N`) opens another, disconnected, to connect to a second device. A device is open in one window at a time: connecting to one that is already open brings its window forward. Keyboard and mouse go only to the window in front, and switching windows releases anything held on the device you left. The Capture and View menus act on the window in front; the menu bar acts on the window you used last.

The menu bar menu lists every connected window under **Connected**, with a checkmark on the one it acts on and **● rec** after any that is recording; choosing another brings its window forward and makes it the one acted on. **Save Screenshot**, **Start/Stop Recording** and **Disconnect** *device* below the list act on that window only.

Closing a window disconnects it. If it is recording, Overlook asks first; stopping saves the recording so far.

Audio plays from the active window only (the one in front, or the one you used last) unless **Settings › Audio › Play audio from** is set to **All windows**. The setting is the same for every window and takes effect at once; the other windows stay connected, muted, and still record their audio. The microphone always goes to the active window only.

---

## OCR Copy Mode (Remote → Local)

### Enable OCR mode

You can enable OCR mode from:

- The main toolbar button (document/text icon).
- The full-screen toolbar or controls bar (see “Full-screen controls” above).
- **Edit › Toggle OCR Selection**, or `⇧⌘C` (also while keys are being sent to the target).
- The menu bar item's **Enable OCR**.

When OCR mode is enabled:

- Overlook captures video frames from the WebRTC stream.
- It periodically detects text regions and overlays bounding boxes.

### Select text

OCR selection supports two gestures:

- **Click:** OCR a small region around the click point.
- **Drag a rectangle:** OCR the selected region.

Overlook then shows a “Recognized Text” sheet where you can:

- Copy the recognized text to your macOS clipboard.
- Close the sheet.

If the area holds no text, a “No text found” notice appears in the bottom-right corner instead of the sheet.

### Notes / limitations

- OCR accuracy depends on resolution, compression, font size, and contrast.
- OCR is currently tuned for English but uses automatic language detection.
- OCR works even when the remote machine has no clipboard support.

## Copy Text from Area (one-shot OCR snippet)

For grabbing a few lines without turning OCR mode on: drag a box, and its text goes straight to your Mac clipboard.

### Start it

- Press `⇧⌘T` (also while keys are being sent to the target).
- Click the toolbar button with the text-viewfinder icon, next to the OCR selection button (also in the full-screen controls bar).
- Choose **Capture › Copy Text from Area**.

It is available while connected with video showing, and greyed out otherwise. Starting it turns OCR mode off and cancels a capture-region selection; any open side panel closes.

### Drag a box

- The video dims slightly and a hint at the top says “Drag over text to copy it · Esc to cancel”.
- Keyboard, mouse and scroll input to the target are paused from the moment it starts until you let go of the mouse button (or cancel), so the drag never reaches the remote machine.
- **Esc** cancels with no notice. So does starting it again (`⇧⌘T`, the toolbar button or the menu item) while the box is up.
- A click without a drag, or a box smaller than 8 × 8 video pixels, cancels quietly too.

### When you let go

- The dimming goes and input to the target resumes at once; the text is read from the newest video frame at the stream's full resolution.
- The text goes on your Mac clipboard as plain text, one line per line read (blank lines dropped).
- A notice in the bottom-right corner says **Copied N lines**, quotes the first line (cut short with “…” if it is long), and has a **Show text** link that opens the Recognized Text sheet with everything that was copied.
- If the box holds no text, the notice says **No text found** and your clipboard is left as it was. If recognition fails, the notice says **Text recognition failed** with the reason, and the clipboard is left as it was too.

---

## Clipboard Paste (Local → Remote)

### Paste with `⇧⌘V`

When connected:

- Press `⇧⌘V` on your Mac, or choose **Edit › Paste Clipboard to Target**.
- `⌘V` on its own goes to the remote as a keystroke, pasting the remote machine's own clipboard.
- Overlook reads your macOS clipboard and sends it to the remote machine via the device’s HID text entry API.

This is ideal for:

- Commands
- URLs
- Password manager output (use responsibly)
- Small scripts / config snippets

### Tips

- The device types the text at its own pace (a few milliseconds per key), so a long paste takes a while to arrive. Overlook sends it in parts of up to 512 characters, one after another, and a second `⇧⌘V` waits for the first to finish. Disconnecting stops a paste that is still being typed.
- Characters the target's keymap has no key for (emoji, for example) are skipped by the device.
- For best reliability, paste smaller chunks when interacting with BIOS/UEFI or slow boot environments.

---

## Keyboard shortcuts

Overlook includes a few “quality of life” shortcuts.

### In-session shortcuts (while keyboard capture is enabled)

- `⇧⌘C`: toggles OCR selection mode (so you can “copy” from the remote screen).
- `⇧⌘V`: pastes macOS clipboard to the remote.
- `⇧⌘S`: saves a screenshot.
- `⇧⌘R`: starts or stops a recording.
- `⇧⌘T`: copies the text in an area of the screen (drag a box; see “Copy Text from Area” above).
- `⌃⌥⌘B`: shows or hides the full-screen controls bar (see “Full-screen controls” above). Outside full screen it does nothing, but is still kept from the target.
- `⇧⌘M`: turns view only on (see “View only” above). With view only on, keys stay on the Mac, so `⇧⌘M` (the **View** menu's) turns it off again.
- `⌃⌘C`: turns clean view on or off (see “Clean view” above).
- `⌘Q`: quits Overlook (releases any held keys and hangs up first).
- `Esc`, only while the full-screen controls bar is showing: hides it, and is not sent to the target. Otherwise `Esc` goes to the target as usual.
- `⌃⌥`, only while the pointer is captured in relative mode: press and let go to release the pointer. A chord that starts with `⌃⌥`, such as `⌃⌥⌘B` or `⌃⌥←`, does not release it.

The letters are the ones your keyboard layout types, as in any Mac menu: on Dvorak `⇧⌘C` is the key that types C (the key a U.S. keyboard labels I), and on AZERTY `⌘Q` is the key that types Q. On "Dvorak – QWERTY ⌘" they are on the QWERTY keys, since that layout is QWERTY while `⌘` is held. On a layout without Latin letters (Russian, Greek) they follow the Latin layout you used last, as Mac menus do. Every other key reaches the target by its position, and the target applies its own layout.

Plain `⌘C` and `⌘V` are not on this list: they go to the target, so copy and paste work inside the remote machine.

The first nine are intercepted before they reach the target, so the target never receives them — on a Windows target that means Win+Shift+C, Win+Shift+V, Win+Shift+S (Snipping Tool), Win+Shift+R, Win+Shift+T, Ctrl+Alt+Win+B, Win+Shift+M, Ctrl+Win+C and Win+Q are not reachable through Overlook. (`⌃` and `⌥` of `⌃⌥⌘B` and `⌃` of `⌃⌘C` do reach the target, pressed and let go, as `⇧` does for the `⇧⌘` chords.) `⇧⌘C` and `⇧⌘V` are also the **Edit** menu's **Toggle OCR Selection** and **Paste Clipboard to Target**, `⇧⌘S`, `⇧⌘R` and `⇧⌘T` the **Capture** menu's shortcuts, `⌃⌥⌘B` the **View** menu's **Show Full-Screen Controls**, `⇧⌘M` its **View Only** and `⌃⌘C` its **Clean View**, so all eight work when keyboard capture is off as well. With keyboard capture off, `⌘C` and `⌘V` copy and paste in Overlook's own text fields as usual.

Each acts once per press: holding the keys down does not repeat it.

Each one needs exactly its own modifiers. With `⌥` or `⌃` also held (`⌃⇧⌘V`, `⌥⇧⌘C`, `⌥⇧⌘S`, `⌥⇧⌘T`), or `⇧` dropped from a `⇧⌘` chord (`⌘C`, `⌘V`, `⌘S`, `⌘T`), or added to `⌘Q` or `⌃⌥⌘B`, or `⌃` or `⌥` dropped from `⌃⌥⌘B` (`⌘B`, `⌥⌘B`, `⌃⌘B`), the keystroke goes to the target as usual. Caps Lock and Fn don't count either way.

### macOS shortcuts on the target

macOS acts on some shortcuts itself before any app sees them: `⌘Tab`, `⌘Space`, Mission Control (`⌃↑`, `⌃←`, `⌃→`) and the screenshot keys `⇧⌘3`, `⇧⌘4` and `⇧⌘5`, among others. To send those to the target as well, turn on **Settings › Input › Send macOS shortcuts to the target** (off by default).

- It needs **Accessibility access**. The same section shows **Allowed**, or **Not allowed** with a button that asks macOS and opens **System Settings › Privacy & Security › Accessibility**, where Overlook's switch is. The status is checked again whenever a window comes forward.
- It works only while keys are going to the target: a console window is in front, connected, not view only, and no panel or drag overlay is up. Otherwise macOS keeps its shortcuts as usual.
- Overlook's own shortcuts above still stay with Overlook, and `⌃⌥` still releases a captured pointer.
- The power button, Touch ID and password fields (secure input) can't be caught.

### Menu bar menu

Overlook has no global shortcuts: nothing it does is triggered by keys pressed while another app is in front. The menu bar item's menu (right-click the item) has **Quick Connect**, **Scan for Devices**, **Enable OCR** and the rest; choose them with the mouse. The key equivalents shown next to them (`⌘K` Quick Connect, `⇧⌘D` Scan for Devices, `⌘O` Enable OCR) only work while that menu is open.

Earlier versions had `⇧⌘V` (Quick Connect), `⇧⌘O` (OCR) and `⇧⌘D` (scan) as global shortcuts. They were removed because they could not stop the keystroke reaching the app in front, so they fired alongside that app's own shortcuts.

---

## Settings

Settings are in two places:

- **Overlook › Settings…** (`⌘,`): this Mac's settings, the same for every window.
- **The KVM's panel** (the toolbar's gear): the device's own settings, read from and written to the KVM, aligned with GLKVM's web UI (`Overlook/WebUISettingsPanel.swift`).

### This Mac (Overlook › Settings…)

#### General

- App appearance.
- **Wake the target's display when connecting**: one Shift press after each connect. Off by default.

#### Audio

- Audio output toggle.
- **Play audio from**: the active window only (default) or all windows. Takes effect at once.
- Microphone toggle.

These, and the device choices below, are app-wide: every window's Settings shows and uses the same values.

**Important:** the UI indicates reconnect is required for audio/mic changes.

Playback and capture always go through Overlook's own CoreAudio device (`WebRTCAudioDevice`), bound to the chosen devices or, with **System Default**, to the defaults at connect time. A default that changes mid-session (headphones plugged in) is followed with an automatic reconnect.

#### Capture

- **Screenshots** / **Recordings** folders: where files are saved (`~/Pictures/Overlook`, `~/Movies/Overlook` by default). Click the path to open it.
- **Video codec**: H.264 (plays everywhere) or HEVC (smaller files). Applies to the next recording; audio is always AAC.
- What a recording keeps is chosen from the record button's menu (or Capture → Record): video and audio, video only, or audio only. A recording asked to include audio while Audio is off falls back to video only and says so.
- **Capture region**: the current region's size in guest pixels with **Clear**, or **Select…** to draw one; **Outline the region on the video** hides or shows the dashed outline. The region is kept as a fraction of the guest screen, so a guest that changes resolution keeps the same portion; crops are snapped to even pixel edges and are at least 16 × 16.

#### Input

- **Relative mode on this Mac** (see Mouse below):
  - **Local sensitivity** scales movement before it is sent. At 1.00× the remote cursor travels the same on-screen distance your local cursor would have, regardless of window size.
  - **Unaccelerated input (experimental)** sends raw pointer counts instead of macOS-accelerated movement, which avoids double acceleration when the target OS also accelerates the mouse. Turn off "Enhance pointer precision" (Windows) on the target for the most predictable result.
- **macOS shortcuts**: send `⌘Tab`, `⌘Space` and Mission Control to the target; needs Accessibility (see "macOS shortcuts on the target").
- The list of Overlook's shortcuts.

#### Network

- **Video and audio addresses**: the chosen network only (default) or all addresses.

### The KVM (its panel)

#### Video

- **Mode**: video processing mode (low-latency oriented).
- **Quality Presets**:
  - Low: `h264_bitrate=500`, `h264_gop=30`, `stream_quality=0`
  - Medium: `h264_bitrate=2000`, `h264_gop=30`, `stream_quality=1`
  - High: `h264_bitrate=5000`, `h264_gop=60`, `stream_quality=2`
  - Ultra-high: `h264_bitrate=8000`, `h264_gop=60`, `stream_quality=3`
  - Lossless: `h264_bitrate=20000`, `h264_gop=60`, `stream_quality=4`
  - Custom: unlocks the advanced streamer controls
  - When the device's current EDID is the 4K preset, every preset sends half the GOP (30 → 15, 60 → 30), as the GLKVM web UI does. The bitrate is unchanged.
  - A device whose stored `stream_quality` is the web UI's Auto (5) shows Custom; Overlook does not offer Auto.

- **EDID**:
  - Pick from known-good EDID presets.
  - Or a **Fit this Mac** entry (see Quick Start › Fit this Mac).
  - Or choose “Custom” and paste your own EDID blob.

#### Mouse

- The KVM's mouse mode, the jiggler, mouse polling, sensitivity, scroll rate and direction.

The device's **Mouse mode** (Absolute / Relative) is read from the KVM on connect, whenever input capture resumes, and when the device reports a HID state change. The active mode is shown at the end of the window title.

- **Absolute** (default): the remote cursor follows your local cursor's position over the video. This only works when the KVM's HDMI input is the target's *only* display — with an extended desktop, absolute coordinates span every display and the cursor lands off-screen.
- **Relative**: works like a VM console. **Click the video to capture the pointer** — the local cursor is hidden and frozen while movement, clicks and scrolling go to the remote. **Press and let go of ⌃⌥ (Control+Option) to release.** The release happens as you let go, so a chord that starts with ⌃⌥ (`⌃⌥⌘B`, or `⌃⌥←` for the target) does not release the pointer. The pointer is also released when the window loses focus or an overlay opens.
  - **Local sensitivity** and **Unaccelerated input** for relative mode are this Mac's settings: see **Input** above.

#### Keyboard

- The keymap Overlook's paste types with.

#### Advanced

- Reset KVM.

---

## Troubleshooting

### “I can’t find my device when scanning”

- Make sure your Mac is on the same network as the KVM.
- Try **Manual Connect…** with the host/IP and port.
- Some networks block mDNS; Overlook also does a best-effort port scan and probes common targets.

### “WebRTC connects but video is blank / unstable”

- Confirm the device’s WebUI works.
- Try toggling reconnect.
- Check the window title stats (bitrate/fps) to confirm frames are arriving.

### “OCR doesn’t detect text”

- Increase stream quality (higher bitrate helps OCR).
- Make the text larger on the remote side.
- Avoid heavy compression artifacts (try High/Ultra-high/Lossless).

### “In relative mode the cursor drifts, stalls, or moves the wrong way”

- Check the window title says **Mouse: Relative**. If it says Absolute, Overlook has not picked up the device setting yet — open Settings once, or disconnect and reconnect.
- Click the video to capture the pointer; movement is only forwarded while captured.
- Disable pointer acceleration on the target (Windows: “Enhance pointer precision”), then tune **Local sensitivity**.

### “Paste doesn’t work”

- Ensure you’re connected.
- Ensure input capture is active.
- Confirm the remote cursor focuses a text field.

---

## Development notes

### Project structure

- `Overlook/ContentView.swift`
  - Main app UI and fullscreen experience.
- `Overlook/VideoSurfaceView.swift`
  - Hosts the WebRTC video view.
  - Routes mouse/scroll events.
  - Implements OCR selection gestures.
- `Overlook/WebRTCManager.swift`
  - WebRTC peer connection + Janus signaling.
  - Receiver stats collection.
  - Optional audio/mic track.
- `Overlook/InputManager.swift`
  - Keyboard/mouse capture.
  - Local→remote paste (`⇧⌘V`), queued through `RemotePaste.swift`.
  - HID transport via WebSocket to the device.
- `Overlook/RemotePaste.swift`
  - Splits a paste into parts the device's `hid/print` types one request at a time, and runs pastes one after another.
- `Overlook/OCRManager.swift` + `Overlook/OCRViews.swift`
  - Apple Vision OCR pipeline.
  - Text region overlay + “Recognized Text” sheet.
- `Overlook/GLKVMClient.swift`
  - Device HTTP APIs (streamer params, system config, EDID, HID print, etc.).
- `Overlook/ConsoleSession.swift`
  - Everything one console window drives: its connection, stream, input, OCR, capture and panels, and the one connect/disconnect path the window and the menu bar share.
- `Overlook/SessionRegistry.swift`
  - Every window's session, which one is active (the key window's, or the last one key), one window per device, and quitting.
- `Overlook/ConsoleWindow.swift`
  - A console window's root view and its hookup to the session and registry, including the question before closing a window that is recording.
- `Overlook/AudioPreferences.swift`
  - The audio settings every window shares, and which windows play their audio and which one sends the microphone (`AudioRoute`, `SessionAudioRouter`).
- `Overlook/WindowDelegateInterposer.swift`
  - The one stand-in in front of a console window's SwiftUI delegate, which the close handling and the aspect-ratio and fullscreen handling register with.
- `Overlook/InputFocusGate.swift`
  - Which keyboard and mouse events a session may send: only its own window's, only while that window is key.
- `Overlook/SessionConnection.swift`
  - A session's connection to one device: authentication, connect and disconnect.
- `Overlook/KVMDeviceManager.swift`
  - The device catalog shared by every session: discovery and saved devices.
- `Overlook/MenuBarAgent.swift`
  - Menu bar UI + quick actions.
- `Overlook/StatusMenuModel.swift`
  - What the menu bar menu lists about the windows (connected sessions, the active one, recording) and its action labels, kept current from the registry.
- `Overlook/MediaCaptureHub.swift`, `Overlook/SessionRecorder.swift`, `Overlook/CaptureManager.swift`, `Overlook/CaptureViews.swift`
  - Screenshots and recordings. `MediaCaptureHub` is where decoded frames (`WebRTCManager.renderFrame`) and playout PCM (`WebRTCAudioDevice`) are handed over, and holds `CaptureRegionGeometry` / `FrameCropper` (region → even-aligned pixel rect; per-frame NV12/BGRA plane copy into a pooled buffer); `SessionRecorder` muxes them with `AVAssetWriter`, cropping to the region it was started with; `CaptureManager` owns the UI state (including the session-only capture region), folders and file names; `CaptureViews` has the toolbar controls, the region selection overlay and outline, the Capture menu and the settings section. The drag itself lives in `VideoSurfaceView`, next to the OCR drag.

### Security notes

- Device certificates are pinned on first use, like SSH host keys: the first certificate a device presents is recorded, and later connections must match it. If it changes (for example after a factory reset) Overlook refuses to connect until you accept the new certificate from the prompt or **Forget** the device. Certificates that pass normal system trust are accepted without pinning. Ports 80/8080 use plain HTTP and are not protected.
- Device auth tokens are stored in your login keychain (one item per device, service `com.rcawston.Overlook.kvm-auth-token`), not in preferences; tokens saved by earlier versions are moved there on first launch. Treat them like passwords. Ad-hoc signed development builds may prompt for keychain access after a rebuild — choose Always Allow.
- **Save password for this device** (offered wherever a password is entered) keeps the password in the keychain too (service `com.rcawston.Overlook.kvm-password`) and uses it to log back in when the device's token expires. A saved password the device rejects is deleted so you are prompted again. Forgetting a device removes its token, password and pinned certificate.

---

## License

This project is licensed under the **GNU General Public License v3.0**.

See [`LICENSE.md`](./LICENSE.MD).
