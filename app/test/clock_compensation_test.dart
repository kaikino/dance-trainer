import 'package:dance_trainer/ble/clock_sync.dart';
import 'package:dance_trainer/ble/fake_node.dart';
import 'package:dance_trainer/ble/node_client.dart';
import 'package:dance_trainer/ble/protocol.dart';
import 'package:dance_trainer/models/preset.dart';
import 'package:dance_trainer/models/session_kind.dart';
import 'package:dance_trainer/screens/dance/dance_session.dart';
import 'package:dance_trainer/store/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/fake_platforms.dart';

/// A node whose syncs the test writes itself.
class _Node extends NodeClient {
  _Node() : super(Role.left);
  @override
  bool get connected => true;
  void sync(int offsetUs, int atMs) => noteSync(offsetUs, atMs: atMs);
  void reconnected() => forgetSync();
  @override
  Future<int> syncTime({int rounds = 8}) async => offsetUs!;
  @override
  Future<void> pushSchedule(int presetId, double bpm, List<SchedStep> steps) async {}
  @override
  Future<void> start(Mode mode, int t0AppMs) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> calibrate() async {}
  @override
  Future<void> cancelCalibration() async {}
  @override
  Future<void> buzzTest(Haptic h) async {}
  @override
  Future<void> setThreshold(int conf) async {}
  @override
  Future<void> setWindow(int ms) async {}
  @override
  Future<void> disconnect() async {}
}

