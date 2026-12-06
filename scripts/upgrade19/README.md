# 1.9 upgrade rig

Produces the inputs of the equal-accounts upgrade check (plan §8.3, package
EA-T0). The rig:

- builds Dusk 1.9.4 and today's main for the simulators;
- brings 1.9 into each of the five upgrade states on iPhone, iPad and Apple TV;
- keeps those simulators as reusable clones;
- installs another build over a throwaway copy of a clone and reports what
  changed;
- writes the stripped fixtures in `DuskTests/Fixtures/Upgrade19` (format:
  `Upgrade19-README.md` there).

Everything runs in simulators. Nothing launches on the Mac.

## Files

| File | What it is |
| --- | --- |
| `rig.py` | The command line. `rig.py -h` and `rig.py <command> -h`. |
| `home_mock.py` | plex.tv and PMS mock (`scripts/parity/parity_mock.py`) with a three-member Plex Home: `rigowner`, `rigbee` (PIN 1234), `rigcee`. Switch, PIN check and per-token `/api/v2/user` are real. |
| `keychain_dump.m` | Injected into Dusk at launch: prints service, account, length and SHA-256 of every Keychain item (never a value), then exits before any app code runs. |
| `check_fixtures.py` | Refuses fixture files with a token, a `plex.direct` host, a real address or e-mail, or any captured Keychain value (compared by hash). |
| `driver/` | XCUITest command-file driver (`rig.py ui`). Attaches to the running Dusk and never launches it. |

## Where things live

Not in the repository, because clones and captures of a real sign-in hold a
real token:

- `$DUSK_UPGRADE19_HOME` (default `~/.cache/dusk-upgrade19`): build
  worktrees and derived data, `state.json` (named simulators, marked
  "before" captures), logs, driver command directories, plex.tv/link codes.
- `$DUSK_UPGRADE19_QA` (default `~/dusk-qa/equal-accounts/EA-T0`):
  `<variant>/<platform>/before` and `after-<build>-<time>` captures, with
  screenshots, `diff.md`, `diff.json` and side-by-side `compare/` images.

Simulators are named `Dusk U19 <name>`. The kept ones are
`<variant>-<platform>` (for example `b-tv`) and `base-<platform>`.

## Procedure

```sh
R=scripts/upgrade19/rig.py
$R build 1.9 --ref origin/release/1.9
$R build main --ref origin/main          # or any branch under test
```

### Mock Home variants (b, c, e)

```sh
$R mock start home; $R mock start iptv
$R sim create b-iphone iphone
$R install b-iphone 1.9
$R driver start b-iphone
$R seed-mock b-iphone b        # pick members, seed downloads, IPTV, pin, settings
$R finish b-iphone --variant b --mock home --note "…"   # before shots, capture, mark
$R upgrade b-iphone main --variant b --mock home --shots
```

`seed-mock` does what a person would do in 1.9, in 1.9's own UI:

- **b**: picks Rig Cee with Remember on.
- **c**: picks Rig Cee with Remember off and automatic sign-in off.
- **e**: signs in as Rig Bee with the PIN and seeds that profile, then
  switches to Rig Cee and seeds it.

What a member gets:

- iPhone and iPad: downloads, an IPTV source and a pinned playlist.
- Apple TV: no downloads. It pins through a long-press menu the driver
  cannot reach, so the rig writes the exact bytes 1.9 wrote for the same pin
  on iPhone.
- Every platform: `seed-defaults` writes five changed settings and a
  remembered show track (the G4 fixture bytes). On a real account this is
  the only way to set them without playback, which would also tell the
  server.

### Real-account variants (a, d)

```sh
$R sim create base-iphone iphone; $R install base-iphone 1.9; $R driver start base-iphone
$R signin base-iphone base-ipad base-tv --append /tmp/plexlink-codes.txt
```

`signin` starts 1.9's plex.tv sign-in and prints the four-character code.
Someone approves it at plex.tv/link within about two minutes; after that
1.9 gives up and a new code is needed.

On the Apple TV simulator plex.tv/link did not complete (2026-12-06): the
page reported the code as linked, but 1.9's poll of the PIN never returned
a token. Every response stayed the size of an unlinked PIN for the whole
two minutes, while the same flow worked on iPhone and iPad. `copy-token`
gives a simulator the account token another simulator holds, stored the way
1.9 stores a completed sign-in:

