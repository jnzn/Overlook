# jnzn/Overlook

Personal fork of Overlook, based on [locnar/Overlook](https://github.com/locnar/Overlook)
and tracking [rcawston/Overlook](https://github.com/rcawston/Overlook).

## Remotes

| Remote     | Repo                | Role                                   |
|------------|---------------------|----------------------------------------|
| `origin`   | jnzn/Overlook       | this fork                              |
| `locnar`   | locnar/Overlook     | base: session/multi-window rewrite     |
| `upstream` | rcawston/Overlook   | original project                       |

Pull new work from either source:

```sh
git fetch locnar upstream
git merge locnar/main
git merge upstream/main
```

## Merge of upstream (2026-11-23)

`upstream/main` (b6c173b) was merged into locnar's `main` (as of 2026-11-11).
Every conflict was resolved to locnar's side, so the code is identical to
locnar's. The merge records upstream's history, so later merges bring in only
newer upstream commits.

Upstream commits covered by locnar's own implementation:

- Release held keys and mouse buttons (d83b299): locnar releases held HID input
  on focus loss, capture stop, disconnect and quit.
- Store device session tokens in the Keychain (3f06735): locnar's
  `KeychainTokenStore` and `DevicePasswordStore`.
- Send long pastes in sequential chunks (bc539b6): locnar's `RemotePaste`.
- App icon (7caba1e): locnar's own icon kept.

## Sync of 2026-12-05

`locnar/main` (85b0709, 79 commits) merged with no conflicts. Then
`upstream/main` (ee64355, 31 commits) was merged with every conflict resolved
to locnar's side again. Upstream's changes that locnar's own code already
covers: clean view (⌃⌘C), view only with window dragging, certificate pinning
on first use, saved device passwords, rebuilding the HID socket after a drop,
Tailscale through ATS, Return/Escape on connect sheets, and keeping a fitted
window on screen.

Ported by hand after the merge (one commit on top):

- **Keyboard actions** (upstream PR #14, `RemoteKeyboardShortcuts.swift`):
  shortcuts of your own for Insert, Ctrl+Alt+Delete and paste. Unlike
  upstream, no action has a default (upstream sets ⌘V for paste; locnar keeps
  ⌘V for the target), the shortcuts live in `InputPreferences` and sync, and
  Overlook's own chords (`InputManager.InterceptedChord`) are reserved.

## To port from upstream (not in locnar)

Port these only with Xcode available to build and test them.

- [x] **Window Size menu** (a0d1c0b, upstream PR #18): locnar added its own
      (2607634, Window › Window Size, 0.5× to 2× and Fit to Screen).
- [ ] **Per-device paste keyboard layout** (dd95752, upstream PR #13): a
      Settings picker that overrides the keymap used for ⌘V paste. locnar
      still uses the KVM's own configured keymap (`RemotePaste.swift`), which
      its KVM settings panel can change.
- [x] **Paste Failed alert** (part of dd95752): locnar reports a failed paste
      as a macOS notification instead (`Notifications.swift`, typing failed).

## Build

Built on the Mac Studio (full Xcode) in the non-iCloud checkout `~/code/Overlook`,
signed with the self-signed **MacParakeet PDX** identity (no Apple Team ID) and
given its own bundle ID so it does not share Keychain items or TCC grants with
the notarized upstream app. Signing settings go on the command line because the
target sets `CODE_SIGN_STYLE = Automatic`, which would override an xcconfig.

```sh
ssh macstudio
cd ~/code/Overlook && git pull
xcodebuild -project Overlook.xcodeproj -scheme Overlook \
  -configuration Release -derivedDataPath build/release -quiet build \
  CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=MacParakeet PDX" \
  DEVELOPMENT_TEAM= PRODUCT_BUNDLE_IDENTIFIER=com.jnzn.Overlook \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
ditto -c -k --keepParent \
  build/release/Build/Products/Release/Overlook.app ~/Desktop/Overlook.zip
```

Then on the laptop:

```sh
scp macstudio:Desktop/Overlook.zip /tmp/
rm -rf /Applications/Overlook.app
ditto -x -k /tmp/Overlook.zip /Applications/
```

The fork is installed in `/Applications`. The notarized upstream v1.0.0 was
removed on 2026-12-05; re-download it from rcawston/Overlook releases if needed.

## App icon (2026-12-05)

The fork has its own icon (a screen with a lens, dark tile, cyan), so it is
easy to tell from the notarized upstream app in the Dock. The tile was cut out
of a 1024 px render onto a transparent canvas at the macOS grid (824 px tile,
100 px margin, soft shadow) and exported at every size in
`Overlook/Assets.xcassets/AppIcon.appiconset`.

## Fingerbot and No Signal on connect (2026-12-30)

- **Power › Press Power Button…** and the same button on the video's overlay (Connecting, Connection Lost, No Signal)
  press GL.iNet's Fingerbot (`POST api/fingerbot/click`), with the press time
  and strength set in the KVM's web page. Shown while the KVM reports its
  Fingerbot dongle; asks first; off in view only.
- Connecting to a KVM whose target is off now says No Signal after 5 seconds.
  It stayed on "Connecting…" because the check ran only once ICE had connected.
- Settings › Fingerbot strength is Lightly or Firmly, the two values kvmd takes.
- No Signal goes by `streamer.hdmi.signal` and `source.real_resolution`, as the
  KVM's web page does: `source.online` stays true with the target off.

## From locnar (2026-12-30)

Cherry-picked: the sound button (92749ec), no video after a Disconnect during a
connect (0f0291c), and Send Alt+Tab, Windows Key, Caps Lock and the KVM's
shortcuts (56d1f5a). Not taken: 18d1b9c, ca5c903 and a8ee2fb, which come from
this fork, and c3bb58e, whose install script wants an Apple developer Team.

A 1Password sign-in waits 10 seconds for `op`, not 90, before Overlook asks for
the password itself.
