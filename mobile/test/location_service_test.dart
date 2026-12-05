// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:orecchino_mobile/core/location/location_service.dart';
import 'package:orecchino_mobile/core/power/power_policy.dart';

class FakeGeolocator extends GeolocatorPlatform {
  final changes = StreamController<ServiceStatus>.broadcast();
  final positionStreams = <StreamController<Position>>[];
  final currentRequests = <(LocationSettings, Completer<Position>)>[];
  final streams = <LocationSettings>[];
  Completer<void>? cancellation;
  bool enabled = true;
  LocationPermission permission = LocationPermission.whileInUse;
  int serviceChecks = 0;
  int permissionRequests = 0;

  StreamController<Position> get positions => positionStreams.last;

  @override
  Future<bool> isLocationServiceEnabled() async {
    serviceChecks++;
    return enabled;
  }

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<LocationPermission> requestPermission() async {
    permissionRequests++;
    return permission;
  }

  @override
  Stream<ServiceStatus> getServiceStatusStream() => changes.stream;

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    streams.add(locationSettings!);
    positionStreams.add(StreamController(onCancel: () async {
      await cancellation?.future;
    }));
    return positions.stream;
  }

  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) {
    final completer = Completer<Position>();
    currentRequests.add((locationSettings!, completer));
    return completer.future;
  }

  void setEnabled(bool value) {
    enabled = value;
    changes.add(value ? ServiceStatus.enabled : ServiceStatus.disabled);
  }

  Future<void> close() async {
    await changes.close();
    for (final stream in positionStreams) {
      if (!stream.isClosed) await stream.close();
    }
  }
}