/// Two bars at 240 bpm, every step on the left foot: three seconds of steps.
Preset _left() => Preset.fromJson({
      'id': 7,
      'name': 'Left',
      'bpm': 240,
      'loop': true,
      'repeats': 3,
      'steps': [
        for (var b = 1; b <= 4; b++) {'beat': b.toDouble(), 'foot': 'L', 'class': 'forward'},
      ],
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    PathProviderPlatform.instance = FakeDocuments();
    AppSettings.audioDelayMs = 0;
    AppSettings.clockCompensation = true;
    AppSettings.clockRatePpm = {};
  });
  tearDown(() {
    AppSettings.clockCompensation = true;
    AppSettings.clockRatePpm = {};
  });
  installFakeAudio();

  group('a node\'s clock rate', () {
    test('from two syncs: how much its clock gained on the app\'s', () {
      // 252 ms gained in a minute: 0.42 % fast, as the left board measured.
      expect(clockRateBetween(offset0Us: -5000, at0Ms: 0, offset1Us: -5000 + 252000, at1Ms: 60000),
          closeTo(0.0042, 1e-9));
      expect(clockRateBetween(offset0Us: 0, at0Ms: 0, offset1Us: -6000, at1Ms: 60000), closeTo(-0.0001, 1e-9));
      // The node's u32 clock wrapped in between: the offset fell by 2^32 µs.
      expect(clockRateBetween(offset0Us: 0, at0Ms: 0, offset1Us: 252000 - 0x100000000, at1Ms: 60000),
          closeTo(0.0042, 1e-9));
    });

    test('is not taken from syncs too close together, or from either side of a reboot', () {
      expect(clockRateBetween(offset0Us: 0, at0Ms: 0, offset1Us: 40, at1Ms: minRateBaselineMs - 1), isNull);
      expect(clockRateBetween(offset0Us: 0, at0Ms: 0, offset1Us: 40, at1Ms: minRateBaselineMs), isNotNull);
      expect(clockRateBetween(offset0Us: 0, at0Ms: 0, offset1Us: -900000000, at1Ms: 60000), isNull);
    });

    test('the tempo sent to a node fits its clock, to the 0.1 bpm it keeps', () {
      expect(bpmForNode(110, 0), 110);
      expect(bpmForNode(110, 0.0042), 109.5);
      expect(bpmForNode(96, 0.0042), 95.6);
      expect(bpmForNode(110, 0.0002), 110, reason: 'a good clock is sent the routine\'s own tempo');
      expect(bpmForNode(110, -0.0042), 110.5);
    });
  });

  group('NodeClient', () {
    const o = -1796942333116128; // an offset as a real session saved it
    const at = 1796942705999;

    test('measures the rate between syncs and converts times with it', () {
      final n = _Node()..sync(o, at);
      expect(n.measuredClockRate, isNull);
      expect(n.clockRate, 0);
      expect(n.appMsToNodeUs(at + 35000), (at + 35000) * 1000 + o, reason: 'one sync: no rate yet');

      n.sync(o + 4942459, at + 1178070); // the two Grapevine sessions of 10 December
      expect(n.measuredClockRate, closeTo(0.004195, 0.00001));
      expect(AppSettings.clockRatePpm['L'], closeTo(4195, 1));
      expect(n.nodeBpm(110), 109.5);

      // 35 s after that sync the node's clock is 147 ms further on than the offset says.
      final t = at + 1178070 + 35000;
      expect(n.appMsToNodeUs(t) - (t * 1000 + o + 4942459), closeTo(146800, 400));
      // And back: a node time 35 s (app clock) after the reference reads as 35 000 ms.
      expect(n.msAfter(n.appMsToNodeUs(t) & 0xffffffff, t - 35000), closeTo(35000, 0.01));
    });

    test('switched off, every time converts as it did before', () {
      final n = _Node()
        ..sync(o, at)
        ..sync(o + 4942459, at + 1178070);
      AppSettings.clockCompensation = false;
      const off = o + 4942459;
      final t = at + 1178070 + 35000;
      expect(n.clockRate, 0);
      expect(n.nodeBpm(110), 110);
      expect(n.appMsToNodeUs(t), t * 1000 + off);
      expect(n.msAfter((t * 1000 + off) & 0xffffffff, t - 2000), nodeMsAfter((t * 1000 + off) & 0xffffffff, t - 2000, off));
      expect(n.measuredClockRate, isNotNull, reason: 'still measured, for the Advanced card');
    });

    test('a reconnect starts a new measurement but keeps the rate; a reboot unseen is not a rate', () {
      final n = _Node()
        ..sync(o, at)
        ..sync(o + 252000, at + 60000);
      expect(n.measuredClockRate, closeTo(0.0042, 1e-6));
      n.reconnected();
      expect(n.offsetUs, isNull);
      expect(n.clockRate, 0, reason: 'not synced');
      n.sync(123456, at + 70000); // rebooted: another clock altogether
      expect(n.clockRate, closeTo(0.0042, 1e-6), reason: 'the board\'s rate, from before');
      n.sync(123456 + 84000, at + 90000);
      expect(n.measuredClockRate, closeTo(0.0042, 1e-6));
      // The offset leaps without a reconnect: not a rate, and the next measurement starts there.
      n.sync(987654321, at + 150000);
      expect(n.measuredClockRate, closeTo(0.0042, 1e-6));
      n.sync(987654321 + 42000, at + 170000);
      expect(n.measuredClockRate, closeTo(0.0021, 1e-6));
    });

    test('the saved rate serves a node that has only been synced once', () {
      AppSettings.clockRatePpm = {'L': 4200};
      final n = _Node();
      expect(n.clockRate, 0);
      n.sync(o, at);
      expect(n.clockRate, 0.0042);
      AppSettings.clockRatePpm = {'L': 50000}; // nonsense in the file
      expect(n.clockRate, 0);
    });
  });

  group('a session with a left node whose clock runs 0.9 % fast, danced exactly on the beat', () {
    Future<(List<int>, double)> dance() async {
      final m = NodeManager(fake: true);
      final left = m.left as FakeNodeClient
        ..driftPpm = 9000
        ..dancerBpm = 240;
      (m.right as FakeNodeClient)
        ..pMissed = 0
        ..pWrong = 0
        ..pLate = 0;
      await m.scanAndConnect();
      final s = DanceSession(manager: m, preset: _left(), kind: SessionKind.performance, dancer: 't');
      bool? ended;
      s.onEnded = (r) => ended = r;
      await s.begin();
      final until = DateTime.now().add(const Duration(seconds: 12));
      while (ended == null && DateTime.now().isBefore(until)) {
        s.tick();
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
      expect(ended, isTrue);
      expect(s.score.judged, 12, reason: 'every step placed on its own step');
      final errs = [for (var i = 0; i < 12; i++) s.score.latest[i]!.timingErrMs];
      final sent = left.sentBpm;
      s.dispose();
      for (final n in m.nodes) {
        await n.disconnect();
      }
      return (errs, sent);
    }

    test('uncorrected, the steps read later and later', () async {
      AppSettings.clockCompensation = false;
      final (errs, sent) = await dance();
      expect(sent, 240);
      expect(errs.last - errs.first, greaterThan(15), reason: '$errs');
      expect(errs.last, greaterThan(20), reason: '$errs');
    });

    test('corrected, the node is sent a tempo for its clock and every step is on the beat', () async {
      AppSettings.clockRatePpm = {'L': 9000};
      final (errs, sent) = await dance();
      expect(sent, 237.9);
      expect(errs.every((e) => e.abs() <= 6), isTrue, reason: '$errs');
    });
  });
}
