import 'package:elder_care/app/widgets/eldercare_loaders.dart';
import 'package:elder_care/modules/splash/views/loading_showcase_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('all 6 Shield of Care variations render and animate cleanly',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                ShieldStreamTraceLoader(size: 96),
                ShieldStreamTraceLoader(size: 96, darkSurface: true),
                ShieldDualChaseLoader(size: 96),
                ShieldSilkDrawLoader(size: 96),
                HeartCheckTraceLoader(size: 96),
                ShieldEchoRibbonLoader(size: 96),
                ShieldPulseLineLoader(size: 96),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 950));

    expect(tester.takeException(), isNull);
  });

  testWidgets('LoadingShowcaseScreen shows only Shield variations & previews',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: LoadingShowcaseScreen(showBackButton: false),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Shield of Care'), findsOneWidget);
    expect(find.text('Pure Stream'), findsOneWidget);
    expect(find.text('Dual Chase'), findsOneWidget);
    // Removed loaders should not appear
    expect(find.text('Care Pulse'), findsNothing);
    expect(find.text('Safe Zone Radar'), findsNothing);
    expect(find.text('Vitals Wave'), findsNothing);

    // Switch surface to Night
    await tester.tap(find.text('Night'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    // Open full-screen preview for Pure Stream
    await tester.ensureVisible(find.text('Pure Stream'));
    await tester.tap(find.text('Pure Stream'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.text('ShieldStreamTraceLoader'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    expect(tester.takeException(), isNull);
  });
}
