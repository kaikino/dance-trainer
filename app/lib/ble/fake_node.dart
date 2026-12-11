import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'clock_sync.dart';
import 'node_client.dart';
import 'protocol.dart';

/// A simulated ankle node for testing the app with no hardware.
///
/// It keeps its own microsecond clock, answers time sync, accepts a schedule,
/// and on Start plays the role of a dancer who is mostly right: each scheduled
/// step produces a step event near its beat, with a configurable share of
/// late, wrong, and missed steps. It also streams synthetic IMU batches at the
/// firmware's rates so the session recorder has something to write.
class FakeNodeClient extends NodeClient {
  FakeNodeClient(super.role, {int? seed}) : _rng = Random(seed ?? role.index + 475);

  final Random _rng;
  final _boot = DateTime.now().microsecondsSinceEpoch - 5000000;
  bool _connected = false;
  bool calibrated = false;
  Mode _mode = Mode.idle;
  double _bpm = 100;

  /// The tempo of the last schedule it was sent.
  double get sentBpm => _bpm;
  List<SchedStep> _steps = [];
  final _timers = <Timer>[];
  Timer? _streamTimer;
  int _seq = 0;
  CalPhase _calPhase = CalPhase.idle;
  int _calSlides = 0, _calRun = 0;

  /// Error rates for the simulated dancer.
  double pLate = 0.10, pWrong = 0.10, pMissed = 0.06;

  /// How fast this node's clock runs against the app's, in parts per million
  /// (a real board's oscillator can be 0.4 % out: 4000).
  double driftPpm = 0;

  /// With a tempo here, the simulated dancer lands every step exactly on the
  /// real beat at that tempo (the app's clock, as someone dancing to the music
  /// does), and the node times it on its own clock, as a real one would. Null:
  /// the dancer follows the node's own schedule, with the error rates below.
  double? dancerBpm;

  int _nodeUsAt(int appUs) => ((appUs - _boot) * (1 + driftPpm / 1e6)).round() & 0xffffffff;
  int get _nodeNowUs => _nodeUsAt(DateTime.now().microsecondsSinceEpoch);

  @override
  bool get connected => _connected;

  Future<void> connect() async {
    await Future<void>.delayed(Duration(milliseconds: 300 + _rng.nextInt(500)));
    _connected = true;
    _publishStatus();
    _startStream();
  }

  void _publishStatus() {
    status = Status(protocolVersion, role, 0x0003, role == Role.left ? 84 : 61, _mode,
        calFlags: calibrated ? calStill | calForward : 0,
        calPhase: _calPhase,
        calSlides: _calSlides,
        calSpreadDeg: _calPhase == CalPhase.done ? 6 : 0);
    notifyListeners();
  }

  @override
  Future<int> syncTime({int rounds = 8}) async {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    return noteSync(_nodeNowUs - DateTime.now().microsecondsSinceEpoch);
  }

  @override
  Future<void> pushSchedule(int presetId, double bpm, List<SchedStep> steps) async {
    _bpm = bpm;
    _steps = List.of(steps);
    debugPrint('fake $roleLabel: schedule preset=$presetId bpm=$bpm steps=${steps.length}');
  }

  @override
  Future<void> start(Mode mode, int t0AppMs) async {
    _cancelTimers();
    _mode = mode;
    _seq = 0;
    _publishStatus();
    final beatUs = 60e6 / _bpm;
    final t0NodeUs = appMsToNodeUs(t0AppMs) & 0xffffffff;
    final nowNode = _nodeNowUs;
    for (final (beat, cls, touch) in _steps) {
      final dueNodeUs = (t0NodeUs + ((beat - 1) * beatUs).round()) & 0xffffffff;
      if (dancerBpm case final real?) {
        final landAppUs = t0AppMs * 1000 + ((beat - 1) * 60e6 / real).round();
        final wait = landAppUs - DateTime.now().microsecondsSinceEpoch;
        if (wait >= 0) _timers.add(Timer(Duration(microseconds: wait), () => _landed(dueNodeUs, _nodeUsAt(landAppUs), cls)));
        continue;
      }
      final fire = u32DeltaUs(dueNodeUs, nowNode);
      if (fire < 0) continue;
      _timers.add(Timer(Duration(microseconds: fire), () => _step(dueNodeUs, cls, touch: touch)));
    }
    debugPrint('fake $roleLabel: start mode=${mode.name} t0=$t0NodeUs, ${_timers.length} steps queued');
  }

