// SPDX-License-Identifier: GPL-3.0-or-later
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"
)

func contractFixture(t *testing.T, name ...string) []byte {
	t.Helper()
	dir := filepath.Join("..", "tests", "vectors")
	data, err := os.ReadFile(filepath.Join(append([]string{dir}, name...)...))
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestSharedDroneguideContract(t *testing.T) {
	type activityCase struct {
		At         time.Time
		Stale      bool
		ActiveIDs  []string
		UnknownIDs []string
	}
	var fixture struct {
		SnapshotAt           time.Time
		ZoneIDs              []string
		UnknownAltitudeCount int
		Live                 []activityCase
		Imported             []activityCase
	}
	if err := json.Unmarshal(contractFixture(t, "droneguide", "scenarios.json"), &fixture); err != nil {
		t.Fatal(err)
	}
	raw := contractFixture(t, "droneguide", "snapshot.geojson")
	for _, source := range []struct {
		Name  string
		Live  bool
		Cases []activityCase
	}{
		{"live", true, fixture.Live},
		{"imported", false, fixture.Imported},
	} {
		t.Run(source.Name, func(t *testing.T) {
			zones, omitted, err := parseDroneguideSnapshot(raw, source.Live)
			if err != nil {
				t.Fatal(err)
			}
			snapshot := &droneguideSnapshot{UpdatedAt: fixture.SnapshotAt}
			snapshot.selectAltitudeBand(zones, omitted)
			if source.Live {
				snapshot.SnapshotAt = &fixture.SnapshotAt
			}
			service := droneguideService{
				shown: snapshot, state: "ready",
				config: droneguideDiskState{LiveEnabled: source.Live, ActiveOnly: true},
			}
			for _, step := range source.Cases {
				t.Run(step.At.Format(time.RFC3339), func(t *testing.T) {
					view := service.snapshot(true, step.At)
					var ids, active, unknown []string
					for _, zone := range *view.Zones {
						ids = append(ids, zone.ID)
						switch zone.Activity {
						case "active":
							active = append(active, zone.ID)
						case "unknown":
							unknown = append(unknown, zone.ID)
						}
					}
					if !slices.Equal(ids, fixture.ZoneIDs) || view.UnknownAltitudeCount != fixture.UnknownAltitudeCount {
						t.Errorf("altitude filter selected %v with %d unknown heights", ids, view.UnknownAltitudeCount)
					}
					if view.Stale != step.Stale || !slices.Equal(active, step.ActiveIDs) || !slices.Equal(unknown, step.UnknownIDs) {
						t.Errorf("stale=%v, active=%v, unknown=%v; want %v, %v, %v",
							view.Stale, active, unknown, step.Stale, step.ActiveIDs, step.UnknownIDs)
					}
				})
			}
		})
	}
}

func TestSharedReceiverContract(t *testing.T) {
	// Replay a USB stream split across reads, using CRLF as a serial terminal may.
	raw := bytes.ReplaceAll(contractFixture(t, "protocol", "receiver.ndjson"), []byte("\n"), []byte("\r\n"))
	var messages []map[string]any
	buffer := serialLineBuffer{}
	for start := 0; start < len(raw); start += 7 {
		buffer.feed(raw[start:min(start+7, len(raw))], func(line []byte) {
			messages = append(messages, receiverMessage(t, string(line)))
		})
	}
	if len(messages) != 6 {
		t.Fatalf("decoded %d lines, want 6", len(messages))
	}

	r := NewReceiver()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	connection := &receiverConnection{ctx: ctx, cancel: cancel}
	r.connection = connection
	r.resetPortLocked("COM6")
	now := time.Now()
	accepted, syncClock := r.ingestSerial(connection, messages[0], now)
	older := r.Snapshot()
	if !accepted || !syncClock || older.Stats.UptimeMS != 1000 || older.Stats.USBDrop != nil || older.Stats.RIDPaused != nil || len(older.Capabilities) != 0 {
		t.Fatalf("old heartbeat: %+v", older)
	}
	r.ingestSerial(connection, messages[1], now)
	modern := r.Snapshot()
	if modern.Stats.UptimeMS != 2000 || intValue(modern.Stats.USBDrop, -1) != 12 ||
		intValue(modern.Stats.BLEDrop, -1) != 3 || intValue(modern.Stats.BLERxDrop, -1) != 1 ||
		modern.Stats.RIDPaused == nil || !*modern.Stats.RIDPaused ||
		!slices.Equal(modern.Capabilities, []string{"log", "log_since"}) {
		t.Fatalf("new heartbeat: %+v", modern)
	}
	r.ingestSerial(connection, messages[2], now)
	if stats := r.Snapshot().Stats; stats.UptimeMS != 3000 || stats.USBDrop != nil || stats.BLEDrop != nil || stats.BLERxDrop != nil ||
		stats.RIDPaused == nil || *stats.RIDPaused {
		t.Fatalf("heartbeat did not resume or clear optional counters: %+v", stats)
	}

	mock := &mockDevice{}
	device := newDeviceAPI(mock, t.TempDir())
	mock.onSend = func(command map[string]any) error {
		switch command["cmd"] {
		case "log_get":
			mock.queue(messages[3:5]...)
		case "log_clear":
			mock.queue(messages[5])
		default:
			t.Fatalf("unexpected receiver command: %v", command)
		}
		return nil
	}
	read := httptest.NewRecorder()
	device.readLog(read, httptest.NewRequest(http.MethodPost, "/api/device/log/read", nil))
	log := device.logSnapshot()
	if read.Code != http.StatusOK || len(log.Entries) != 1 ||
		intValue(log.LogID, -1) != 41 || intValue(log.Cursor, -1) != 8 ||
		intValue(logSequence(log.Entries[0]), -1) != 7 || deviceString(log.Entries[0], "uas") != "SYNTHETIC-01" {
		t.Fatalf("log read HTTP %d: %+v", read.Code, log)
	}
	cleared := httptest.NewRecorder()
	device.clearLog(cleared, httptest.NewRequest(http.MethodPost, "/api/device/log/clear", nil))
	log = device.logSnapshot()
	if cleared.Code != http.StatusOK || len(log.Entries) != 1 || !log.ClearedSinceRead ||
		intValue(log.LogID, -1) != 42 || intValue(log.Cursor, -1) != 0 {
		t.Fatalf("log clear HTTP %d: %+v", cleared.Code, log)
	}
}

// Keep the local copies usable by a standalone Windows source package while
// detecting any unreviewed drift from the canonical cross-platform fixtures.
func TestWindowsTrafficFixtureCopies(t *testing.T) {
	canonical, err := filepath.Glob(filepath.Join("..", "tests", "vectors", "traffic", "*.json"))
	if err != nil || len(canonical) == 0 {
		t.Fatalf("no canonical traffic fixtures: %v", err)
	}
	local, err := filepath.Glob(filepath.Join("testdata", "traffic", "*.json"))
	if err != nil {
		t.Fatal(err)
	}
	var expected, actual []string
	for _, path := range canonical {
		name := filepath.Base(path)
		if name == "host_lines.json" {
			continue // Board-only protocol fixtures.
		}
		expected = append(expected, name)
	}
	for _, path := range local {
		actual = append(actual, filepath.Base(path))
	}
	if !slices.Equal(actual, expected) {
		t.Fatalf("local traffic fixture names %v do not match canonical %v", actual, expected)
	}
	for _, name := range expected {
		t.Run(name, func(t *testing.T) {
			got, err := os.ReadFile(filepath.Join("testdata", "traffic", name))
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(got, contractFixture(t, "traffic", name)) {
				t.Errorf("Windows traffic fixture differs from tests/vectors/traffic/%s", name)
			}
		})
	}
}

func TestSharedADSBSnapshotContract(t *testing.T) {
	var fixture struct {
		ReceivedMS int64
		Cases      []struct {
			Name   string
			Body   json.RawMessage
			IDs    []string
			AgesMS []int64
			Reject bool
		}
	}
	raw := contractFixture(t, "net", "adsb_lol_snapshot_contract.json")
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatal(err)
	}
	received := time.UnixMilli(fixture.ReceivedMS)
	for _, test := range fixture.Cases {
		t.Run(test.Name, func(t *testing.T) {
			aircraft, err := airParseADSB(test.Body, received)
			if test.Reject {
				if err == nil {
					t.Fatal("invalid snapshot accepted")
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			var ids []string
			var ages []int64
			for _, position := range aircraft {
				ids = append(ids, position.ID)
				ages = append(ages, received.Sub(position.Seen).Milliseconds())
			}
			if !slices.Equal(ids, test.IDs) || !slices.Equal(ages, test.AgesMS) {
				t.Errorf("got ids %v and position ages %v ms; want %v and %v ms", ids, ages, test.IDs, test.AgesMS)
			}
		})
	}
}
