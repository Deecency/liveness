import 'dart:math' as math;

// Auto-adjust: easing a gesture's threshold for someone who is plainly
// doing the gesture but can't quite reach it. Not exported from the package;
// public only so the tests can drive it frame by frame.
//
// Everything is measured from the person's own resting value (a closed
// mouth, a straight head, open eyes), not from zero: what a resting face
// reads depends on the camera, the light and the face. A closed mouth reads
// 0.02 on a sharp image and 0.06–0.12 on a phone's front camera, while the
// bar is about 0.15. Measured from zero, a resting face looked "almost
// there" and the bar walked down into it.

/// Time into a step before auto-adjust may move a threshold, so the person
/// gets a fair go at the default first.
const _graceMs = 2500;

/// Least time between two moves of one threshold.
const _intervalMs = 900;

/// Each move is at most this fraction of the threshold's default.
const _stepFraction = 0.12;

/// After this long without passing, someone who has got even
/// [_hardRelaxMinProgress] of the way from rest to the threshold is helped.
const _hardRelaxAfterMs = 14000;
const _hardRelaxMinProgress = 0.1;

/// The resting value is the lowest median of any [_restWindowMs] stretch of
/// at least [_restMinFrames] frames, over the whole step: a gesture made
/// at the start of the step, or a moment's flicker, can't stand in for it.
const _restWindowMs = 700;
const _restMinFrames = 3;

/// A stretch only counts toward the resting value if the face held its size
/// (within this fraction) through it, and was about the size it is now
/// (within [_sameDistance]). Moving the phone changes how ML Kit reads the
/// lips: on one recording, bringing it closer read a closed mouth at a third
/// of its usual value, and a resting value taken from that let a closed
/// mouth pass once the phone moved back.
const _steadySize = 0.08;
const _sameDistance = 0.15;

/// What the person can do is judged over the last [_recentMs].
const _recentMs = 3000;

/// Frame-to-frame noise is the [_noiseQuantile] of the change over
/// [_noiseLagMs]. For held gestures, the person must rise above rest by more
/// than [_noiseTimes] that, and the threshold never goes nearer rest than
/// that either. Quick gestures (a blink, a nod) are themselves big changes
/// between frames, so they skip this test.
const _noiseLagMs = 120;
const _noiseQuantile = 0.8;
const _noiseTimes = 3.0;

/// The threshold never goes nearer the resting value than this fraction of
/// the way from rest to the default.
const _minLift = 0.4;

/// For held gestures, the person must have got to what they hold by a quick
/// rise from rest: a stretch within [_riseFrom] of the way up followed,
/// within [_riseWithinMs], by one at [_riseTo] of the way. Opening the mouth
/// takes well under a second; a closed mouth whose reading creeps up as the
/// light or the head's tilt changes takes several, and isn't a try.
const _riseWithinMs = 1200;
const _riseFrom = 0.3;
const _riseTo = 0.8;

/// A move aims this fraction of the person's rise below what they hold, so
/// that what they can do then passes.
const _aimBelow = 0.15;

/// One numeric gesture threshold: its configured or default value, and, when
/// [autoAdjust] is on, the means to ease it a bounded way toward someone who
/// is clearly trying the gesture and landing short.
///
/// Feed it every frame of a step with [observe]; call [beginStep] when a new
/// step starts.
class AdaptiveThreshold {
  AdaptiveThreshold({
    required this.name,
    required this.defaultValue,
    required this.passWhenBelow,
    required this.autoAdjust,
    required double tolerance,
    required this.triggerFraction,
    this.holdMs = 0,
    this.fromRest = true,
  }) : _value = defaultValue,
       _boundA = defaultValue * (1 - tolerance.clamp(0.0, 0.95)),
       _boundB = defaultValue * (1 + tolerance.clamp(0.0, 4.0));

  /// Debug label.
  final String name;

  /// The package default, or the app's configured value.
  final double defaultValue;

