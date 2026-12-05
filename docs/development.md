# Development

Run the commands below from the repository root.

## Testing

```bash
tests/run_tests.sh
```

One script runs every suite: the generated tables, the flash script's
clock step, the C and C++ firmware tests, the render checks, the Mac app's
tests and the phone app's (`flutter test`). A suite that cannot run here
(no Adafruit GFX fonts for the render checks, no `flutter` on the `PATH`)
prints a `SKIP` line, and the skips are listed again at the end, so a
missing suite is never mistaken for a pass. `ORECCHINO_SKIP="render app
mobile"` skips suites on purpose. Test binaries go in a private temporary
directory, so two runs at once cannot overwrite each other's.

[GitHub Actions](../.github/workflows/ci.yml) runs the host firmware tests,
compiles the board sketches, tests and packages the macOS app, runs the
Windows Go tests and starts the WebView2 app in simulation mode. The Flutter
checks include analysis, tests, a Windows Android release build with a
temporary key, and an unsigned native iOS release build. Host suites that
run in their own jobs are skipped in `tests/run_tests.sh`; any unexpected
skip fails CI.

Run the Windows Go tests locally from the repository root with
`cd app-windows && go test -mod=vendor ./...`. The apps share scenario files
under [`tests/vectors/`](../tests/vectors/) for traffic, Droneguide and the
receiver protocol. These include the inclusive Droneguide altitude ceiling,
expired activity data and heartbeats from old and new firmware.

