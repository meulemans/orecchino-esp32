# Receiver hardware and firmware

Run the commands below from the repository root. See [the project overview](../README.md) for downloads and [the receiver protocol](receiver-protocol.md) for message details.

## How it works

Drones broadcast Remote ID over Wi-Fi and Bluetooth. The receiver listens
on every path at once: Wi-Fi beacons, Wi-Fi Aware (NAN), and Bluetooth LE —
including the long-range mode added in Bluetooth 5. Each decoded broadcast
is sent over USB, and to a paired phone that asked for the live feed, as
one line of JSON. The apps read that stream and draw it. A DJI Wi-Fi
device that sends no Remote ID is reported as well, as presence and
nothing more (the `dji_wifi` line, under "Data format").

The radio core lives in one place, `firmware/common/rx_core.h`: Wi-Fi and
BLE capture, the ASTM F3411 decoder (plus GB 46750-2025, China's 2025
Remote ID standard, which DJI's 2026 firmware sends in the same Wi-Fi
element), Authentication signature checks, the on-device track table, and
the JSON line protocol over USB and Bluetooth LE (`host_link.h`,
`ble_link.h`). A board sketch names
itself, includes the core, and calls `rx_begin()` / `rx_tick()`. Anything
the board adds — a screen, a buzzer, a spectrum view, a tile store — hangs
off five small hook functions, so a new board is a display driver and a
layout, nothing more. The headless USB stick is twenty lines.

Nothing on the detection path waits for the board's screen. The radio
callbacks queue matched frames; a decode task wakes the moment one lands,
decodes it, updates the contact and writes its JSON line; a timer hops the
Wi-Fi channel. The sketch's loop only reads commands from the app, ages
contacts out, saves the match log, and copies the track table for the
screen, so an e-paper refresh that takes a second no longer delays or drops
a detection.

Every receiver also keeps a **match log**: one record for each drone it
has lost track of (ID, addresses, how it was heard, first and last heard,
last position, highest altitude, strongest signal, whether it was ever in
a flight restriction or reported an emergency, and its signature verdict).
The last 48 records are kept in flash and survive power cycles, so a
receiver left out on its own can be read back later from the Mac or phone
app. Every record gets a sequence number that never changes, so an app
reads only what is new since its last visit. Flash wears, so the log is
written at most once every 10 minutes, and at once when the T5 is powered
off from its menu or the T5 or T-Embed switches to test beacon mode; a
power cut, crash or unplug can lose the contacts that ended in the last 10
minutes. The observer's last position is kept in flash too (saved on a
first fix and after a move of more than 500 m, at most every 10 minutes),
so a restarted board still has a centre for its range rings and TFR checks
before a GPS fix or an app arrives.

The history can be cleared on the board itself: **CLEAR HISTORY** on the
T5's SYSTEM screen (beside it, how many records are saved and how old the
oldest is) or **Clear history** in the T-Embed's menu. Both ask first
("Clear the 48 saved drone records? This can't be undone."; CANCEL is the
default on the T-Embed's knob). CLEAR empties the log, writes the empty log
to flash at once, and sends `{"type":"log_cleared","log_id":…}` to every
connected app so it resets its sync cursor; the host command `log_clear`
does the same.

### Bluetooth LE link

Every receiver (not the test beacon) also serves the JSON line protocol
over Bluetooth LE, as `Orecchino-XXXX` (the end of its Bluetooth address),
using the Nordic UART Service layout so generic tools such as nRF Connect
can talk to it: RX `6E400002-…` takes command lines, TX `6E400003-…`
notifies output lines in MTU-sized slices. A second, readable service
(`0A1B0001-5E1D-4F0E-9C7B-4F52454343A1`, characteristic `0A1B0002-…`)
answers before pairing with `{"fw":"orecchino","ver":…,"board":…,"caps":[…],"proto":1}`,
so a phone can tell an Orecchino from any other NUS device. `caps` is what
that board handles: `log`, `log_since`, `tfr` and `dji_wifi` on every
receiver, plus `tiles` on the SenseCAP and `tiles`, `wifi` and `traffic` on
the T5.

One phone at a time. Everything needs an authenticated (passkey) link:
the passkey is the **fixed, published 123456** on every Orecchino, and a
Just Works pairing — one that never showed the code, which a peer could
otherwise get by claiming no keyboard and no display — is refused and its
bond deleted. That is deliberate — it keeps passers-by out, not a
determined attacker; the T5 shows the code while pairing and says so on
screen. A peer that has not paired within 10 seconds is dropped, so it
cannot sit on the only connection. The live feed (`rid`, `dji_wifi` and `hb` lines) goes to the phone
only after it sends `{"cmd":"feed","on":true}`; replies go only to the
transport a command came in on. On the SenseCAP and T5, `fs_*` tile
commands work over BLE as over USB; the T5's Wi-Fi setup commands need the
BLE link, or USB while the T5's own setup screen is open (see "Wi-Fi"
below).

