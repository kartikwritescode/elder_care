import 'dart:convert';
import 'dart:math' as math;

import 'package:elder_care/app/widgets/spinning_refresh_icon.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/location_controller.dart';
import 'package:elder_care/modules/caregiver/widgets/statussection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();

    await Supabase.initialize(
      url: 'https://test.supabase.co',
      anonKey: 'test-anon-key',
      httpClient: MockClient((request) async {
        return http.Response(
          jsonEncode([]),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      }),
    );
  });

  group('LocationController refresh outcome & feedback helpers', () {
    final now = DateTime(2026, 12, 25, 14, 45);

    test('classifyFetchedTimestamp distinguishes fresh, stale, outdated, and unknown', () {
      expect(
        LocationController.classifyFetchedTimestamp(
          now.subtract(const Duration(minutes: 5)),
          now,
        ),
        LocationRefreshOutcome.fetchedFresh,
      );
      expect(
        LocationController.classifyFetchedTimestamp(
          now.subtract(const Duration(minutes: 20)),
          now,
        ),
        LocationRefreshOutcome.fetchedStale,
      );
      expect(
        LocationController.classifyFetchedTimestamp(
          now.subtract(const Duration(hours: 2)),
          now,
        ),
        LocationRefreshOutcome.fetchedOutdated,
      );
      expect(
        LocationController.classifyFetchedTimestamp(null, now),
        LocationRefreshOutcome.fetchedUnknownAge,
      );
    });

    test('buildRefreshFeedback returns clear titles and flags for every outcome', () {
      final fresh = LocationController.buildRefreshFeedback(
        LocationRefreshOutcome.fetchedFresh,
        updatedAt: now.subtract(const Duration(minutes: 3)),
        now: now,
      );
      expect(fresh.title, 'Location Fetched');
      expect(fresh.message, contains('3 mins ago'));
      expect(fresh.isSuccess, isTrue);
      expect(fresh.isWarning, isFalse);
      expect(fresh.isError, isFalse);

      final stale = LocationController.buildRefreshFeedback(
        LocationRefreshOutcome.fetchedStale,
        updatedAt: now.subtract(const Duration(minutes: 25)),
        now: now,
      );
      expect(stale.title, 'Location Stale');
      expect(stale.message, contains('25 mins ago'));
      expect(stale.isWarning, isTrue);

      final outdated = LocationController.buildRefreshFeedback(
        LocationRefreshOutcome.fetchedOutdated,
        updatedAt: now.subtract(const Duration(hours: 2)),
        now: now,
      );
      expect(outdated.title, 'Location Outdated');
      expect(outdated.message, contains('2 hrs ago'));
      expect(outdated.isError, isTrue);

      final unknown = LocationController.buildRefreshFeedback(
        LocationRefreshOutcome.fetchedUnknownAge,
        now: now,
      );
      expect(unknown.title, 'Location Fetched');
      expect(unknown.isSuccess, isTrue);

      final notFound = LocationController.buildRefreshFeedback(
        LocationRefreshOutcome.notFound,
        now: now,
      );
      expect(notFound.title, 'Location Not Fetched');
      expect(notFound.isWarning, isTrue);

      final invalid = LocationController.buildRefreshFeedback(
        LocationRefreshOutcome.invalid,
        now: now,
      );
      expect(invalid.title, 'Location Not Fetched');
      expect(invalid.isWarning, isTrue);

      final error = LocationController.buildRefreshFeedback(
        LocationRefreshOutcome.error,
        now: now,
      );
      expect(error.title, 'Location Not Fetched');
      expect(error.isError, isTrue);
    });
  });

  group('CaregiverDashboardController.formatLocationStatus', () {
    final now = DateTime(2026, 12, 25, 14, 45);

    test('distinguishes just now, recent, stale, and outdated', () {
      expect(
        CaregiverDashboardController.formatLocationStatus(null, now),
        'Location unavailable',
      );
      expect(
        CaregiverDashboardController.formatLocationStatus(
          now.subtract(const Duration(seconds: 20)),
          now,
        ),
        'Last updated just now',
      );
      expect(
        CaregiverDashboardController.formatLocationStatus(
          now.subtract(const Duration(minutes: 5)),
          now,
        ),
        'Last updated 5m ago',
      );
      expect(
        CaregiverDashboardController.formatLocationStatus(
          now.subtract(const Duration(minutes: 25)),
          now,
        ),
        'Location stale • 25m ago',
      );
      expect(
        CaregiverDashboardController.formatLocationStatus(
          now.subtract(const Duration(hours: 2)),
          now,
        ),
        'Location outdated • 2h ago',
      );
    });
  });

  group('SpinningRefreshIcon widget', () {
    testWidgets('rotates while spinning and settles cleanly when stopped', (tester) async {
      final spinning = ValueNotifier<bool>(false);
      addTearDown(spinning.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: spinning,
              builder: (_, isSpinning, __) => SpinningRefreshIcon(
                isSpinning: isSpinning,
                duration: const Duration(milliseconds: 400),
              ),
            ),
          ),
        ),
      );

      double currentAngle() {
        final transform = tester.widget<Transform>(
          find.descendant(
            of: find.byType(SpinningRefreshIcon),
            matching: find.byType(Transform),
          ),
        );
        final sinVal = transform.transform.entry(1, 0);
        final cosVal = transform.transform.entry(0, 0);
        return math.atan2(sinVal, cosVal);
      }

      expect(currentAngle(), closeTo(0.0, 0.001));

      spinning.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(currentAngle().abs(), greaterThan(0.1));

      spinning.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(currentAngle(), closeTo(0.0, 0.001));
    });
  });

  group('StatusSection sync chip', () {
    setUp(() {
      Get.testMode = false;
    });

    tearDown(() {
      Get.reset();
      Get.testMode = true;
    });

    testWidgets('renders SpinningRefreshIcon and reflects refreshing state', (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final cgCtrl = Get.put(CaregiverDashboardController());
      cgCtrl.lastLocationUpdate.value = DateTime.now().subtract(const Duration(hours: 2));
      cgCtrl.isLocationStale.value = true;
      cgCtrl.isLocationOutdated.value = true;

      await tester.pumpWidget(
        const GetMaterialApp(
          home: Scaffold(body: StatusSection()),
        ),
      );
      await tester.pump();

      expect(find.byType(SpinningRefreshIcon), findsOneWidget);
      expect(find.bySemanticsLabel('Refresh receiver location and status'), findsOneWidget);

      cgCtrl.isRefreshing.value = true;
      await tester.pump();
      final spinner = tester.widget<SpinningRefreshIcon>(find.byType(SpinningRefreshIcon));
      expect(spinner.isSpinning, isTrue);
      final semWidget = tester.widgetList<Semantics>(find.byType(Semantics)).firstWhere(
        (s) => s.properties.label == 'Refreshing receiver location and status',
      );
      expect(semWidget.properties.enabled, isFalse);

      cgCtrl.isRefreshing.value = false;
      await tester.pump(const Duration(milliseconds: 800));
      cgCtrl.onClose();
      semanticsHandle.dispose();
    });
  });
}