The T5 flash script's clock step is tested against a fake board on a
pseudo-terminal (`tests/flash_clock_test.sh`): every answer the firmware
can give, a slow boot, a lost command, and `Ctrl-C`, `Ctrl-\`, TERM and
HUP mid-step, none of which may leave a reader on the port.

The T5's GPS parser (`firmware/orecchino_t5epd/t5_nmea.h`) is checked on
the host (`tests/t5_gps_test.cpp`): a module still searching sends
sentences with no fix and a placeholder date (1980, read as 2080), and
none of that may reach the position or the clock; a sentence with a fix
gives both; and the clock refuses any year before 2024 or more than
twenty years past the firmware's build year.

The fuel-gauge code runs against simulated chips (`tests/gauge_test.cpp`).
The simulated BQ27220 reproduces what the T5's real one does: a reset that
lands seconds after the command, and data that reads back as junk for
seconds after the gauge re-initialises. The tests pin the exact bytes of a
data-memory write. They also check that a gauge already holding the
profile is never written, and that no failure leaves it unsealed or stuck
in configuration mode, where it stops counting. The simulated BQ25896
charger resets every register when its watchdog expires, as the real one
does, which is why the charge current is set with the watchdog off; the
tests also pin the `gauge` reply line.

Every receiver shares one Remote ID decoder (`firmware/common/odid_decode.h`,
with `gb46750_decode.h` for GB 46750-2025) and one radio core
(`rx_core.h`, `tracker.h`); the transmitters share `tx_core.h`. The
decoder is tested on the host against real over-the-air captures from the
official OpenDroneID reference tools, a real DJI beacon, and a real GB
46750-2025 packet. The make/model tables in `firmware/common/uas_models.h`
and the app are generated from `tools/uas_models.json` by
`tools/gen_uas_models.py`, and the suite fails if they drift. The cores are tested
on the host too, against the shims in `tests/host_shim`: one aircraft staying
one contact across its Wi-Fi and BLE addresses, Authentication pages
assembled across frames, the beacon's format variants reaching the encoder,
the transmitter's off switches actually silencing its BLE advertising
sets, its schedule replayed as a receiver sees it (every path, with three
advertising sets or two, meets F3411-22a's Location and static-message
rates; SLOW sends once every 5 s) and its refused frames counted and
reported, the JSON writer's numbers
against printf's, repeated frames reported once a second, and the match
log recording expired and evicted contacts, surviving a save and reload,
and answering `log_get` and `log_clear`, the incremental sync (`since`,
`next`, `oldest`, live contacts, a cleared log), the saved home, the output
routing (replies to the asking link only, the live feed to BLE only when
asked, over-long lines dropped whole) and the BLE link's contract against
a fake transport. The ADS-B traffic rules (`tests/traffic_test.cpp`) run
every shared vector in `tests/vectors/traffic/` through the firmware's own
parser — the Mac and phone apps run the same files — and the T5's Wi-Fi
(`tests/net_test.cpp`) runs the real `net_sync.h` state machine on a fake
radio, clock and fetcher (sync windows, join failures and back-off, STAY
mode, the `wifi_*` commands and who may send them), and the parsers on
recorded FAA and adsb.lol answers in `tests/vectors/net/`. The map tiles
have two more: `tests/tile_plan_test.cpp` (the circle of tiles, the flash
budget and shrinking, eviction, a sync stopping at the reserve) and
`tests/tile_image_test.cpp` (the vendored JPEGDEC decoding a synthetic
dark-grey tile to grey and RGB565, the format check that refuses
placeholder PNGs, and the T5's re-toning; `TILE_IMAGE_DIR=<dir of .jpg>`
decodes real tiles too).

The T5 board's drawing code is rendered on the host too, with the
real font bitmaps, against a stress fixture of twelve contacts sharing a
serial prefix (one signed with the published test key, which must read
TEST, never OK): every scene must come out with no two text runs
colliding and no sentence cut short with ".." (only an identifier the
screen shows whole elsewhere may be), the selection must survive a
re-sort, an alert and an expiry, and a partial refresh may never leave a
stale header on the glass. The scenes include the Wi-Fi screens and
keyboard, pairing, a traffic warning arriving under SYSTEM, and traffic
on the table, map, side view and glance screen (they are written to
`/tmp/t5_*.pgm` for eyes; `T5_OUT` moves them). That check needs the
Adafruit GFX library's `Fonts/` in the Arduino sketchbook's `libraries/`
(`~/Documents/Arduino`, or `$ARDUINO_DIRECTORIES_USER`) and is skipped
without it. App tests cover the serial format, checksums, tile math,
identity conflicts between tracks, tile-sync state, reading, ordering,
syncing and exporting the match log, the traffic rules on the shared
vectors, the ADS-B service on a recorded adsb.lol answer with a fake
clock (radius, back-off, staleness, the push to a receiver), and the map
planner against numbers from `tile_plan.h` itself. The phone app's tests are listed in `mobile/README.md`.

## Releases

Push a `vMAJOR.MINOR.PATCH` tag for a commit that passed CI. The release
workflow builds the complete project ZIP, Windows x64 and macOS apps, and a
firmware ZIP for each board. A version with a suffix such as `v0.7.1-rc.1`
is published as a prerelease. Tagged downloads appear on
[GitHub Releases](https://github.com/meulemans/orecchino-esp32/releases).
To check the packages before tagging, run **Actions → Release → Run
workflow** and enter the prospective version tag. The packages are
available as an artifact of that run.

- The complete ZIP includes the source tree and `app-windows/Orecchino.exe`.
- `REVISION.txt` records the exact source commit. Verify downloads against
  `SHA256SUMS.txt` with `sha256sum -c SHA256SUMS.txt` or PowerShell's
  `Get-FileHash -Algorithm SHA256 <file>`.
- The macOS app uses ad-hoc signing. Its Developer ID signature and Apple
  notarization require distribution credentials. Follow the [macOS guide](../app/README.md).
- Each firmware ZIP includes `FIRMWARE.txt` with the target board, chip and
  flash command. Choose the asset for your exact board.
- Build the mobile apps with your own signing credentials. [Android and iOS build instructions](../mobile/README.md#building)

### Android APK for a published release

Run **Actions → Android APK → Run workflow** on `main` and select the
published tag. The workflow builds the Android app from that exact tag.
With **publish** off, the unsigned APK is available in the run's artifacts.

To publish directly, set these repository secrets under **Settings →
Secrets and variables → Actions** for the existing app-signing key.

| Secret | Value |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | Base64-encoded keystore file |
| `ANDROID_KEY_ALIAS` | Signing key alias |
| `ANDROID_STORE_PASSWORD` | Keystore password |
| `ANDROID_KEY_PASSWORD` | Signing key password |

Set the repository variable `ANDROID_SIGNING_CERT_SHA256` to the SHA-256
fingerprint of your existing signing certificate. You can read it with
`keytool -list -v -keystore <keystore> -alias <alias>`. Enable **publish**
when you run the workflow. It checks the signature and attaches the APK
and `SHA256SUMS-Android.txt` to the selected release.

You can also build a signed APK with [local signing](../mobile/README.md#signing-an-android-release)
and upload the APK directly to the release. Android updates require the
same signing identity as the installed app. Google Play may sign
installations with its own app-signing key.

## Physical device checks before a release

- SenseCAP: while a lab Remote ID test signal is present, open the spectrum
  analyzer. Confirm that the display and connected app show a pause. Put
  the receiver in standby and confirm that detections resume with the
  display off. Wake the display and check the map and list again.
- SenseCAP or T5: start replacing a known offline tile and unplug the USB
  cable during the transfer. Reconnect and verify that the existing tile
  remains usable. Repeat with an uninterrupted transfer.
- Windows and macOS: reconnect a receiver over USB and verify serial data
  returns. Android and iOS: pair over BLE, switch away from the app and back,
  and verify that the location fix and receiver message ages update.
- With a visible map, disconnect and restore the network. The apps should
  show feed errors or stale data during the interruption and current data
  after a valid refresh. Try a paused receiver and a feed error concurrently.

## Plans

- [`docs/plans/mobile-app-and-t5-wifi.md`](plans/mobile-app-and-t5-wifi.md):
  an iOS and Android app that pairs with the receivers over Bluetooth LE
  (live contacts, the history, the phone's position and time), and Wi-Fi on
  the T5 for TFRs, ADS-B and map tiles, joined from its own screen; and
  ADS-B traffic alerts (manned aircraft near a detected drone) on the T5,
  the phone and the Mac. Largely built; its status section says what is
  done, what changed on the way, and what is left.
- [`docs/mockups/orecchino-traffic-alerts.html`](mockups/orecchino-traffic-alerts.html):
  the traffic alert designs for the T5, the phone and the Mac.
