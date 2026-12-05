# Orecchino for macOS

Run the build commands from the repository root. See [the project overview](../README.md) for downloads.

## Build and open

SwiftUI and MapKit, with no outside dependencies. It builds with the
Command Line Tools alone (macOS 14 or newer):

```bash
app/Scripts/make_app.sh     # produces app/build/Orecchino.app
open app/build/Orecchino.app
```

Windows and macOS can forward live positional drone detections as Cursor on Target (CoT) markers over UDP. In **Settings → ATAK**, enter the ATAK device's network address and its UDP input port, then enable forwarding. ATAK-CIV's default UDP input is **4242**. In ATAK, enable **Mesh Network Mode** and check the UDP input under **Input/Output Management → Manage Inputs**. macOS may prompt for local network access. The send indicator reports local UDP writes. [ATAK-CIV input defaults](https://github.com/TAK-Product-Center/atak-civ/blob/main/atak/ATAK/app/src/main/java/com/atakmap/comms/CotService.java#L745-L762) · [Windows setup](../app-windows/README.md#detecties-naar-atak-sturen)

## Local status

Open **Settings → Local Status** to see how recently the receiver sent a
message, whether it paused detection, the age and accuracy of the last
location fix, and the latest ADS-B and Droneguide refresh status. If the
receiver stopped responding, check the USB port, data cable and receiver
power. If Location Services denies access, check **System Settings →
Privacy & Security → Location Services**.

## Features

- Live dark map with color-coded drones, heading arrows, flight trails,
  and operator positions. Labels hide where they would cover another
  label or marker; the selected and any alerting aircraft are always
  labelled and drawn on top
- Active FAA flight restrictions (TFRs) drawn on the map, refreshed every
  15 minutes and pushed to the receiver on every refresh: the 16 nearest
  within 200 km of this Mac (or of the drones when the Mac has no
  position; with neither, the receiver keeps what it has), each fitted into the receivers'
  24-point limit as a polygon that encloses the real outline, never one
  that cuts inside it
- The app is about drones; ADS-B is used only to spot and resolve
  conflicts with them (the **Traffic** toolbar toggle turns the check
  off). The first live drone starts an ADS-B fetch. The app then fetches
  every 10 seconds while a drone has been heard within the last minute.
  With no live drones, it fetches every 30 seconds while the map is visible
  and pauses when the map is hidden. Errors extend the retry interval.
  The default adsb.lol search covers 10 km around this Mac, settable from
  5 to 30 km in Settings. When a live drone is more than 3 km away, the
  circle moves and grows so every live
  drone has 9 km around it covered (at most 30 km), and aircraft beyond it
  are dropped. There is no aircraft list and no aircraft count: an
  aircraft appears on the map only while it is in an alert, with a dashed
  one-minute projection and a bridge to the drone it threatens (or to
  this Mac, for low traffic near the user), labelled with that pair's
  numbers. Alerts sit above the drones in the sidebar and on the drone's
  card, and lead with the action (`GIVE WAY: DESCEND AND LAND D9A03`,
  `BE READY TO LAND DRONES`), then the geometry, the rule's words, the
  aircraft and the data age, each with **Show** to frame the drone and the
  aircraft; the drone's row carries a `GIVE WAY` tag. A small pill on the
  map gives the conflict watch's status (`conflict watch on, …, data 6 s
  old`, `TRAFFIC DATA STALE`, a failed fetch and its retry, no position).
  The rules are `firmware/common/traffic.h`, ported to `TrafficRules.swift`
  and tested on the same vectors. A new alert raises a notification that
  leads with the action (time-sensitive for warnings) at most once per
  drone-aircraft pair every 5 minutes. The menu bar item counts the drones
  heard in the last minute, turns into a warning triangle with `!` and the
  number of alerts while there are any, and lists the drones with their
  actions. The app pushes the aircraft to a receiver whose capabilities
  include `traffic` (the T5) every 10 s. The source can be pointed
  elsewhere with
  `defaults write dev.bentley.orecchino adsbURL 'https://…/{lat}/{lon}/{radius}'`
- Device › Plan Map for Receiver asks the receiver for its storage
  (`fs_stat`) and tiles (`fs_ls`) and plans a circle around this Mac, 3 km
  by default at zooms 12-15 (Settings: 1-30 km), with the board's rules
  (`tile_plan.h`, ported line for line to `TilePlan.swift`), showing e.g.
  `Map: 3 km z12–15 · 0.8 MB of 11.9 MB` or the shrunk plan; Send Map to
  Receiver then downloads and pushes the missing tiles, evicting tiles
  outside the plan only as far as the new ones need (never one inside it)
  and never filling the flash past its 1 MB reserve (a board already under
  it gets the difference back first); a plan tile the board holds as a
  CARTO `.png` is sent as a `.jpg` and its `.png` removed once the `.jpg`
  has landed
- A sidebar list and a detail card for each drone; missing data is shown
  as blank, never as fake zeros. An emergency or a failed ID signature is
  a complete label that never truncates (`EMERGENCY REPORTED`,
  `ID SIGNATURE INVALID`) and a distinct marker shape on the map, never
  colour alone
- The detail card leads with status, last heard, range from this Mac,
  height with the reference the aircraft transmitted (AGL or above
  take-off), speed and the aircraft-to-operator distance; radio details
  (RSSI, transports, MACs, evidence, counters) sit behind a collapsed
  "Technical details" section. The card is height-bounded and scrolls,
  and map fitting keeps aircraft out from under it
- One receiver-health state drives the toolbar badge, the status strip and
  the empty sidebar (no receiver / waiting for data / receiving / no
  heartbeat); with no receiver the sidebar offers a port picker and
  "Retry auto-detect". Tracks go stale after 60 s on every surface, the
  same minute the receivers use
- Names the model for DJI serial numbers (`DJI Mini 4 Pro`) from a table
  shared with the firmware, and flags a beacon whose SSID names a
  different serial than its Basic ID
- Flags a drone whose claimed operator position is more than 15 km away,
  and restarts a trail rather than drawing a jump no aircraft could make
- Finds the receiver's USB port by itself (skipping one another program
  holds), reconnects after unplugs, and reopens a port that has gone
  silent for 15 s; sets the receiver's clock whenever it connects and
  with each airspace-data refresh. `ORECCHINO_DEBUG=1` traces the port
  search to `~/Library/Logs/Orecchino/serial.log`; the variable has to be
  in the environment of the process, so run the binary from Terminal
  (`ORECCHINO_DEBUG=1 app/build/Orecchino.app/Contents/MacOS/Orecchino`), as an
  app opened from Finder never sees it
- Device > Match Log reads the receiver's match log: every drone it has
  lost track of, even while no Mac was connected, newest first, with the
  ones it still holds on top, with which TFR it was in (and whether it
  still was at the end) and its EU class where the receiver recorded
  them. After the first read it asks only for records it has not seen
  (`since`), and says how many rotated out of the receiver's ring before
  it could read them. It can be exported as CSV or cleared; clearing asks
  first (and offers to export before it), and what the Mac has read stays
  shown until the next read. Times need the receiver's clock, which the
  app sets on connect; records made before that say so instead of showing
  a wrong date
- A signature under the public test key (the test beacon's) reads
  `TEST KEY`, neutrally, never as a verified identity
- A demo mode with two simulated drones, so the UI can be tried with no
  hardware (and two simulated aircraft, one passing close): a persistent
  SIMULATION ACTIVE banner, a SIMULATED badge on every simulated row,
  marker and card, and "(N simulated)" in the count. Simulated aircraft
  are never pushed to a receiver