  /// Steps a classifier is likely to take [StepClass] for: a diagonal for its
  /// straight or sideways part, one cross for the other.
  static const _nearMisses = {
    StepClass.forward: [StepClass.forwardOut, StepClass.forwardIn, StepClass.kick],
    StepClass.back: [StepClass.backOut, StepClass.backIn],
    StepClass.sideOut: [StepClass.forwardOut, StepClass.backOut],
    StepClass.sideIn: [StepClass.forwardIn, StepClass.backIn, StepClass.cross],
    StepClass.forwardOut: [StepClass.forward, StepClass.sideOut],
    StepClass.forwardIn: [StepClass.forward, StepClass.sideIn, StepClass.cross],
    StepClass.backOut: [StepClass.back, StepClass.sideOut],
    StepClass.backIn: [StepClass.back, StepClass.sideIn, StepClass.crossBehind],
    StepClass.cross: [StepClass.crossBehind, StepClass.sideIn],
    StepClass.crossBehind: [StepClass.cross, StepClass.backIn],
  };

  void _step(int dueNodeUs, StepClass expected, {bool touch = false}) {
    if (_mode == Mode.idle) return;
    final capture = _mode == Mode.capture;
    final r = _rng.nextDouble();
    StepClass actual = expected;
    Verdict verdict = Verdict.correct;
    int errMs = (_rng.nextDouble() * 80 - 40).round();
    if (r < pMissed) {
      // A real node only reports a missed step when it judges (dance mode);
      // in capture a step it did not feel sends nothing.
      if (capture) return;
      // Nor does it report a touch it did not feel (judge.c: a touch is never missed).
      if (touch) return;
      actual = StepClass.none;
      verdict = Verdict.missed;
      errMs = 0;
    } else if (r < pMissed + pWrong) {
      // Mostly a near miss, as a real classifier confuses steps; sometimes anything.
      final near = _nearMisses[expected] ?? const [];
      final others = near.isNotEmpty && _rng.nextBool()
          ? near
          : StepClass.values.where((c) => c != expected && c != StepClass.none).toList();
      actual = others[_rng.nextInt(others.length)];
      verdict = Verdict.wrongStep;
    } else if (r < pMissed + pWrong + pLate) {
      errMs = judgeWindowMs + 20 + _rng.nextInt(120); // outside the window, inside twice it
      verdict = Verdict.offBeat;
    }
    final strike = dueNodeUs + errMs * 1000;
    // Real nodes report ~200 ms after the strike (window tail + inference).
    final delay = verdict == Verdict.missed ? 300 : 200 + errMs;
    final conf = 180 + _rng.nextInt(75);
    _timers.add(Timer(Duration(milliseconds: max(0, delay)), () {
      if (_mode == Mode.idle) return;
      // Capture mode does not judge: no expected class, timing or verdict (firmware judge.c).
      emitEvent(capture
          ? StepEvent(_seq++, strike & 0xffffffff, actual, conf, StepClass.none, 0, Verdict.unjudged)
          : StepEvent(_seq++, strike & 0xffffffff, actual, conf, expected, errMs, verdict));
    }));
  }

  /// A landing at node time [landNodeUs], judged against the step the node had
  /// due at [dueNodeUs]: the right step, on or off the beat by the node's clock.
  void _landed(int dueNodeUs, int landNodeUs, StepClass cls) {
    if (_mode == Mode.idle) return;
    final errMs = (u32DeltaUs(landNodeUs, dueNodeUs) / 1000).round();
    emitEvent(_mode == Mode.capture
        ? StepEvent(_seq++, landNodeUs, cls, 255, StepClass.none, 0, Verdict.unjudged)
        : StepEvent(_seq++, landNodeUs, cls, 255, cls, errMs,
            errMs.abs() > (windowMs ?? judgeWindowMs) ? Verdict.offBeat : Verdict.correct));
  }

  @override
  Future<void> stop() async {
    _cancelTimers();
    _mode = Mode.idle;
    _publishStatus();
  }

  /// Walks through the same phases as a real node, on a timer.
  @override
  Future<void> calibrate() async {
    final run = ++_calRun;
    Future<void> phase(CalPhase p, int ms, {int? slides}) async {
      if (run != _calRun) return;
      _calPhase = p;
      if (slides != null) _calSlides = slides;
      _publishStatus();
      await Future<void>.delayed(Duration(milliseconds: ms));
    }

    unawaited(() async {
      await phase(CalPhase.still, 1800, slides: 0);
      for (var i = 0; i < calSlides; i++) {
        await phase(CalPhase.slide, 1500, slides: i);
        if (i < calSlides - 1) await phase(CalPhase.back, 1500, slides: i + 1);
      }
      if (run != _calRun) return;
      calibrated = true;
      await phase(CalPhase.done, 0, slides: calSlides);
    }());
  }