## USB receiver — `firmware/orecchino_fw`

Install the one library it needs, then build and flash:

```bash
arduino-cli lib install "NimBLE-Arduino"
```

```bash
arduino-cli compile -b esp32:esp32:XIAO_ESP32C3:PartitionScheme=huge_app firmware/orecchino_fw
arduino-cli upload  -b esp32:esp32:XIAO_ESP32C3:PartitionScheme=huge_app -p /dev/cu.usbmodemXXXX firmware/orecchino_fw
```

## Touch console — `firmware/orecchino_sensecap`

The SenseCAP Indicator (ESP32-S3 with a 4-inch, 480×480 touch screen) runs
the same radio core as the USB stick, plus a full drone console. It shows
contacts on an offline dark map. Drag to pan, pinch to zoom, and tap a
drone for its details. The side button switches between map and list views.
If a drone enters an active flight restriction, the console beeps and
flags it.

There is also a hidden extra: hold the side button for six seconds to open
a live spectrum analyzer. It shows 2.4 GHz activity by Wi-Fi channel and
uses the LoRa radio to sweep 850–930 MHz. Tap the lower chart to zoom in;
the display re-scales itself as the signal picture changes.

The analyzer pauses Remote ID and displays **REMOTE ID PAUSED**. A short
press exits the analyzer. Putting the display into standby also exits the
analyzer and resumes Remote ID detection with the display off.

Install the libraries, then build and flash with one script:

```bash
arduino-cli lib install "GFX Library for Arduino" PCA95x5 PNGdec
```

```bash
tools/flash_indicator.sh /dev/cu.usbserial-XXXX
```

> **Note**: If compiling by hand or in the Arduino IDE instead of using the helper script, select **Partition Scheme: Custom** (`PartitionScheme=custom`) and include `--libraries firmware/libraries` so the sketch's custom partition table (2 MB app, 5.9 MB LittleFS map tiles) is used.

Two things to know when flashing:

- The Indicator's USB-C port is a CH340 serial chip. Use the `usbserial`
  port, not the `usbmodem` one. If auto-reset fails, hold the green top
  button while plugging in USB.
- Flashing replaces Meshtastic on LoRa models. The Meshtastic web flasher
  can restore it.

The Mac app keeps the console's offline map tiles up to date over USB
(Device › Plan Map for Receiver, then Send Map; the tile store is shared
code, `firmware/common/tile_store.h`, so the e-paper board gets the same
sync, planned by the same `firmware/common/tile_plan.h` rules). To load tiles by hand instead:

```bash
python3 tools/fetch_tiles.py --lat 37.7749 --lon -122.4194 --radius-km 3 --dry-run   # the plan only
python3 tools/fetch_tiles.py --lat 37.7749 --lon -122.4194 --radius-km 3             # into firmware/orecchino_sensecap/data
tools/pack_fs.sh /dev/cu.usbserial-XXXX                                               # writes them to the device
```

`fetch_tiles.py` plans the area exactly as the boards do (a circle, zooms
12–15, 1 MB of the partition kept free, zoom 15 shrunk first if it does not
fit) for the SenseCAP's 5.9 MB partition by default (`--fs-mb` for another):
3 km is 66 tiles, about 0.8 MB; the whole z12–15 circle fits up to about
8 km.

The basemap is Esri's World Dark Gray Canvas (JPEG tiles, no API key;
stored as `/tiles/<z>/<x>/<y>.jpg`, decoded by the vendored JPEGDEC).
Attribution, shown on both maps: "Esri, HERE, Garmin, © OpenStreetMap
contributors". Esri's terms apply: free for basemap use such as this, but
an ArcGIS account may be required for production use; every fetcher names
the app in its User-Agent, stays at or under 4 tiles a second and fetches
only the planned area. (CARTO's `dark_all`, used before, now needs an API
key: without one every tile is a 200 OK "API KEY REQUIRED" placeholder
PNG. The SenseCAP's bundled `.png` pack, fetched earlier, is genuine and
still drawn; a board draws `.jpg` first, then `.png`.)

## Handheld — `firmware/orecchino_tembed`