  /// True when the gesture passes while the signal is *below* the threshold
  /// (only blink's eyes-closed cutoff); false when it passes above it.
  final bool passWhenBelow;

  final bool autoAdjust;

  /// How far from rest toward the threshold the person must hold to count
  /// as almost passing: 0.5 means at least halfway.
  final double triggerFraction;

  /// How long the person must keep a value for it to count as what they can
  /// do: the median over this long. 0 counts single frames, for gestures
  /// that pass on a single frame (a turn) or a quick one (a blink).
  final int holdMs;

  /// False when the gesture *is* the resting state (blink's eyes-open bar):
  /// then everything is measured from zero instead.
  final bool fromRest;

  final double _boundA;
  final double _boundB;
  double _value;
  int _relaxations = 0;

  // This step's frames. Values are kept "pass-up": negated when
  // [passWhenBelow], so a higher value is always nearer passing.
  final List<_Frame> _frames = [];
  final List<_Stretch> _stretches = [];
  final List<double> _noise = [];
  int? _lastMoveMs;
  double? _rest;
  double? _held;

  double get value => _value;

  int get relaxations => _relaxations;

  /// The resting value and the held value behind the last move, in the
  /// signal's own units, for debugging.
  double? get rest => _rest == null ? null : _real(_rest!);
  double? get held => _held == null ? null : _real(_held!);

  double _real(double up) => passWhenBelow ? -up : up;

  /// Forgets the last step's frames. The threshold keeps its value.
  void beginStep() {
    _frames.clear();
    _stretches.clear();
    _noise.clear();
    _lastMoveMs = null;
  }

  /// Takes one frame: the [measured] signal, how long the step has been
  /// running, and [faceSize], how big the face is in the frame (any unit,
  /// e.g. its box width). Returns true when the threshold moved.
  bool observe(double measured, Duration elapsed, double faceSize) {
    if (!autoAdjust || !measured.isFinite) return false;
    final t = elapsed.inMilliseconds;
    _record(t, passWhenBelow ? -measured : measured, faceSize);

    if (t < _graceMs) return false;
    if (_lastMoveMs != null && t - _lastMoveMs! < _intervalMs) return false;

    final held = _heldValue(t);
    if (held == null) return false;
    final valueUp = passWhenBelow ? -_value : _value;
    // What they keep up can touch a threshold on its best frames and still
    // not pass a gesture that needs it held, so carry on for those. A
    // resting state (open eyes) that clears it needs nothing.
    if (!fromRest && held > valueUp) return false;

    final defaultUp = passWhenBelow ? -defaultValue : defaultValue;
    final easiestUp = passWhenBelow
        ? -math.max(_boundA, _boundB)
        : math.min(_boundA, _boundB);
    double rest = 0;
    double floor = double.negativeInfinity;
    if (fromRest) {
      final size = _median(
        _window(_frames.length - 1, _restWindowMs).map((f) => f.size),
      );
      final r = _restValue(size);
      if (r == null || defaultUp - r <= 0) return false;
      rest = r;
      floor = rest + _minLift * (defaultUp - rest);
      if (holdMs > 0) {
        final noise = _noiseTimes * _quantile(_noise, _noiseQuantile);
        // Not clearly above rest, or not got to by a rise: a resting face's
        // flicker or drift, not a try.
        if (held - rest <= noise || !_rose(rest, held, size)) return false;
        floor = math.max(floor, rest + noise);
      }
    }

    final lift = held - rest;
    final gap = valueUp - rest;
    if (lift <= 0 || gap <= 0) return false;
    final progress = lift / gap;
    final almost = progress >= 1 - triggerFraction;
    final stuckButTrying =
        t >= _hardRelaxAfterMs && progress >= _hardRelaxMinProgress;
    if (!almost && !stuckButTrying) return false;

    final target = math.max(
      held - _aimBelow * lift,
      math.max(floor, easiestUp),
    );
    if (target >= valueUp - 1e-9) return false;
    final next = math.max(target, valueUp - _stepFraction * defaultValue.abs());
    _value = passWhenBelow ? -next : next;
    _relaxations++;
    _lastMoveMs = t;
    _rest = fromRest ? rest : null;
    _held = held;
    return true;
  }

