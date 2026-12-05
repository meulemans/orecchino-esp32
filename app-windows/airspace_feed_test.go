// Part of orecchino-esp32. SPDX-License-Identifier: GPL-3.0-or-later.
package main

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestAirADSBEmptyAndIncompleteReplies(t *testing.T) {
	now := time.Unix(1_790_190_047, 0)
	valid := []string{
		`{"ac":[]}`, `{"total":0}`, `{"ac":null,"now":1}`,
		`{"ac":null,"total":0}`, `{"ac":[{"hex":"abc123"}],"total":1}`,
	}
	for _, body := range valid {
		reply, err := airReadADSBReply([]byte(body), now, "")
		if err != nil || len(reply.Aircraft) != 0 || !reply.AsOf.Equal(now) {
			t.Errorf("%s: %+v %v", body, reply, err)
		}
	}
	invalid := []string{
		`{}`, `{"ac":null}`, `{"ac":null,"total":2}`, `{"total":2}`,
		`{"ac":"unknown","total":0}`, `{"ac":[],"total":2}`,
		`{"ac":[],"total":false}`, `{"ac":null,"now":"today"}`,
	}
	for _, body := range invalid {
		if _, err := airReadADSBReply([]byte(body), now, ""); !errors.Is(err, errAirInvalidReply) {
			t.Errorf("%s: expected malformed reply, got %v", body, err)
		}
	}
}

func TestAirADSBTransportAndSourceAge(t *testing.T) {
	now := time.Now().Truncate(time.Millisecond)
	body := fmt.Sprintf(`{"now":%d,"total":1,"ac":[{"hex":"abc123","lat":50,"lon":4,"seen_pos":2}]}`, now.Add(-time.Second).UnixMilli())
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Cache-Control") != "no-cache" {
			t.Error("request should require cache revalidation")
		}
		w.Header().Set("Age", "8")
		_, _ = fmt.Fprint(w, body)
	}))
	defer server.Close()
	reply, err := airFetch(context.Background(), server.Client(), server.URL+"/{lat}/{lon}/{radius}",
		airArea{Center: GeoPoint{Lat: 50, Lon: 4}, RadiusM: 10000})
	if err != nil || len(reply.Aircraft) != 1 {
		t.Fatalf("fetch failed: %+v %v", reply, err)
	}
	if reply.ReceivedAt.Sub(reply.AsOf) < 8*time.Second || reply.AsOf.Sub(reply.Aircraft[0].Seen) != 2*time.Second {
		t.Fatalf("cached position age was reset: %+v", reply)
	}
	for _, test := range []struct {
		now    time.Time
		header string
	}{
		{now: now, header: "41"},
		{now: now.Add(31 * time.Second)},
		{now: now.Add(-35 * time.Second)},
	} {
		if _, err := airReadADSBReply([]byte(body), test.now, test.header); !errors.Is(err, errAirStaleReply) {
			t.Errorf("older or skewed reply accepted at %v (%s): %v", test.now, test.header, err)
		}
	}
}

func TestAirADSBLastGoodStatusSurvivesInvalidAndStaleRefresh(t *testing.T) {
	now := time.Unix(1_790_190_047, 0)
	area := airArea{Center: GeoPoint{Lat: 50, Lon: 4}, RadiusM: 10000}
	run := airTrafficRun{Demand: airMapDemand}
	apply := func(body string, when time.Time) {
		reply, err := airReadADSBReply([]byte(body), when, "")
		run.accept(airFetchResult{Reply: reply, Err: err, Area: area}, when, run.Demand, defaultTrafficSource)
	}
	body := fmt.Sprintf(`{"now":%d,"ac":[{"hex":"abc123","lat":50,"lon":4,"seen_pos":2}]}`, now.UnixMilli())
	apply(body, now)
	if run.dataState(now) != "fresh" || len(run.Aircraft) != 1 || !run.LastSuccess.Equal(now) {
		t.Fatalf("valid feed not installed: %+v", run)
	}
	apply(`{"ac":null,"total":3}`, now.Add(15*time.Second))
	if run.dataState(now.Add(15*time.Second)) != "fresh" || run.FetchErrorCode != "unexpected_reply" ||
		!run.LastSuccess.Equal(now) || len(run.Aircraft) != 1 || !run.nextFetch().Equal(now.Add(35*time.Second)) {
		t.Fatalf("malformed feed changed the last good picture or retry: %+v", run)
	}
	apply(body, now.Add(35*time.Second))
	if run.dataState(now.Add(35*time.Second)) != "stale" || run.FetchErrorCode != "stale_reply" ||
		!run.LastSuccess.Equal(now) || len(run.Aircraft) != 1 {
		t.Fatalf("replayed feed erased last good data or refreshed it: %+v", run)
	}
	apply(`{"ac":[],"total":0}`, now.Add(80*time.Second))
	if run.dataState(now.Add(80*time.Second)) != "empty" || len(run.Aircraft) != 0 || run.FetchErrorCode != "" {
		t.Fatalf("valid empty reply did not clear the error: %+v", run)
	}
	apply(`{"ac":[{"hex":"abc123"}],"total":1}`, now.Add(110*time.Second))
	if run.dataState(now.Add(110*time.Second)) != "no_positions" {
		t.Fatalf("entries without a usable position marked as an explicitly empty reply: %+v", run)
	}
}
