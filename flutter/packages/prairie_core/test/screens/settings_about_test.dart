import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide Route;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';

import '../test_shared_preferences.dart';

const _releaseUrl = 'https://github.com/r/releases/tag/v0.7.0';

Future<void> _openAbout(WidgetTester tester, FutureOr<AppUpdateStatus> Function() status) async {
  installInMemorySharedPreferences();
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appUpdateStatusProvider.overrideWith((ref) => status())],
      child: const MaterialApp(home: SettingsScreen(back: HomeRoute())),
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.tap(find.text('About'));
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('shows the versions and links to the new release', (tester) async {
    await _openAbout(
      tester,
      () => const AppUpdateStatus(
        state: AppUpdateState.available,
        currentVersion: '0.6.0',
        latestVersion: '0.7.0',
        url: _releaseUrl,
      ),
    );
    expect(find.text('0.6.0'), findsOneWidget);
    expect(find.text('Update available'), findsOneWidget);
    expect(find.text('0.7.0'), findsOneWidget);

    await tester.tap(find.text('Changelog'));
    await tester.pumpAndSettle();
    expect(find.text(_releaseUrl), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text(_releaseUrl), findsNothing);
  });

  testWidgets('a failed check says so and links to all releases', (tester) async {
    await _openAbout(
      tester,
      () => const AppUpdateStatus(state: AppUpdateState.unavailable, currentVersion: '0.6.0'),
    );
    expect(find.text("Couldn't check for updates"), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    await tester.tap(find.text('Changelog'));
    await tester.pumpAndSettle();
    expect(find.text(AppUpdateChecker.releasesUrl), findsOneWidget);
  });

  testWidgets('up to date, development and pending checks each have a label', (tester) async {
    await _openAbout(
      tester,
      () => const AppUpdateStatus(
        state: AppUpdateState.upToDate,
        currentVersion: '0.6.0',
        latestVersion: '0.6.0',
        url: _releaseUrl,
      ),
    );
    expect(find.text('Up to date'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    await _openAbout(tester, () => const AppUpdateStatus(state: AppUpdateState.disabled, currentVersion: ''));
    expect(find.text('Development build'), findsOneWidget);
    expect(find.text('Not checked in development builds'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    await _openAbout(tester, () => Completer<AppUpdateStatus>().future);
    expect(find.text('Checking…'), findsOneWidget);
  });
}