  @override
  Future<void> cancelCalibration() async {
    _calRun++;
    _calPhase = CalPhase.idle;
    _publishStatus();
  }

  @override
  Future<void> buzzTest(Haptic h) async => debugPrint('fake $roleLabel: buzz ${h.name}');
  @override
  Future<void> setThreshold(int conf) async {}
  @override
  Future<void> setWindow(int ms) async => windowMs = ms;

  /// The timing window last set (for tests); null until one is.
  int? windowMs;

  @override
  Future<void> disconnect() async {
    _cancelTimers();
    _streamTimer?.cancel();
    _connected = false;
    notifyListeners();
  }

  void _cancelTimers() {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
  }

  // ---- synthetic IMU stream ---------------------------------------------------

  /// The simulated IMU makes sample k at a fixed time [_sampleTimeUs], so
  /// batch times only ever move forward. [_streamNext] is the first sample not
  /// yet taken; [_acc] and [_gyr] hold a batch being filled.
  int _streamStartUs = 0, _streamNext = 0, _batchT0 = 0;
  final _acc = <StreamSample>[], _gyr = <StreamSample>[];
  bool _batchCapture = false;

  int _sampleTimeUs(int k) => _streamStartUs + (k * 1e6 / StreamBatch.imuHz).round();

  /// Like firmware ble.cpp stream_task: every 100 ms, the samples produced
  /// since the last tick (every one in capture, every second one otherwise)
  /// in whole batches; a partial batch is completed on the next tick.
  void _startStream() {
    _streamTimer?.cancel();
    _streamStartUs = _nodeNowUs;
    _streamNext = 0;
    _acc.clear();
    _gyr.clear();
    _streamTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final produced = ((_nodeNowUs - _streamStartUs) * StreamBatch.imuHz / 1e6).floor();
      final capture = _mode == Mode.capture;
      if (capture != _batchCapture) {
        // Never mix the two formats in one batch.
        _acc.clear();
        _gyr.clear();
        _batchCapture = capture;
      }
      var k = _streamNext;
      for (; k < produced; k += capture ? 1 : 2) {
        final tUs = _sampleTimeUs(k);
        if (_acc.isEmpty) _batchT0 = tUs & 0xffffffff;
        final (a, g) = _sample(tUs / 1e6, capture);
        _acc.add(a);
        if (capture) _gyr.add(g);
        if (_acc.length == StreamBatch.samplesPerBatch) {
          emitBatch(StreamBatch(_batchT0, List.of(_acc)));
          if (capture) emitBatch(StreamBatch(_batchT0, List.of(_gyr)));
          _acc.clear();
          _gyr.clear();
        }
      }
      _streamNext = k;
    });
  }

  /// One accel sample (quaternion + mg) and its gyro twin, at time [t] s.
  (StreamSample, StreamSample) _sample(double t, bool capture) {
    int n() => (_rng.nextDouble() * 40 - 20).round();
    // A foot that sways a little and slides forward every 3 s, so the live
    // view has something to show.
    final (qw, qx, qy, qz) = _quat(0.25 * sin(t * 0.7), 0.15 * sin(t * 1.3), 0.08 * sin(t * 1.9));
    final phase = t % 3.0;
    final fwd = phase < 0.4 ? (sin(phase / 0.4 * 2 * pi) * 300).round() : 0;
    return (
      StreamSample(qw, qx, qy, qz, capture ? n() : fwd + n(), n(), capture ? 1000 + n() : n(), false),
      StreamSample(0x7fff / 16384.0, 0, 0, 0, n(), n(), n(), true),
    );
  }

  /// Quaternion for yaw (about z), then pitch (about y), then roll (about x).
  static (double, double, double, double) _quat(double yaw, double pitch, double roll) {
    final cy = cos(yaw / 2), sy = sin(yaw / 2);
    final cp = cos(pitch / 2), sp = sin(pitch / 2);
    final cr = cos(roll / 2), sr = sin(roll / 2);
    return (
      cr * cp * cy + sr * sp * sy,
      sr * cp * cy - cr * sp * sy,
      cr * sp * cy + sr * cp * sy,
      cr * cp * sy - sr * sp * cy,
    );
  }
}
