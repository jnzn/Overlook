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

Needs the full Xcode app (not only the Command Line Tools).

```sh
scripts/install-local.sh ~/Applications
```

Pass `~/Applications` so the notarized upstream build in `/Applications`
stays as a fallback.
