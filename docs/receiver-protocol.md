# Receiver protocol

See [receiver hardware and pairing](hardware.md) for available transports and board capabilities.

## Data format

Each decoded broadcast is one JSON object per line:

```json
{"type":"rid","src":"ble","mac":"AA:BB:CC:DD:EE:FF","rssi":-61,"phy":"coded",
 "proto":2,
 "basic_id":[{"id_type":1,"ua_type":2,"uas_id":"1581F..."}],
 "loc":{"status":2,"lat":37.1234567,"lon":-122.1234567,"alt_geo":82.0,
        "alt_baro":80.5,"height":60.0,"height_ref":0,"speed":8.0,
        "vspeed":0.5,"dir":123,"ts":1801.2,
        "h_acc":10,"v_acc":3,"spd_acc":2,"ts_acc":3},
 "self_id":{"desc_type":0,"desc":"Survey"},
 "system":{"op_lat":37.12,"op_lon":-122.12,"op_alt":12.0,"op_loc_type":1,
           "area_count":1,"ts":238912345,"area_radius":0,
           "class_type":1,"cat_eu":1,"class_eu":2},
 "op_id":{"id_type":0,"id":"FIN87astrdge12k8"},
 "in_tfr":false}
```

Fields that are often missing are left out rather than sent as a
placeholder: a field is absent when the frame (or, for `auth` and the TFR
fields, the contact) did not carry it, or carried the value ASTM F3411
defines as unknown or undeclared. Codes are sent raw, as F3411 numbers them.

| Field | In | Meaning, and when it is absent |
| --- | --- | --- |
| `vspeed` | `loc` | Vertical speed, m/s; absent when unknown |
| `h_acc` | `loc` | Horizontal accuracy code: 1 < 18.52 km (10 NM) … 9 < 30 m, 10 < 10 m, 11 < 3 m, 12 < 1 m |
| `v_acc`, `baro_acc` | `loc` | Geodetic and barometric altitude accuracy codes: 1 < 150 m, 2 < 45 m, 3 < 25 m, 4 < 10 m, 5 < 3 m, 6 < 1 m |
| `spd_acc` | `loc` | Speed accuracy code: 1 < 10 m/s, 2 < 3 m/s, 3 < 1 m/s, 4 < 0.3 m/s |
| `ts_acc` | `loc` | Timestamp accuracy code: the accuracy in tenths of a second (1–15) |
| (the five above) | `loc` | Absent when 0 (unknown), and for a GB 46750 value past 15 |
| `area_count` | `system` | Aircraft in the operating area or group (always sent with `system`; 0 for GB 46750, which has none) |
| `area_radius` | `system` | Radius of the area, m (10 m steps; 0 for a single aircraft); absent for GB 46750 |
| `area_ceiling`, `area_floor` | `system` | Top and bottom of the area, m WGS-84; absent when unknown and for GB 46750 |
| `class_type` | `system` | UA classification type: 1 = EU; absent when undeclared (0) and for GB 46750 |
| `cat_eu`, `class_eu` | `system` | Only when `class_type` is 1: EU category (1 Open, 2 Specific, 3 Certified) and class (1–7 = C0–C6); absent when undeclared |
| `auth_ts` | `auth` | Timestamp of the Authentication set's page 0, seconds since 2019-01-01 00:00 UTC; absent until page 0 of the set being held has arrived |
| `in_tfr` | top level | Whether the contact's last position is inside one of the TFRs a host pushed (`tfr_add`); absent until a host has pushed TFRs, and while the contact has no position |
| `tfr_id` | top level | The `id` of that TFR (at most 15 characters), only with `"in_tfr":true` |

All of them add up to about 225 bytes on the longest possible line (996
bytes, well inside the 1,536-byte line buffer); a typical DJI pack line
gains 60 to 90.

Any device that speaks this format over a serial port can feed the Mac app —
an SDR pipeline works just as well as the ESP32 receivers.

A transmitter repeating an identical frame (a BLE advertisement is resent
many times a second) is reported at most once a second per path; the
contact on the receiver still counts every copy. Any change in the frame
is reported at once.

Every line says which wire format spoke: `"proto"` is the ASTM F3411
protocol version from the message header, and `"fmt":"gb46750"` replaces
it for a GB 46750-2025 packet, which the receivers decode into the same
fields (its registration mark becomes a second, CAA-type `basic_id`). A
Wi-Fi beacon's SSID rides along as `"ssid"`; when it follows DJI's
`RID-<serial>` convention, `"ssid_id_match"` says whether that serial
agrees with the Basic ID message, so a broadcast at odds with itself is
visible. Positions in the no-fix band DJI encoders emit around 0,0 are
dropped before they reach the track.

