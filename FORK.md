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

## To port from upstream (not in locnar)

Port these only with Xcode available to build and test them.

- [ ] **Window Size menu** (a0d1c0b, upstream PR #18): presets relative to the
      video size. Upstream's `WindowSizeMenu.swift` assumes one window; locnar
      has a `ConsoleSession` per window and its own `fitWindowToGuest()`.
- [ ] **Per-device paste keyboard layout** (dd95752, upstream PR #13): a
      Settings picker that overrides the keymap used for ⌘V paste. locnar
      currently uses the KVM's own configured keymap (`RemotePaste.swift`).
- [ ] **Paste Failed alert** (part of dd95752): shows the error when a paste fails.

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
rm -rf ~/Applications/Overlook.app
ditto -x -k /tmp/Overlook.zip ~/Applications/
```

The notarized upstream v1.0.0 stays in `/Applications` as a fallback.