The LilyGO T-Embed CC1101 is a battery handheld: a 1.9-inch strip screen,
a rotary encoder, a side button, an 8-LED ring, and a CC1101 sub-GHz
radio. Its console is built around the knob. The left of the strip is the
contact list; the right is the selected contact's live numbers — signal,
height, speed, and when an app (Mac or phone) has pushed your position, a small
north-up compass with a needle toward the aircraft, its range and bearing,
and whether it is **closing** on you or opening (worked out from its
range over successive fixes). A contact with no ID yet is listed by the
end of its address. Turn the knob to walk the list, click it for a
full-screen contact with big range and bearing digits, the compass and the
closing speed (the handheld's job is to walk toward the drone), click
again to return. Only the parts of the screen that changed are sent to
the panel, so a clock tick costs a tenth of a full frame.

The handheld does two jobs, chosen from a boot menu you reach by holding
the knob for a second; the choice is saved and survives a power cycle.
**Receiver** is the default. **Test beacon** turns the handheld into the
Remote ID transmitter described under "Test beacon" below, with the ten
transmit variants listed by name (WIFI, BLE5, AUTHBAD, ...) with their
carrier — turn the knob to a variant and click to switch it on or off, so you can radiate exactly one air
interface or all of them, with a master transmit toggle, an emergency
flag and the transmit rate (SPEC or SLOW, see "Test beacon"; saved across
restarts) at the top. Switching modes reboots into the other one, because
the two use the radios differently.

In receiver mode the LED ring is the peripheral-vision channel: dark when the sky is quiet,
a slow amber breath while a contact is live, a hard red pulse for an
emergency, a flight-restriction incursion, or a forged identity. How many
LEDs light follows the strongest contact's signal, so the ring reads as a
signal meter from across the room.

The backlight dims to 25% after two minutes without input and wakes on any touch of
the knob or key — never while a danger alert is live. After sunset where
an app last placed you it runs 30% dimmer (the apps set the clock
this needs whenever they connect). The side button is
**Back** from anywhere — detail, menu, beacon list, spectrum — and brightness
and **Clear history** (receiver mode, behind a CANCEL/CLEAR question; see
"Match log") are menu items; hold the side button for a spectrum view that
shows 2.4 GHz activity by Wi-Fi channel and uses the CC1101 to sweep
300–928 MHz across its three tuning ranges, with a knob-driven cursor
readout. Battery percentage comes from the board's fuel gauge, which the
firmware checks against the board's 1300 mAh cell at every boot, as on the
e-paper board below. Its charger is set at every boot (and checked every minute) to 832 mA (about
0.65C, the same rate as the e-paper board's) instead of its 2048 mA
power-on value, and it answers the same `gauge` command.

```bash
arduino-cli lib install "GFX Library for Arduino"
```

```bash
tools/flash_tembed.sh /dev/cu.usbmodemXXXX
```

> **Note**: If compiling by hand or in the Arduino IDE instead of using the helper script, select **Partition Scheme: Custom** (`PartitionScheme=custom`) and include `--libraries firmware/libraries` so the 3 MB app partition is used.

## E-paper board — `firmware/orecchino_t5epd`

The LilyGO T5 E-Paper S3 Pro has a 4.7-inch, 960×540 e-paper panel you
can read in full sun, plus an SX1262 LoRa radio. Its console is a tactical
board: a contact table on the left — ranked danger, then active, then
history, in order of arrival within each group so a busy sky never
reshuffles under your finger — and on the right a range-ring plot centred
on you, rings scaling to the farthest contact, each aircraft drawn with its
heading. Long IDs are shortened from the front (`1581F20..9A03`) so the
tail that tells a fleet apart survives, and plot labels are placed only
where they fit, the selected aircraft's and any alert's first. A loud row
says why in words — `EMERGENCY REPORTED`, `ID SIG INVALID`, `TFR MATCH` —
never one word for all three. Without a pushed operator position the plot
becomes a selected-contact card instead; with one, the card's range rate
says whether the aircraft is closing on you or opening. The header turns
solid black as the alert bar. In test beacon mode each card is titled by
its variant (WIFI, NAN, BLE5, ... AUTHBAD), and the RATE button beside ALL
OFF switches between the spec rate and SLOW (inked solid; saved across
restarts). The sent counts are redrawn once a minute.

Left untouched for five minutes, the board switches to **glance mode**, a
screen meant to be read across a room: how many drones are in range in
numerals a fifth of the screen tall, the nearest one's range, bearing and
height, and a black band that appears only when there is an alert, saying
which (`1 EMERGENCY | 1 IN A TFR`). E-paper holds it without power. An
alert (an emergency, a TFR, a bad signature, an ADS-B action, the conflict
watch going stale or off) reaches it at once; the routine figures (how
many, the nearest one's range, bearing and height) are brought up to date
at most once a minute, so a moving drone does not keep the panel
refreshing. Any touch or button brings back
the board exactly as it was, without acting on that touch.

It also carries an offline map — the same tiles the SenseCAP uses, pushed
by the Mac app's "Send Map to Receiver" over USB or fetched by the board
itself over Wi-Fi (below). There is no second tile
set: the device re-tones Esri's dark grey style into a printed street map
for daylight (`firmware/common/map_tone.h`). Land and blocks become paper,
streets dark lines, major roads darker, water a light grey tint and the
street names black, using the greys the panel shows distinctly (older CARTO
`.png` tiles keep a palette of their own). The first boot after this change
wipes the T5's `/tiles` once (its `.png` tiles came from CARTO, i.e.
placeholders) and marks the new source in `/tiles/.src`. The map frames you and every
live contact at the deepest zoom that fits, draws each aircraft with its
heading and a halo so it reads over street ink, and shows a scale bar.

The board self-locates. Its GPS feeds the operator position directly, so
the range rings and the map frame around you in the field with nothing
attached; the header shows the satellite count (`GPS 9`), `GPS --` while
it searches, `APP POS` when the position came from the Mac or phone app
instead (or is the last one saved before a restart), or `NO POS`.

Battery percentage comes from the board's fuel gauge (a TI BQ27220), which
has to be told the cell it is measuring. Unconfigured, it counts against
TI's generic 3000 mAh profile, twice this board's cell, and its percentage
wanders far from the real charge. At every boot the firmware compares the
gauge with the 1500 mAh cell profile LilyGO publishes for this board and
rewrites it only when they differ, which costs a few seconds once. The
settings screen shows the capacity the percentage is counted against.
The charger (a TI BQ25896) is set at every boot, and checked every minute
after, to charge at 960 mA,
about 0.65C for this cell, instead of its 2048 mA power-on value; its I²C
watchdog is switched off so the setting holds (an expired watchdog puts
the chip back to its defaults).

The profile starts the gauge at the cell's rated 1500 mAh; the gauge then
learns the cell's real capacity by itself, from one uninterrupted cycle:
charge to full on USB (the gauge sets its full flag), unplug, and run the
board on battery until it is nearly empty (about 7 %, where the gauge's
low threshold lies) without charging in between; plug it back in. The
`gauge` command (below) shows `full_mah` before and after: an aged cell
reads lower, and the percentage then counts against what it really holds.

It has touch. The header has TABLE, MAP and SIDE tabs. On the table, tap a row to
select it, then DETAILS (or a second tap) for its details; tap an aircraft
on the plot to select it, or an empty spot on the plot to open the map.
With more than eight contacts, a PAGE button in the footer turns the pages.
On the map, tap a marker to select it (a banner shows its vitals, with
DETAILS and X buttons), tap anywhere else to re-centre there, drag to pan,
and use the + / − boxes to zoom; the view stays where you put it until you
tap the reticle or the `MANUAL VIEW | TAP TO FIT ALL` button (or two
minutes pass), then it frames you and every live contact again. The footer
always says what a tap does on the current board. The selection follows the
aircraft, not the row: a packet from another drone can reorder the table
without changing what you have selected. E-paper is slow, so gestures are
whole taps and drag-releases rather than live tracking.

The SIDE tab plots height against range: the plan views say where, this
says how high. A dashed line marks the 120 m (400 ft) ceiling of US Part
107 and the EU open category, the band above it is dotted, and aircraft
over it are drawn as squares and ranked by height beside the plot. Heights
are what each aircraft broadcasts, above take-off or above ground as it
says, and the panel says so; contacts with no position or no height are
counted rather than guessed at. Tap a mark to select it, again for its
details. The round home button steps table, map, side.

E-paper is slow and ghosts, so the board only redraws when its content
actually changes: fast partial updates for routine table and map changes,
a clean full refresh every ten partial updates, on any alert change, when
you switch views, and whenever three minutes have passed since the last
one; a board whose content has not changed is redrawn, in full, every
five minutes. The BOOT button steps
through contacts on the table, then over to the map, the side view, and
back; hold it
for two seconds to power the board off (the key labelled IO48 does the
same after a short hold; in test beacon mode the BOOT hold returns to
receiver mode instead). The PWR key only switches the board on: it is not
wired to the processor, so the firmware cannot read it. The SYSTEM button
in the footer opens a settings screen: backlight control first, then the mode switch, power-off and CLEAR HISTORY (each behind a
confirmation; see "Match log"), the Wi-Fi section (below), hardware readouts, and the
engineering controls last (panel voltage (VCOM) trim and a greyscale test
strip). The details card
qualifies its airspace line by what TFR data the app has actually pushed —
it never calls the sky clear on an empty table — labels height by the
reference the aircraft transmitted (AGL or above take-off), names the
model for DJI serials, shows the beacon SSID, and says when that SSID
names a different serial than the broadcast ID.

The touch controller differs between production batches — a Goodix GT911
on some, a GT6972P on others — and the firmware probes for both at boot.

The panel driver is [epdiy](https://github.com/vroland/epdiy), vendored
under `firmware/libraries/epdiy` (the board is an epdiy v7 layout).

```bash
tools/flash_t5epd.sh                # finds the port itself; pass one to override
tools/flash_t5epd.sh --clock-only   # set the board's clock without reflashing
```

The board's automatic sunset backlight and UTC readout run off its clock,
and until it has synced over Wi-Fi (below) nothing else sets it, so the
script finishes by setting that clock from this computer's. The board
answers with the time its clock chip reads back after the write — the time
that survives a reset — and the script checks that, then tells you the
result, or exactly what went wrong. The Mac and phone apps also set the
clock whenever they connect, and the Mac again with each airspace-data
refresh. Like every flash script here, it refuses to guess when more than
one board is plugged in (name the port), and asks Orecchino.app to quit
before flashing, forcing it only if it has not gone within 5 seconds.

### Wi-Fi (T5 only)

The T5 can join a Wi-Fi network to fetch, on its own: the time (SNTP), the
FAA flight restrictions within 200 km, ADS-B aircraft from adsb.lol, and
Esri World Dark Gray map tiles (JPEG) — all around its own position, so it needs a GPS fix, an
app's position or a saved one first. The position sent to adsb.lol and the
FAA is rounded to 0.01° (about 1 km) first, as the phone app rounds its own.

ADS-B is there for drone–aircraft conflicts only (an aircraft near a drone,
or converging on one within 60 s), so the query is small: 10 km around the
board by default (5-30 km; adsb.lol takes whole nautical miles, so 10 km
asks for 6 NM, a few KB). A live drone more than 3 km away moves the centre
to the middle of the board and its drones and widens the radius until each
drone has 9 km around it, never past 30 km; aircraft outside the radius are
dropped. The data is adsb.lol's (ODbL), and the board says so: SYSTEM
carries the credit beside the ADS-B radius, and the side view's panel when
there is room.

Map tiles cover a circle, 3 km around the board by default (zooms 12-15,
about 66 tiles or 0.8 MB at 38° N), settable from 1 km up to what the flash
holds. Every tile sync plans first: the tiles the circle needs, those
already there, and the missing ones at this board's measured average tile
size (12 KB until it has 20), against free space less a 1 MB reserve plus
tiles outside the circle, which may be evicted (never one inside it). If
it does not fit, the zoom-15 radius shrinks first, then zoom 14, and SYSTEM
says so (`Map: 10 km z12-14, 8 km z15; 4.7 MB of 4.7 MB`). The T5's 13.6 MB
LittleFS holds a full circle of about 14.7 km; the SenseCAP's 5.9 MB about
9 km (at 11 KB a tile, 38° N). Everything is HTTPS, checked against the root certificate
bundle built into the ESP32 core.

The board has one 2.4 GHz radio, and joining a network pins it to the
access point's channel. The WI-FI section of SYSTEM therefore offers three
modes, and says in words what it is doing (`CONNECTED to Home (ch 6)`,
`FAILED: wrong password, retry in 2 min`, ...):

- **SYNC** (the default): a short sync window every 15 minutes (5-60,
  settable from the phone app) and on **SYNC NOW**. Channel hopping holds
  for the few seconds of the window; Remote ID keeps being decoded on the
  current channel.
- **STAY**: associated all the time, ADS-B every 15 seconds (adsb.lol
  rate-limits 10 s; a `429` holds the job for its `Retry-After`, a minute
  at least, shown as `rate limited, N s`), TFRs and the
  clock every 15 minutes. Remote ID over Wi-Fi is then heard on the access
  point's channel only (BLE is unaffected), and the footer says so:
  `WI-FI CH 6 ONLY`.
- **OFF**: no automatic joins.

While a phone is connected over BLE on a paired (encrypted) link, the T5
pauses its own Wi-Fi: no automatic sync window starts, one in progress is
dropped at once (the station leaves, channel hopping resumes, a tile being
downloaded is discarded, the fetch stops at its next check, and the jobs it
cut are reported as cancelled, not failed, so they are not backed off), and
STAY lets go of the access point. SYSTEM says
`Wi-Fi paused: phone connected`. Remote ID sniffing and channel hopping
never stop. What a person asks for still runs — SCAN, CONNECT, SYNC NOW,
UPDATE MAP, or a join or mode change sent from the phone — and then leaves.
When the phone disconnects, automatic windows resume after 10 seconds (so
a quick reconnect does not start a join); one that fell due meanwhile runs
then, and STAY rejoins.

**NETWORKS** scans (Remote ID Wi-Fi pauses for the ~2 s scan, and the
screen says so) and lists what it finds with signal bars, a lock for
secured networks and a SAVED chip; tap a saved one for CONNECT or FORGET,
a new one (or "Other network...") for a full-screen keyboard with a
SHOW/HIDE toggle for the password. A network is saved only after it has
joined; up to five are kept, **in plain text in the board's NVS**, where
anyone holding the board and a USB cable can read them out. **UPDATE MAP**
fetches every missing tile of the planned circle (at most 4 a second,
stopping before LittleFS falls under the 1 MB reserve); the automatic
windows add at most 8 new tiles each, and once a week the plan is run
again for anything still missing. A tile is fetched once: what is already
on flash is never re-downloaded, so only UPDATE MAP or a bigger area
fetches new tiles. Failed joins and jobs
back off (1, 2, 5, 15 minutes).

The phone app can do the same over BLE (scan, join, forget, mode). Over
USB those commands are refused unless the T5's Wi-Fi setup screen has been
opened in the last 5 minutes, so a USB cable alone cannot change the
networks (a bench build can lift that with `-DNET_SERIAL_PROVISIONING=1`).
For development, copy `firmware/common/wifi_secrets.example.h` to
`firmware/common/wifi_secrets.h` (git-ignored; never commit it) to give the
board a network to use while none is saved on it.

TLS needs about 52 KB of the chip's internal RAM per session (measured on
the board), which the Wi-Fi and Bluetooth drivers and the panel also need,
so every request first checks it: under 65 KB free (`NET_TLS_MIN_FREE`:
the session plus room for the radios' buffers) or no 18 KB block
(`NET_TLS_MIN_BLOCK`), the job fails with `low memory`
in words rather than risking the radios. The numbers are reported in the
board's `net` status line.

### ADS-B traffic on the T5

Aircraft come from the board's own Wi-Fi fetch or from the Mac or phone
app (the `traffic` lines below), and are checked against the drones the
board hears by the rules in `firmware/common/traffic.h` — the same rules,
line for line, as the Mac and phone apps, tested on the same vectors:

- `TRAFFIC NEAR DRONE <id>`: a drone and an airborne aircraft within 1 km
  horizontally and 150 m vertically (or with either height unknown, said
  as `HEIGHT UNKNOWN`, never dropped).
- `TRAFFIC CONVERGING WITH <id>, <n> S`: their reported tracks come within
  500 m in the next minute.
- `LOW TRAFFIC <bearing> <dist>`: an airborne aircraft within 3 km of you
  or of a live drone, below 460 m (1,500 ft) above the ground under that
  anchor (your GPS elevation, or the drone's altitude less its height), or
  with that height unknown.

Every alert carries what to do with the drone (14 CFR 107.37(a): the
drone gives way): `GIVE WAY: DESCEND AND LAND <id>`, `GIVE WAY: MOVE <away>,
THEN LAND <id>` when the aircraft is below, `KEEP CLEAR OF AIRCRAFT ON
GROUND`, `BE READY TO LAND DRONES` for low traffic. There is no
emergency-squawk alert: ADS-B is used only for conflicts with drones.

An alert clears only after the pair has been beyond 1.3 km or 200 m (or
the drone silent) for 20 seconds, so it cannot flap. Aircraft reported on
the ground (taxiing, parked) never raise LOW or CONVERGING and are not
counted as traffic; one within 1 km of a drone is still shown, as a caution
(`..., AIRCRAFT ON GROUND`), not a warning. When the newest data is over 30
seconds old no new alert is raised and the board says `TRAFFIC DATA
STALE`. These are reported positions, not predictions, and not every
aircraft broadcasts ADS-B: no screen ever says "clear" or "safe", and none
counts aircraft (the status says `low traffic`, never a number).

A new warning is the one thing that interrupts the board: a full refresh
(the black flash is the only motion e-paper has) and three pulses of the
front light, day or night. The header's headline gives the traffic words,
the header shows `ADS-B ON` or `ADS-B STALE`, and the footer `CONFLICT
WATCH ON` (or `OFF`), `TRAFFIC DATA STALE`, `LOW TRAFFIC` or `ADS-B
CONFLICTS n` — the number of conflicts, never a count of aircraft. While
a warning lasts
the plot panel becomes a traffic card: callsign and type, where the
aircraft is relative to the drone, its altitude, speed, climb or descent,
and the data age. On the plot and the map aircraft are outlined diamonds,
never filled, with a heading tick and a dot every 15 s along the next
minute of track (a plain small diamond when on the ground); tap one for its
card. The side view draws them on the same height axis (up to 1,500 m) with
a bracket joining each traffic pair, and glance mode's band and line carry
the traffic words and the nearest aircraft.

> **Note**: If compiling by hand or in the Arduino IDE instead of using the helper script, select **Partition Scheme: Custom** (`PartitionScheme=custom`) and include `--libraries firmware/libraries` to include the vendored `epdiy` library and use the 3 MB app partition.

## Pocket AMOLED — `firmware/orecchino_amoled`

The Waveshare ESP32-C6-Touch-AMOLED-1.8 is the small one: a 1.8-inch,
368×448 AMOLED touch screen on an ESP32-C6. The same radio core runs on
the C6's single RISC-V core. The console is a card stack — up to four
contacts on screen, drag to scroll, tap a card for the full-screen contact
with big range and bearing digits, tap again to return. AMOLED pixels only
cost power when lit, so the design is black-on-black with a breathing ring
while scanning, and the panel dims after thirty seconds idle (a live danger
keeps it bright). Hold the button for a 2.4 GHz spectrum view with a
waterfall; the C6 has no sub-GHz radio.

Two revisions of this board ship under one name — an older one with a
SH8601 panel controller and FT3168 touch, a newer one with a CO5300 and
CST816 touch. The firmware tells them apart at boot by which touch chip
answers and drives the panel accordingly. Drawing goes through an 8-bit
canvas rather than straight to the panel: these QSPI AMOLED controllers drop
writes at odd column addresses, which silently erases text drawn pixel by
pixel. The glass is a rounded rectangle, so nothing is placed in the corners.
Battery percentage comes from the fuel gauge in the board's AXP2101 power
chip, which the firmware switches on at boot; with no battery fitted the
readout is hidden rather than showing a meaningless number.

```bash
arduino-cli lib install "GFX Library for Arduino"
```

```bash
tools/flash_amoled.sh /dev/cu.usbmodemXXXX
```

> **Note**: If compiling by hand or in the Arduino IDE instead of using the helper script, select **Partition Scheme: Custom** (`PartitionScheme=custom`) and include `--libraries firmware/libraries` so the 3 MB app partition is used.

## Test beacon — `firmware/orecchino_tx`

The transmitter is a shared core (`firmware/common/tx_core.h`): the XIAO
sketch here is the headless USB version, and the T-Embed and the T5 run the
very same beacon with an on-screen variant picker (see their sections).

A **test transmitter** for bench-checking a receiver without waiting for a
real drone overhead. Flashed to a spare XIAO ESP32-C3, it flies a synthetic
aircraft in a circle around a configurable home point and broadcasts it on
both paths a receiver decodes — WiFi beacon vendor IE on channel 6, and BLE
service data `0xFFFA` (BT5 extended when available, else BT4 legacy rotating
one message per advertisement).

**Each transmit path flies its own aircraft with its own identity**, so a
receiver's contact list doubles as a path checklist — a missing contact
names the path that isn't getting through:

| UAS ID | Path | Height |
| --- | --- | --- |
| `ORECCHINO-TX-WIFI` | WiFi beacon, vendor IE, channel 6 | 60 m |
| `ORECCHINO-TX-NAN` | WiFi NAN service discovery frame | 75 m |
| `ORECCHINO-TX-BLE5` | BLE 5 extended advertising, 1M PHY | 90 m |
| `ORECCHINO-TX-BLELR` | BLE 5 extended, coded PHY (long range) | 105 m |
| `ORECCHINO-TX-BLE4` | BLE 4 legacy, one message per advertisement | 120 m |
| `ORECCHINO-TX-V0` | WiFi beacon, F3411-19 pack (protocol version 0) | 135 m |
| `ORECCHINO-TX-SINGLE` | WiFi beacon, one 25-byte message per frame instead of a pack | 150 m |
| `ORECCHINO-TX-DUAL` | WiFi beacon, two Basic IDs (serial plus CAA registration) | 165 m |
| `ORECCHINO-TX-AUTH` | WiFi beacon, pack with paginated Authentication messages (signed) | 180 m |
| `ORECCHINO-TX-AUTHBAD` | WiFi beacon, the same with a deliberately corrupted signature | 195 m |

**Rates.** By default (**SPEC**) every path meets the ASTM F3411-22a
broadcast rates -- Location at least once a second, each static message
(Basic ID, Self ID, System, Operator ID) at least every 3 s -- with room to
spare for a receiver that hops Wi-Fi channels or scans BLE part-time:

| Path | Sends | Location | Each static message |
| --- | --- | --- | --- |
| Wi-Fi beacon packs (WIFI, V0, DUAL, AUTH, AUTHBAD) | a message pack every 250 ms | 4/s | 4/s |
| SINGLE (Wi-Fi beacon) | one message every 125 ms, Location every other | 4/s | every 1 s |
| NAN | a pack in a service discovery frame every 250 ms, a sync beacon every 500 ms | 4/s | 4/s |
| BLE5 1M | a pack every advertising event, every 100 ms; fresh pack every 250 ms | every event | every event |
| BLE5 coded (long range) | the same every 150 ms | every event | every event |
| BLE4 legacy | an event every 50 ms; the message changes every 200 ms, Location every other | every 400 ms | every 1.6 s |

**SLOW** is the old quiet bench mode: every path once every 5 s (a single
message path cycles through its messages in 40 s), which is well below what
receivers expect -- they will drop the contacts between transmissions. Pick
it from the T5's RATE button, the T-Embed's RATE row, or the serial console
(`rate slow` / `rate spec`); it is saved in NVS and survives a restart.

The radios run on a task of their own, so a busy screen (an e-paper refresh
holds the T5's loop for up to 1.5 s) never delays a transmission.
Authentication signatures are made once a second per path and reused.

The ten orbit centres sit on a 200 m (~⅛ mile) ring around the home point
at 40° steps (AUTH and DUAL share the 280° bearing), each at its own
altitude, so the markers are clearly
separated on a map. Self ID and operator ID carry the path name too, and
each aircraft transmits from its own MAC / BLE address.

BLE: each flavour gets its own advertising set when the controller grants
three (the beacon probes at boot; the ESP32-C3's controller has been seen to
grant only two). A running set is never stopped to change its payload --
the new pack or message is swapped in place -- so it advertises without a
gap. With two sets BLE4 keeps one to itself (a rotating path has to be on
air all the time) and BLE5 1M and coded take turns on the other, 500 ms
each: the worst Location gap is then about 600 ms. `sets 2` on the console
forces that layout, `sets 3` probes again. TX power is the chip's maximum
on both radios (Wi-Fi 20 dBm, BLE +20 dBm): keep receivers a metre or two
away on the bench so their front ends are not overloaded.

**Status and errors.** Every 5 s the status line (`tx_status`) reports the
rate, the Wi-Fi channel read back from the driver (and `ch_fix`, times it
drifted and was put back on 6), `wifi_err` / `wifi_rc` (frames the driver
refused and the last error code), `wifi_done` (the driver's own sent / failed
reports) and `wifi_rate` (PHY rate of the last frame; 0 = 1 Mbps), NAN sync
beacons sent, the number of BLE sets and which path each is carrying, and
per path the payloads sent (`tx`), failures (`err`) and `age_ms` since the
last success. A failure also prints a `tx_err` line (at most one per 5 s,
with the running count), so a dead path is never silent.

> This is test equipment, **not a compliant Remote ID transmitter**. The IDs
> are obviously synthetic by design so a stray capture can't be mistaken for
> a real aircraft. Mind local rules on what you transmit.

```bash
arduino-cli compile --jobs 2 -b esp32:esp32:XIAO_ESP32C3:PartitionScheme=huge_app firmware/orecchino_tx
arduino-cli upload  -b esp32:esp32:XIAO_ESP32C3:PartitionScheme=huge_app -p /dev/cu.usbmodemXXXX firmware/orecchino_tx
```

Serial control (115200, one command per line): `s` status, `go`/`stop`,
`e` toggle emergency status (exercises the alert path and the SenseCAP's
TFR/emergency banner), `rate spec` / `rate slow`, `sets 2` / `sets 3` (BLE
layout, above), `h <lat> <lon>` move the home point, `r <metres>` orbit
radius. The T5 and T-Embed in test beacon mode take the same commands. Status lines report per-path transmit counters and live
position. The encoder lives in `firmware/common/odid_build.h` and is
round-trip tested against the decoder in the suite below.