  void _record(int t, double up, double size) {
    // The change since the frame [_noiseLagMs] ago.
    for (var i = _frames.length - 1; i >= 0; i--) {
      if (_frames[i].t <= t - _noiseLagMs) {
        _noise.add((up - _frames[i].up).abs());
        break;
      }
    }
    _frames.add(_Frame(t, up, size));
    // Keep what the held value and the noise lag need.
    final keepFrom = t - _recentMs - holdMs - _restWindowMs;
    while (_frames.isNotEmpty && _frames.first.t < keepFrom) {
      _frames.removeAt(0);
    }

    final stretch = _window(_frames.length - 1, _restWindowMs);
    if (stretch.length < _restMinFrames) return;
    final sizes = stretch.map((f) => f.size);
    final smallest = sizes.reduce(math.min);
    // Only stretches where the face held still count.
    if (sizes.reduce(math.max) > smallest * (1 + _steadySize)) return;
    _stretches.add(
      _Stretch(t, _median(stretch.map((f) => f.up)), _median(sizes)),
    );
  }

  /// The frames in the [ms] up to and including frame [i].
  List<_Frame> _window(int i, int ms) {
    final end = _frames[i].t;
    final out = <_Frame>[];
    for (var j = i; j >= 0 && _frames[j].t > end - ms; j--) {
      out.add(_frames[j]);
    }
    return out;
  }

  /// The most the person has kept up for [holdMs], lately.
  double? _heldValue(int t) {
    double? best;
    for (var i = 0; i < _frames.length; i++) {
      if (_frames[i].t < t - _recentMs) continue;
      final double v;
      if (holdMs == 0) {
        v = _frames[i].up;
      } else {
        final w = _window(i, holdMs);
        if (w.length < 2) continue;
        v = _median(w.map((f) => f.up));
      }
      if (best == null || v > best) best = v;
    }
    return best;
  }

  bool _sameSize(_Stretch s, double size) =>
      (s.size - size).abs() <= _sameDistance * size;

  /// The lowest steady stretch with the face about [size].
  double? _restValue(double size) {
    double? rest;
    for (final s in _stretches) {
      if (!_sameSize(s, size)) continue;
      if (rest == null || s.up < rest) rest = s.up;
    }
    return rest;
  }

  /// Whether the face got from near [rest] to near [held] quickly, at
  /// about [size], at some point this step.
  bool _rose(double rest, double held, double size) {
    final low = rest + _riseFrom * (held - rest);
    final high = rest + _riseTo * (held - rest);
    for (var b = _stretches.length - 1; b >= 0; b--) {
      final to = _stretches[b];
      if (to.up < high || !_sameSize(to, size)) continue;
      for (var a = b - 1; a >= 0; a--) {
        final from = _stretches[a];
        if (from.t < to.t - _riseWithinMs) break;
        if (from.up <= low && _sameSize(from, size)) return true;
      }
    }
    return false;
  }

  static double _median(Iterable<double> values) {
    final v = values.toList()..sort();
    final m = v.length ~/ 2;
    return v.length.isOdd ? v[m] : (v[m - 1] + v[m]) / 2;
  }

  static double _quantile(List<double> values, double q) {
    if (values.isEmpty) return 0;
    final v = List.of(values)..sort();
    return v[math.min(v.length - 1, (q * v.length).floor())];
  }
}

class _Frame {
  const _Frame(this.t, this.up, this.size);
  final int t;
  final double up;
  final double size;
}

/// The median value and face size over the [_restWindowMs] up to [t],
/// with the face steady.
class _Stretch {
  const _Stretch(this.t, this.up, this.size);
  final int t;
  final double up;
  final double size;
}
