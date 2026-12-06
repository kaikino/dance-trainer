import 'package:dance_trainer/ble/node_client.dart';
import 'package:dance_trainer/main.dart';
import 'package:dance_trainer/screens/connect_screen.dart';
import 'package:dance_trainer/screens/preset_screen.dart';
import 'package:dance_trainer/store/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/fake_platforms.dart';

/// What the home and routine screens offer: no Practice and no tempo choice
/// (every routine at its own tempo), Sound sync on the home screen, and one
/// Live view for both ankles.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  PathProviderPlatform.instance = FakeDocuments();
  installFakeAudio();

  Future<void> settle(WidgetTester t, [int frames = 10]) async {
    for (var i = 0; i < frames; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('the routine screen has no Practice, no tempo choice and no Sound sync', (t) async {
    rootBundle.clear();
    // Left over from an older version: Practice, slowed down.
    AppSettings.lastKind = 'practice';
    AppSettings.tempoByKind['practice'] = 0.8;
    AppSettings.tempoByKind['performance'] = 0.9;
    AppSettings.musicPreview = true;
    final m = NodeManager(fake: true);
    await t.runAsync(m.scanAndConnect);
    await t.pumpWidget(DanceTrainerApp(manager: m, home: PresetScreen(manager: m)));
    await settle(t);
    for (final gone in ['Practice', 'Performance', 'Slow', 'Normal', 'Tempo', 'Sound sync', 'Training mix']) {
      expect(find.text(gone), findsNothing, reason: gone);
    }
    expect(find.text('Start'), findsOneWidget, reason: 'a saved Practice comes back as Performance');
    final previewing = (t.state(find.byType(PresetScreen)) as dynamic).previewing;
    expect(previewing.tempo, 1.0, reason: 'the routine at its own tempo');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('the home screen has Sound sync and one Live view for both ankles', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    AppSettings.onboardingSeen = true;
    final m = NodeManager(fake: true);
    await t.pumpWidget(DanceTrainerApp(manager: m, home: ConnectScreen(manager: m)));
    await t.pump();
    expect(find.text('Sound sync'), findsOneWidget);
    expect(find.text('Live view'), findsNothing, reason: 'no ankle to show yet');
    await t.runAsync(m.scanAndConnect);
    await t.pump();
    expect(find.text('Live view'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  });
}
