// Part of orecchino-esp32. SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../core/traffic/traffic_rules.dart';
import '../../ui/theme/theme.dart';

class LocalStatusTile extends StatelessWidget {
  const LocalStatusTile({super.key, required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text('Local status', style: OrecchinoType.bodyStrong),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () => showDialog<void>(
      context: context,
      builder: (context) => _LocalStatusDialog(app: app),
    ),
  );
}

class _LocalStatusDialog extends StatelessWidget {
  const _LocalStatusDialog({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Local status'),
    scrollable: true,
    content: ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final now = app.nowMs();
        final fix = app.location.currentLocation;
        final accuracy = fix?.accuracyM;
        final lastMessage = app.lastReceiverMessageMs;
        final trafficAt = app.traffic.dataMs;
        final trafficAge = trafficAt == null ? null : _age(now, trafficAt);
        final summary = app.conflictWatchSummary;
        final trafficError = app.adsbError;
        final retryAt = app.adsbRetryAt;
        final droneguide = app.droneguide;
        final snapshot = droneguide.snapshot;
        final unknown = snapshot?.zones
            .where((zone) => droneguide.activityFor(zone) == null)
            .length;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _section('Receiver', [
              if (app.isSimulated)
                'Simulated detector'
              else if (app.detectorReady) ...[
                '${app.connectedDetectorName ?? 'Detector'} connected',
                if (lastMessage == null)
                  'Waiting for first message'
                else
                  'Last message ${_age(now, lastMessage)} ago',
                switch (app.receiverRidPaused) {
                  true => 'Remote ID reception paused',
                  false => 'Remote ID reception running',
                  null => 'Remote ID pause status unavailable',
                },
              ] else
                'No detector connected',
            ]),
            const Divider(),
            _section('Location', [
              if (app.isSimulated)
                'Using simulated location'
              else ...[
                if (app.location.problem case final problem?) problem,
                  if (fix != null)
                    'Last fix ${_age(now, fix.timeMs)} ago'
                  else if (app.location.problem == null)
                    'Waiting for first fix',
                if (accuracy != null && accuracy.isFinite && accuracy >= 0)
                  'Reported accuracy ±${accuracy.toStringAsFixed(0)} m',
              ],
            ]),
            const Divider(),
            _section('ADS-B', [
              if (!app.settings.adsb)
                'Conflict watch off'
              else if (app.isSimulated)
                'Using simulated traffic'
              else ...[
                if (trafficAt == null) 'No traffic data received',
                if (trafficAt != null && trafficAge != null) ...[
                  if ((now - trafficAt) / 1000 > TrafficRules.staleS)
                    'Traffic data stale · last reply $trafficAge ago'
                  else if (app.traffic.lastResponseEmpty)
                      'No usable aircraft positions in last reply · $trafficAge ago'
                  else
                    'Traffic data received $trafficAge ago',
                ],
                summary,
                if (trafficError != null && !summary.contains(trafficError))
                  trafficError,
                if (retryAt != null) 'Retry after ${_date(context, retryAt)}',
              ],
            ]),
            const Divider(),
            _section('Droneguide', [
              if (droneguide.loading) 'Loading geozones…',
              if (droneguide.error case final error?) error,
              if (snapshot == null)
                'No geozone data received'
              else ...[
                '${snapshot.source == 'live' ? 'Last fetched' : 'Imported'} '
                    '${_date(context, snapshot.fetchedAt)}',
                if (droneguide.stale) 'Online activity data is stale',
                if (unknown != null && unknown > 0)
                  'Activity unknown for $unknown ${unknown == 1 ? 'zone' : 'zones'}',
              ],
            ]),
          ],
        );
      },
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  );

  Widget _section(String title, List<String> details) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        header: true,
        child: Text(title, style: OrecchinoType.bodyStrong),
      ),
      for (final detail in details)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(detail, style: OrecchinoType.caption),
        ),
    ],
  );

  String _date(BuildContext context, DateTime value) {
    final local = value.toLocal();
    final format = MaterialLocalizations.of(context);
    final time = format.formatTimeOfDay(
      TimeOfDay.fromDateTime(local),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return '${format.formatShortDate(local)}, $time';
  }

  String _age(int now, int then) {
    final age = Duration(milliseconds: now < then ? 0 : now - then);
    if (age.inDays > 0) return '${age.inDays} d';
    if (age.inHours > 0) return '${age.inHours} h';
    if (age.inMinutes > 0) return '${age.inMinutes} min';
    return '${age.inSeconds} s';
  }
}