When a drone sends signed Authentication messages, the receiver adds an
`"auth"` field with a `state` of `id_valid`, `test_key`, `invalid`,
`partial`, `unknown_key`, or `none`. Read `id_valid` narrowly: it means the drone's
**ID** was signed by a key the receiver trusts. The position is not
signed, and old signatures are not rejected, so a valid state is never a
reason to trust where a drone claims to be. Pages are collected per
aircraft, so a signature spread over several single-message advertisements
(BLE4 legacy) still verifies; from then on every line for that aircraft
carries the `auth` field with the verdict of the last complete set.
`test_key` is a signature under the public test key this repository
publishes for the test beacon (`firmware/common/odid_auth.h`): anyone can
make one, so it is its own state, shown as `TEST KEY`, never as a verified
ID. A build that wants the bench beacon to read `id_valid` (to exercise
that path of a UI) defines `ORECCHINO_TRUST_TEST_KEY`.

### A DJI Wi-Fi device without Remote ID

```json
{"type":"dji_wifi","mac":"0C:9A:E6:01:02:03","rssi":-58,"ch":6,"ssid":"DJI-MINI4PRO-A1B2"}
```

A Wi-Fi beacon or probe response whose sender's address is in DJI's block
`0C:9A:E6`, with no Remote ID in the frame. A DJI aircraft in QuickTransfer
(sending its footage to a phone) puts up such an access point, usually on
the ground. The line says a DJI device is near and how strongly it was
heard. It does not say which device, that it is an aircraft, or where it
is: DJI has other address blocks, and other DJI products may use this one.
It makes no contact on a board's screen and no match-log record.

`ch` is the channel it was heard on; `ssid` is left out when the network
hides its name. One address is reported at most once every 2 seconds (the
last 8 addresses are remembered; with more than that around, a ninth is
still reported). A frame from this block that does carry Remote ID is a
`rid` line and nothing else. A build that listens for these says so with
`dji_wifi` in `caps`, so a host can tell "none heard" from "never listened
for". The Mac and phone apps ignore the line.

### Board lines

Once at boot, and a heartbeat every 2 seconds:

```json
{"type":"boot","fw":"orecchino","ver":"0.7.0","board":"lilygo-t5-epaper-s3-pro","wifi":true,
 "ble":true,"ble_ext":true,"caps":["log","log_since","tfr","tiles","wifi","traffic","dji_wifi"],
 "display":true,"vcom":1560,"mode":"rx"}
{"type":"hb","up":123456,"wifi_frames":8812,"ble_advs":20431,"rid":312,"dropped":0,
 "ch":6,"ble":true,"ble_ext":true,"rid_paused":false,"caps":[...],"ble_drop":3,"ble_rx_drop":1,"usb_drop":12,"rx_stack":2140}
```

`wifi`, `ble` and `ble_ext` say whether the Wi-Fi sniffer, BLE scanning and
BT5 extended scanning started. `caps` is the board's capability list (as
in the BLE Device Info, above); the heartbeat carries it every fifth beat,
for an app that attaches after boot. Boards add their own boot fields
(`display`, `vcom`, `mode`). `rid_paused` reports a deliberate pause in
Remote ID detection, such as while the SenseCAP spectrum analyzer uses the
radios. Older firmware may omit the field. Optional heartbeat fields: `ble_drop` and
`ble_rx_drop`, lines dropped going to and coming from the phone, and
`usb_drop`, lines dropped on the way to USB, when there were any, and
`rx_stack`, the decode task's least free stack in bytes. A line is dropped
only when its host stops reading: every board writes USB and BLE from a
task of its own, so a Mac that closes the port with the cable in (the USB
CDC driver then blocks each write for up to 2 s) costs detections nothing.
The live feed (`rid`, `dji_wifi`, `hb`) goes first; a reply waits up to 250 ms for
room, and a reply that was cut says so (`log_done` below).

### Commands

Hosts (the Mac app over USB, the phone app over BLE) send commands the
same way, one JSON object per line of at most 1,600 bytes; a reply goes
only to the host that asked.

