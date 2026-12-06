# Upgrade19 fixtures

What Dusk 1.9.4 (`b8510f4b`) left on a device, for the upgrade tests of the
equal-accounts change (plan §8.3). Written by `scripts/upgrade19/rig.py
fixture`; never edit by hand, regenerate. Every file passed
`scripts/upgrade19/check_fixtures.py`, which refuses credentials and real
addresses.

The file name is `Upgrade19-<variant>-<platform>-<part>.json`. Fixture files
are copied flat into the test bundles, so every name here starts with
`Upgrade19-`.

## Variants

| Variant | State at the update |
| --- | --- |
| a | Signed in, no Plex Home. |
| b | Plex Home, automatic sign-in on, a non-owner member active and remembered. |
| c | Plex Home, automatic sign-in off; Dusk shows the picker at launch. |
| d | Same data as a; the first launch after the update is offline. |
| e | Plex Home; member B has 1.9 data (downloads, IPTV source, pin) and is not active at the update. |

Platforms: `iphone`, `ipad`, `tv`. Apple TV has no downloads, so its
variants have no `downloads` part.

## Provenance

`expect.json` says where a fixture came from:

- `mock`: 1.9 signed in to the rig's mock plex.tv (`scripts/upgrade19/home_mock.py`),
  a Plex Home with three members: `rigowner` (owner), `rigbee` (PIN 1234) and
  `rigcee`. The tokens are placeholders. b, c and e are mock until a real
  Plex Home test account exists; the rig runs them unchanged against one.
- `real`: 1.9 signed in to a real Plex account. Account, member, server and
  client names are replaced with the pseudonyms `u19account`, `u19member`,
  `u19user`, `u19server1…`, `U19-CLIENT-IDENTIFIER`; tokens with
  `<redacted>`, host names with `u19-host.example.invalid` and IP addresses
  with `203.0.113.19`. On Apple TV the account token and the IPTV source
  came from the iPad's 1.9, stored as 1.9 stores them, because plex.tv/link
  did not complete there; `note` in `expect.json` says so.

## Parts

- `defaults.json`: the app's UserDefaults, one entry per key. Every value
  carries its plist type: `{"bool": true}`, `{"int": 3}`, `{"real": 1.5}`,
  `{"string": "de"}`, `{"date": "…"}`, `{"array": […]}`, `{"dict": {…}}`.
  `Data` that holds JSON is `{"data": <parsed JSON>, "encoding": "json"}`;
  feed it back with `JSONSerialization` (the tests compare decoded values, as
  the G4 fixtures do, not bytes). Other `Data` is
  `{"data": null, "encoding": "binary", "base64": "…"}`.
- `keychain.json`: the app's Keychain items as `service`, `account` and value
  `length`. Never the value. A test writes a placeholder of its own in each
  listed slot.
- `files.json`: every file in the app container (paths relative to it) with
  its size. Downloaded media is a few bytes of placeholder.
- `downloads.json`, `playback-sync.json`: the files of the same name 1.9
  wrote under `Library/Application Support/Dusk`, as written.
- `expect.json`:
  - `build`: the 1.9 commit.
  - `scope`: the profile scope 1.9 derived at the update
    (`activeHomeUser.uuid ?? currentUser.uuid ?? primaryProfileID`).
  - `primaryProfileID`, `automaticSignIn`, `homeMigrationCompleted`: the
    matching defaults, for convenience.
  - `scopesWithData`: every scope that owns a scoped key or record.
  - `keychainAccounts`: the Keychain accounts present.
  - `reference`: what today's main changed when it ran over this state
    before any equal-accounts package (see below).

## The reference run

For each variant the rig installed main (`e6354bdc`) over a copy of the 1.9
simulator, launched it, and compared. `reference.diff` lists per part what was
added, removed, changed (field level), re-encoded (same parsed value, new
bytes) or volatile (timestamps). Volatile and re-encoded entries also show
when 1.9 is relaunched over itself.

Known differences before any package:

- when main rewrites `downloads.json` it leaves out the zero
  `autoRetryCount` field 1.9 wrote; it decodes to the same records. (Seen in
  the rig's dry run; none of the reference runs rewrote the file.)
- main adds the Add Server row to Settings › Libraries › Server Priority.

Anything else in a later run is a change made by the package under test.
