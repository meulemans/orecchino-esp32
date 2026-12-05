// Part of orecchino-esp32. SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orecchino_mobile/core/droneguide/droneguide.dart';
import 'package:orecchino_mobile/core/protocol/line_codec.dart';
import 'package:orecchino_mobile/core/protocol/messages.dart';
import 'package:orecchino_mobile/core/traffic/adsb_source.dart';

File _fixture(String path) => File('../tests/vectors/$path');

void main() {
  test('shared Droneguide snapshot and import activity contract', () async {
    final scenarios = jsonDecode(
      _fixture('droneguide/scenarios.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final payload = _fixture('droneguide/snapshot.geojson').readAsBytesSync();
    var now = DateTime.parse(scenarios['snapshotAt'] as String);
    final client = MockClient((_) async => http.Response.bytes(payload, 200));
    final service = DroneguideService(
      persistent: false,
      client: client,
      now: () => now,
    );
    addTearDown(client.close);
    addTearDown(service.dispose);
    service.setForeground(false);
    await service.initialize();

    void check(String source, String steps) {
      final snapshot = service.snapshot;
      expect(snapshot?.source, source);
      expect(snapshot?.zones.map((zone) => zone.id), scenarios['zoneIds']);
      expect(snapshot?.unknownAltitudeCount, scenarios['unknownAltitudeCount']);
      for (final step
          in (scenarios[steps] as List).cast<Map<String, dynamic>>()) {
        now = DateTime.parse(step['at'] as String);
        expect(service.stale, step['stale'], reason: '$source at $now');
        expect(
          service.visibleZones.map((zone) => zone.id),
          step['activeIds'],
          reason: '$source active at $now',
        );
        expect(
          snapshot?.zones
              .where((zone) => service.activityFor(zone) == null)
              .map((zone) => zone.id),
          step['unknownIds'],
          reason: '$source unknown at $now',
        );
      }
    }

    await service.setActiveOnly(true);
    await service.setAutoRefresh(true);
    await service.refresh();
    check('live', 'live');

    await service.importBytes(payload, filename: 'snapshot.geojson');
    check('import', 'imported');
  });

  test('shared receiver contract survives split notifications', () {
    final codec = LineCodec();
    final bytes = _fixture('protocol/receiver.ndjson').readAsBytesSync();
    final messages = <HostMessage?>[];
    for (final byte in bytes) {
      messages.addAll(codec.feed([byte]).map(HostMessage.parse));
    }
    expect(messages.map((message) => message?.type), [
      'hb',
      'hb',
      'hb',
      'log',
      'log_done',
      'log_cleared',
    ]);

    final older = messages[0] as HeartbeatMessage;
    expect(older.uptimeMs, 1000);
    expect(older.usbDrops, isNull);
    expect(older.bleExtActive, isNull);
    expect(older.ridPaused, isNull);

    final modern = messages[1] as HeartbeatMessage;
    expect(modern.uptimeMs, 2000);
    expect(modern.usbDrops, 12);
    expect(modern.bleDrops, 3);
    expect(modern.bleExtActive, isTrue);
    expect(modern.ridPaused, isTrue);

    final clearedCounters = messages[2] as HeartbeatMessage;
    expect(clearedCounters.uptimeMs, 3000);
    expect(clearedCounters.usbDrops, isNull);
    expect(clearedCounters.bleDrops, isNull);
    expect(clearedCounters.ridPaused, isFalse);

    final record = messages[3] as LogRecordMessage;
    expect(record.seq, 7);
    expect(record.uasId, 'SYNTHETIC-01');
    expect(record.active, isFalse);
    final done = messages[4] as LogDoneMessage;
    expect(done.nextSeq, 8);
    expect(done.logId, 41);
    expect((messages[5] as LogClearedMessage).logId, 42);
  });

  test('shared ADS-B snapshot validates count before filtering aircraft', () {
    final fixture = jsonDecode(
      _fixture('net/adsb_lol_snapshot_contract.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final received = fixture['receivedMs'] as int;
    final cases = (fixture['cases'] as List).cast<Map<String, dynamic>>();
    for (final item in cases) {
      final name = item['name'] as String;
      final body = jsonEncode(item['body']);
      if (item['reject'] == true) {
        expect(
          () => AdsbSource.parse(body, received),
          throwsFormatException,
          reason: name,
        );
      } else {
        final aircraft = AdsbSource.parse(body, received);
        expect(aircraft.map((a) => a.hex), item['ids'], reason: name);
        expect(
          aircraft.map((a) => received - a.seenMs),
          item['agesMs'],
          reason: name,
        );
      }
    }
  });
}