```sh
$R copy-token base-ipad base-tv                                   # PlexAuthToken
$R copy-token base-ipad base-tv --account IPTVSourceHeaderValues  # with the IPTV source below
```

The value passes through one 0600 file under `$DUSK_UPGRADE19_HOME/secret`,
deleted at once.

The tvOS driver cannot type into 1.9's text-entry alerts (the Home PIN
keypad works, by focus). So the Apple TV's IPTV source is
the iPad's: its `IPTVSources.<scope>` bytes and its header Keychain item,
both as 1.9 wrote them for the same account.

Seed only what stays on the device:

- Original-quality downloads (converted quality creates a queue on the
  server).
- An IPTV source.
- A pin.
- `seed-defaults`.

Do not play anything, rate, or change the watchlist or Home.

Then clone the base into `a-<platform>` and `d-<platform>`:

```sh
$R sim clone base-iphone a-iphone
$R finish a-iphone --variant a --note "…"
$R upgrade a-iphone main --variant a --shots
$R upgrade d-iphone main --variant d --offline --shots    # -DuskDebugNetwork offline
```

### Fixtures

```sh
$R fixture ~/dusk-qa/equal-accounts/EA-T0/b/iphone/before --variant b --provenance mock \
    --reference ~/dusk-qa/equal-accounts/EA-T0/b/iphone/after-main-<time>
scripts/upgrade19/check_fixtures.py
```

`fixture` always runs the check and deletes what it wrote if the check
fails. For `--provenance real` it first replaces names, tokens and addresses
(see the fixture README).

## Reading a diff

`upgrade` compares the clone's marked "before" with the state after the new
build's first launch. For each of defaults, Keychain and files it reports:

- **added / removed**;
- **changed**, with field-level paths inside JSON values;
- **re-encoded**: the bytes changed, the parsed value did not;
- **volatile**: timestamps that move on every launch.

It also records what the UI did ("profile picker at launch") and the
percentage of pixels that differ on each screenshot.

To tell build changes from launch noise, run the old build over its own
clone first (`upgrade e-iphone 1.9 …`), then pass that run as `--before`
to the new build's upgrade. Relaunching 1.9 over itself:

- re-encodes `PlexActiveHomeUserData`, `PlexServerSnapshots` and
  `siriPlaylistCatalog`;
- moves `SKTransactionUpdatesLastChecked` and the catalogues' `refreshedAt`
  and `updatedAt`.

## Findings of the reference run (main e6354bdc over 1.9.4 b8510f4b)

**b, c and e (mock Home) on iPhone, iPad and Apple TV:** no data or Keychain
change beyond the noise above.

UI behaviour is the same as 1.9:

- b opens on the remembered member;
- c shows the picker at launch;
- in e, Rig Bee's downloads and IPTV source are there after picking Bee
  with the PIN.

Screenshots differ in under 0.3 % of pixels: clock text in the guide, and
the new Add Server row on Server Priority.

**a (real account, no Plex Home) on iPhone, iPad and Apple TV**, against a
1.9 relaunch: no data or Keychain change beyond the noise above. The one
Home screenshot difference is the hero carousel showing another page.

**d (offline first launch) on iPhone and iPad**, against a 1.9 offline
relaunch:
- no data or Keychain change;
- main shows the same "Offline / blocked" Home with the Home, Downloads
  and Settings tabs as 1.9 (Live TV is not reachable offline in either).

**d on Apple TV**, against a 1.9 offline relaunch: no data or Keychain
change. tvOS has no downloads to fall back on, so both builds open on the
same "Couldn't Load Plex" screen with Retry and Sign Out (identical launch
screenshots) and no tabs. The rig takes no other screenshots there; pressing
Menu on that screen would leave Dusk.

**Two known differences:**

- When main rewrites `downloads.json`, it leaves out 1.9's zero
  `autoRetryCount` field. The records decode the same. This was seen in
  the dry run.
- main adds the Add Server row under Settings › Libraries › Server Priority.

## Open

- b, c and e have run only against the mock. They need a real Plex Home
  test account and run unchanged once one exists. Pass `--mock`-free
  commands and pick that account's member names with `pick`.
- The real account has no playlist, so a and d carry no pin. The mock
  variants cover pins.