| Command | What it does |
| --- | --- |
| `{"cmd":"set_time","utc":1790000000}` | Sets the clock the match log (and screens) use. A time before 2024 or past 2106 is refused. The T5 also sets its RTC and answers `{"type":"time","utc":…,"set":true,"rtc":"2026-09-23T12:00:00Z"}` with what the RTC chip reads back (`"rtc":null` when it cannot vouch for it), or, for a `utc` it refuses, `{"type":"time","set":false,"rtc":null,"err":"bad utc"}` |
| `{"cmd":"set_home","lat":…,"lon":…,"acc":12,"src":"phone"}` | The observer's position; `src` optional, `acc` (metres) accepted and ignored. Out-of-range or missing coordinates are ignored |
| `{"cmd":"feed","on":true}` | The live feed on or off for this link (over BLE it starts off; USB always has it); answers `feed_status` |
| `tfr_clear`, `{"cmd":"tfr_add","id":"…","pts":[[lat,lon],…]}` | The flight restrictions around the host: at most 16 polygons of 3 to 24 points (points past 24 are dropped) |
| `{"cmd":"log_get"}`, `log_clear` | The match log (below); `log_clear` empties it, saves it at once and sends `log_cleared` to every connected host (as the boards' own CLEAR HISTORY does) |
| `fs_ls`, `fs_begin`, `fs_data`, `fs_end`, `fs_rm`, `fs_stat` | Map tile sync (SenseCAP and T5; the T-Embed and AMOLED answer `fs_err`) |
| `traffic`, `traffic_done` | ADS-B aircraft for the traffic rules (boards with `traffic` in `caps`, the T5) |
| `wifi_status`, `wifi_scan`, `wifi_join`, `wifi_forget`, `wifi_mode`, `wifi_config` | The T5's Wi-Fi (below) |
| `gauge` | The fuel gauge and charger (T5 and T-Embed): `{"type":"gauge","profile":"ok","cell_mah":1500,"soc":…,"mv":…,"ma":…,"remaining_mah":…,"full_mah":…,"design_mah":…,"cycles":…,"soh":…,"learning":{"full":…,"vdq":…,"edv2":…},"battery_status":…,"operation_status":…,"charger":{"state":"fast","ichg_ma":…,"vreg_mv":…,"iinlim_ma":…,"part":…}}` (`profile`: whether this boot found the cell profile in place, `ok`, or wrote it, `provisioned`; `ma` negative while discharging, `null` when unread; `learning`: the cycle's milestones, `full` once a charge has finished, `vdq` while the discharge after it still counts for learning, `edv2` once it reaches the low threshold; the status words raw, as TI's BQ27220 manual lays them out; `charger`: the BQ25896's state, `not_charging`, `pre_charge`, `fast` or `done`, its fast-charge current, termination voltage and input limit, and its part register (REG14, 70 on a BQ25896), or `null` without one). For following a learning cycle, above |

Tile sync writes only `/tiles/<z>/<x>/<y>.jpg` or `.png` (decimal
numbers, checked by `firmware/common/tile_path.h`), 64 KB at most for a
`.jpg` (the boards cannot decode a bigger one; the T5's own fetch keeps the
same cap), 256 KB for a `.png`, and never more than the filesystem can
hold, and `fs_rm` removes only plain paths inside `/tiles` (never the
basemap mark `/tiles/.src`); anything else is refused with `fs_err`. The
receiver stages a tile until `fs_end` verifies the declared byte count and
CRC. A short write or interrupted transfer discards the staging file and
preserves the installed tile. `{"cmd":"fs_stat"}`
(optionally with `"lat"`, `"lon"`; else the board's position) answers
`{"type":"fs_stat","total":…,"used":…,"free":…,"reserve":1048576,"tiles":…,"tile_bytes":…,"avg_tile":…,"capacity":…,"max_radius_km":…}`
(bytes; `avg_tile` is used bytes per tile once 20 exist, else 12288;
`capacity` what maps may use; `max_radius_km` the largest zoom 12-15
circle that fits there), so an app can plan a push the same way
(`firmware/common/tile_plan.h`).

### Match log

`log_get` answers with one line per ended record, oldest first, then one
per contact still being tracked, then a `log_done` line:

```json
{"type":"log","seq":7,"i":7,"active":false,"uas":"1581F5FHD23AB00D","mac":"60:60:1F:AA:BB:CC",
 "srcs":5,"fmts":1,"ua_type":2,"first":1790000000,"last":1790000312,"dur":312,
 "lat":37.80390,"lon":-122.46400,"max_h":118,"peak_rssi":-58,
 "auth_state":"none","tfr":true,"in_tfr":false,"tfr_id":"6/3221","emerg":false,
 "class_type":1,"cat_eu":1,"class_eu":2,"msgs":644}
{"type":"log","seq":null,"i":null,"active":true,"uas":"1581F20000D9A03",...}
{"type":"log_done","n":1,"live":1,"total":8,"clock":true,"next":8,"oldest":7,"log_id":2895061287}
```

`srcs` is a bit mask (1 Wi-Fi beacon, 2 NAN, 4 BLE), `fmts` another (1 ASTM
F3411, 2 GB 46750). `first` and `last` are UTC seconds, 0 when the clock was
not set when the record was made; `clock` in `log_done` says whether it is
set now. `tfr` says the contact was inside a pushed TFR at some point,
`in_tfr` whether it still was at its last position (for a live contact:
now), and `tfr_id` names the TFR it was last inside (cut to 14 characters;
absent when it never was). `class_type`, `cat_eu` and `class_eu` are the
last System message's UA classification, as on the `rid` line and absent
when undeclared. Records written by firmware before these fields existed
are kept, and read back without them. An ended record's `seq` numbers it for good (`i` is the same
number, kept for older clients); a live contact has `"active":true` and
`"seq":null`, and gets its number only when it ends. `total` counts every
record ever written.

Incremental sync: store `next` and ask `{"cmd":"log_get","since":<next>}`
next time; only records with `seq >= since` come back, and live contacts
always come again (still live, or ended with their number), so nothing is
skipped. `oldest` is the lowest `seq` still held: a cursor below it has
missed records that rotated out of the 48-record ring. A cursor above
`total` means the log was cleared (or this is another receiver): start
again from `oldest`. `log_id` names the log the numbers belong to: random
at first, changed by every clear, kept across resets. Store it beside the
cursor and, when it differs, start again from `oldest` — that is how a
client away while the log was cleared and refilled past its cursor finds
out. A clear, from any app or from the board's own CLEAR HISTORY, is also
announced to every connected host as `{"type":"log_cleared","log_id":<the new id>}`.
`"after_utc":<s>` additionally keeps only records and
live contacts last heard at or after that UTC second.

A reply can be cut: a client that stops reading (a phone in the
background, a Mac that closed the port) makes the board drop the lines it
cannot queue. When that happens inside a `log_get`, the records that
arrived are good, the reply stops there, and its `log_done` carries
`"err":"dropped"` with `next` set to the `since` that was asked for, so the
client asks again from the same cursor rather than skip the records it
never got. A `log_get` with no `log_done` within a few seconds (the
`log_done` itself was dropped) means the same: ask again.

### Traffic lines

The Mac and phone apps push the ADS-B aircraft they fetch to a receiver
that takes them, every 10 seconds, at most 6 aircraft per line, nearest
first, then a `traffic_done` that installs the set (an empty set when none
came before it):

```json
{"cmd":"traffic","t":1727000000,"age_s":2,"ac":[{"hex":"a1b2c3","cs":"UAL123","ty":"B738",
 "lat":37.8,"lon":-122.4,"altg_m":820,"altb_ft":2650,"gs_kt":180,"trk":270,"vr_fpm":-640,
 "sq":"7700","em":1,"age_s":3},{"hex":"a0ad1d","cs":"UAL1668","lat":37.62,"lon":-122.39,
 "gnd":1,"gs_kt":0,"age_s":24}]}
{"cmd":"traffic_done","n":2,"age_s":2}
```

`gnd` marks an aircraft on the ground. Every field, and how the rules use
it, is documented at the top of `firmware/common/traffic.h`.

### T5 Wi-Fi lines

`{"cmd":"wifi_status"}` answers a `wifi_status` line (state, mode,
interval, network, IP, channel, signal, last sync, ADS-B age, TFRs and
aircraft held, saved networks, `adsb_km`, `tile_km`, `tile_max_km` once a
tile sync has planned, `"position":false` when the board has no
position to fetch for, and `"paused":"phone"` while a connected phone
pauses its automatic Wi-Fi). `{"cmd":"wifi_scan"}` answers one
`{"type":"wifi_net","ssid":…,"rssi":…,"secure":…,"saved":…,"ch":…}` per
network, then `wifi_scan_done`. `{"cmd":"wifi_join","ssid":…,"psk":…}`
(no `psk`: the saved one; `""`: open), `{"cmd":"wifi_forget","ssid":…}` and
`{"cmd":"wifi_mode","mode":"off|sync|stay","every_min":15}` and
`{"cmd":"wifi_config","adsb_km":10,"tile_km":3}` (either or both: the
ADS-B radius, 5-30 km, and the map radius, 1 km to what fits) answer
`wifi_status`, and are refused with
`{"type":"wifi_err","cmd":…,"reason":…}` unless they come over the paired
BLE link or the T5's Wi-Fi setup screen was opened in the last 5 minutes.
Every host also sees `{"type":"net","state":…}` lines as the board joins,
syncs (`"synced"`, with what worked, what failed, its internal-RAM
figures, the ADS-B radius asked for and the map plan: `"map"`,
`"map_tiles"`, `"map_have"`, `"tile_max_km"`, `"storage_full"`), loses or
leaves a network, and pauses for a phone (`"paused"`, `"reason":"phone"`,
then `"idle"`; the interrupted sync's own `"synced"` report follows, marked
`"phone":"cancelled"` with the jobs it cut in `"cancelled"`, or
`"phone":"completed before pause"`) or resumes (`"resumed"`). The exact fields are in the header of
`firmware/common/net_sync.h`.