Position fix(double lat, int seconds) => Position(
      latitude: lat,
      longitude: 4.35,
      timestamp: DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
      accuracy: 10,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

void main() {
  const android = TargetPlatformVariant({TargetPlatform.android});
  const ios = TargetPlatformVariant({TargetPlatform.iOS});
  late FakeGeolocator platform;
  late LocationService service;
  late int clockMs;

  setUp(() {
    final original = GeolocatorPlatform.instance;
    platform = FakeGeolocator();
    GeolocatorPlatform.instance = platform;
    clockMs = 20_000;
    service = LocationService(clock: () => clockMs)
      ..configure(precision: LocationPrecision.high, compassHz: 0);
    addTearDown(() async {
      service.dispose();
      GeolocatorPlatform.instance = original;
      await platform.close();
    });
  });

  testWidgets('starts a bounded request alongside the stream and keeps a newer streamed fix', (tester) async {
    await service.resume();
    expect(platform.serviceChecks, 0);

    await Future.wait<void>([service.start(), service.start(), service.resume()]);
    expect(platform.serviceChecks, 1);
    expect(platform.streams, hasLength(1));
    expect(platform.currentRequests, hasLength(1));
    expect((platform.currentRequests.single.$1 as AndroidSettings).forceLocationManager, isFalse);
    expect(platform.currentRequests.single.$1.timeLimit, const Duration(seconds: 10));
    expect(service.problem, 'Finding your position');

    platform.positions.add(fix(51, 10));
    await tester.pump();
    platform.currentRequests.single.$2.complete(fix(50, 5));
    await tester.pump();
    expect(service.status, LocationStatus.ok);
    expect(service.currentLocation?.lat, 51);
  }, variant: android);

  testWidgets('Android times out on the fused provider and continues on LocationManager', (tester) async {
    await service.start();
    await tester.pump(const Duration(seconds: 10));
    expect(platform.currentRequests.map((request) => (request.$1 as AndroidSettings).forceLocationManager), [false, true]);
    platform.currentRequests.last.$2.complete(fix(50, 10));
    await tester.pump();
    expect(service.currentLocation?.lat, 50);
    expect(platform.streams.cast<AndroidSettings>().map((settings) => settings.forceLocationManager), [false, true]);

    platform.positions.add(fix(51, 11));
    await tester.pump();
    expect(service.currentLocation?.lat, 51);
  }, variant: android);

  testWidgets('reports a missing fix after both providers time out and retries on foreground', (tester) async {
    await service.start();
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));
    expect(service.currentLocation, isNull);
    expect(service.status, LocationStatus.error);
    expect(service.problem, contains('has not provided a location fix'));

    await service.resume();
    expect(platform.currentRequests, hasLength(3));
    expect(service.status, LocationStatus.starting);
    platform.currentRequests.last.$2.complete(fix(50, 15));
    await tester.pump();
    expect(service.currentLocation?.lat, 50);
  }, variant: android);

  testWidgets('service switches invalidate old requests and permission is rechecked on foreground', (tester) async {
    await service.start();
    final oldRequest = platform.currentRequests.single.$2;
    platform.setEnabled(false);
    await tester.pump();
    expect(service.status, LocationStatus.servicesOff);

    oldRequest.complete(fix(50, 10));
    await tester.pump();
    expect(service.currentLocation, isNull);

    platform.permission = LocationPermission.denied;
    platform.setEnabled(true);
    await tester.pump();
    await service.resume();
    expect(service.status, LocationStatus.denied);
    expect(platform.permissionRequests, 1);
    expect(platform.currentRequests, hasLength(1));

    platform.permission = LocationPermission.whileInUse;
    await service.resume();
    expect(platform.currentRequests, hasLength(2));
    platform.currentRequests.last.$2.complete(fix(51, 11));
    await tester.pump();
    expect(service.currentLocation?.lat, 51);
  }, variant: android);

  testWidgets('foreground waits for native stream cancellation, then requests a newer fix', (tester) async {
    await service.start();
    platform.positions.add(fix(50, 10));
    platform.currentRequests.single.$2.complete(fix(50, 10));
    await tester.pump();
    expect(service.currentLocation?.lat, 50);
    expect(platform.streams, hasLength(1));

    final cancellation = platform.cancellation = Completer<void>();
    final resumed = service.resume();
    await tester.pump();
    expect(platform.streams, hasLength(1));
    cancellation.complete();
    await resumed;
    expect(platform.streams, hasLength(2));
    expect(platform.currentRequests, hasLength(2));
    expect(service.currentLocation?.lat, 50);

    platform.currentRequests.last.$2.complete(fix(51, 20));
    await tester.pump();
    expect(service.currentLocation?.lat, 51);
    expect(platform.streams, hasLength(3)); // one Android reattach after a silent first stream
    platform.positions.add(fix(52, 21));
    await tester.pump();
    expect(service.currentLocation?.lat, 52);
  }, variant: android);

  testWidgets('iOS checks for a fresh fix while preserving recent delayed stream updates', (tester) async {
    await service.start();
    expect(platform.currentRequests, hasLength(1));
    expect(platform.currentRequests.single.$1.timeLimit, const Duration(seconds: 10));

    platform.positions.add(fix(51, -41)); // cached over a minute ago
    platform.positions.add(fix(52, 60)); // future timestamp
    await tester.pump();
    expect(service.currentLocation, isNull);

    platform.positions.add(fix(53, -20)); // delayed but recent
    await tester.pump();
    platform.currentRequests.single.$2.complete(fix(52, -21));
    await tester.pump();
    expect(service.currentLocation?.lat, 53);

    clockMs = 85_000;
    await service.resume();
    expect(platform.streams, hasLength(2));
    expect(service.currentLocation, isNull);
    platform.currentRequests.last.$2.complete(fix(54, 85));
    await tester.pump();
    expect(service.currentLocation?.lat, 54);
  }, variant: ios);

  testWidgets('a stopped stream gets one bounded attempt to recover', (tester) async {
    await service.start();
    platform.positions.add(fix(50, 10));
    await tester.pump();
    platform.currentRequests.single.$2.complete(fix(50, 10));
    await tester.pump();

    unawaited(platform.positions.close());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(platform.streams, hasLength(2));
    expect(platform.currentRequests, hasLength(2));
    unawaited(platform.positions.close());
    await tester.pump();
    expect(service.problem, contains('position updates stopped'));

    platform.currentRequests.last.$2.complete(fix(51, 20));
    await tester.pump();
    expect(service.currentLocation?.lat, 51);
    expect(service.problem, contains('position updates stopped'));
    await tester.pump(const Duration(seconds: 10));
    expect(platform.streams, hasLength(2));
  }, variant: ios);
}
