import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:liveness/src/adaptive_threshold.dart';

import 'fixtures/mouth_runs.dart';

/// A frame: time into the step (ms), the measured signal, the face's size.
typedef Frame = (int, double, double);

AdaptiveThreshold mouth(double bar) => AdaptiveThreshold(
  name: 'mouthOpenRatio',
  defaultValue: bar,
  passWhenBelow: false,
  autoAdjust: true,
  tolerance: 0.8,
  triggerFraction: 0.5,
  holdMs: 700,
);

/// Plays [frames] through the open-mouth check as the controller does: a
/// frame over the bar counts one up, one under it one down, and [needed]
/// passes. Returns when it passed (ms into the step), or null.
int? replay(AdaptiveThreshold bar, List<Frame> frames, {int needed = 3}) {
  var count = 0;
  for (final (t, v, size) in frames) {
    bar.observe(v, Duration(milliseconds: t), size);
    count = v > bar.value ? count + 1 : math.max(0, count - 1);
    if (count >= needed) return t;
  }
  return null;
}

/// A face at [fps] for [seconds]: at rest around [rest] until [opensAt] ms,
/// then (if [open] is given) holding around [open], optionally in
/// [cycle] (open ms, closed ms). [flicker] is how often a frame jumps 0.02–
/// 0.05 the way ML Kit's lip contours do.
List<Frame> face({
  required double rest,
  double restNoise = 0.004,
  double? open,
  double openNoise = 0.006,
  int opensAt = 1000,
  (int, int)? cycle,
  double flicker = 0,
  int fps = 7,
  int seconds = 30,
  int seed = 1,
}) {
  final random = math.Random(seed);
  double gauss() =>
      math.sqrt(-2 * math.log(1 - random.nextDouble())) *
      math.cos(2 * math.pi * random.nextDouble());
  final frames = <Frame>[];
  for (var t = 0; t < seconds * 1000; t += 1000 ~/ fps) {
    final opening =
        open != null &&
        t >= opensAt &&
        (cycle == null || (t - opensAt) % (cycle.$1 + cycle.$2) < cycle.$1);
    var v = opening ? open + gauss() * openNoise : rest + gauss() * restNoise;
    if (random.nextDouble() < flicker) v += 0.02 + random.nextDouble() * 0.03;
    frames.add((t, math.max(0, v), 100));
  }
  return frames;
}

void main() {
  group('recorded on a phone', () {
    for (final (bar, needed) in [(0.15, 3), (0.18, 4)]) {
      test('a mouth open at the start of the step, then closed, passes '
          'only once it opens again (bar $bar)', () {
        final passed = replay(mouth(bar), screenRun1, needed: needed);
        expect(passed, greaterThanOrEqualTo(7900));
      });

      test('39 s of a flickering closed mouth, and the phone moved, never '
          'pass; the opening does (bar $bar)', () {
        final threshold = mouth(bar);
        final passed = replay(threshold, screenRun3, needed: needed);
        expect(passed, greaterThanOrEqualTo(39400));
        // The bar stayed above where this closed mouth usually sits.
        expect(threshold.value, greaterThan(0.1));
      });
    }

    test('the opening passes in the app check', () {
      expect(replay(mouth(0.15), phoneRun), greaterThanOrEqualTo(2300));
    });
  });

  group('a closed mouth never passes and keeps the bar', () {
    test('on a sharp camera', () {
      final bar = mouth(0.15);
      expect(replay(bar, face(rest: 0.02)), isNull);
      expect(bar.value, 0.15);
    });

    for (final (seed, fps) in [(1, 7), (2, 7), (3, 7), (7, 30)]) {
      test('on a noisy camera with flicker, seed $seed at $fps fps', () {
        final bar = mouth(0.15);
        final frames = face(
          rest: 0.08,
          restNoise: 0.012,
          flicker: 0.08,
          fps: fps,
          seed: seed,
        );
        expect(replay(bar, frames), isNull);
        expect(bar.value, 0.15);
      });
    }

    test('that drifts up as the light changes', () {
      final random = math.Random(8);
      final frames = <Frame>[
        for (var t = 0; t < 30000; t += 143)
          (
            t,
            math.min(0.10, 0.06 + math.max(0, t - 10000) / 5000 * 0.04) +
                (random.nextDouble() - 0.5) * 0.03 +
                (random.nextDouble() < 0.06 ? 0.03 : 0),
            100,
          ),
      ];
      expect(replay(mouth(0.15), frames), isNull);
    });
  });

  group('someone who opens, but not wide enough, is helped through', () {
    for (final bar in [0.15, 0.18]) {
      test('holding it open (bar $bar)', () {
        final passed = replay(
          mouth(bar),
          face(rest: 0.02, open: 0.10),
          needed: bar == 0.15 ? 3 : 4,
        );
        expect(passed, lessThan(10000));
      });
    }

    test('opening and closing', () {
      final frames = face(rest: 0.02, open: 0.10, cycle: (1500, 1000));
      expect(replay(mouth(0.15), frames), lessThan(10000));
    });

    test('starting late', () {
      final frames = face(rest: 0.02, open: 0.10, opensAt: 6000);
      expect(replay(mouth(0.15), frames), lessThan(12000));
    });

    test('at 30 frames a second', () {
      final frames = face(rest: 0.02, open: 0.10, fps: 30);
      expect(replay(mouth(0.15), frames, needed: 6), lessThan(10000));
    });

    test('on a noisy camera, opening clearly', () {
      final frames = face(
        rest: 0.08,
        restNoise: 0.012,
        open: 0.17,
        openNoise: 0.012,
        flicker: 0.05,
      );
      expect(replay(mouth(0.18), frames, needed: 4), lessThan(12000));
    });

    test('but on a noisy camera, an opening no bigger than its flicker '
        "doesn't bring the bar under it: a closed mouth looks the same", () {
      final bar = mouth(0.15);
      final frames = face(
        rest: 0.08,
        restNoise: 0.012,
        open: 0.14,
        openNoise: 0.012,
        flicker: 0.05,
      );
      for (final (t, v, size) in frames) {
        bar.observe(v, Duration(milliseconds: t), size);
      }
      expect(bar.value, greaterThan(0.14));
    });

    test('but never below 40% of the way from their closed mouth', () {
      final bar = mouth(0.15);
      // Barely parted lips: a third of the way.
      expect(replay(bar, face(rest: 0.02, open: 0.06)), isNull);
      expect(bar.value, greaterThanOrEqualTo(0.02 + 0.4 * 0.13 - 0.005));
    });
  });

  test('auto-adjust off leaves the bar alone', () {
    final bar = AdaptiveThreshold(
      name: 'mouthOpenRatio',
      defaultValue: 0.15,
      passWhenBelow: false,
      autoAdjust: false,
      tolerance: 0.8,
      triggerFraction: 0.5,
      holdMs: 700,
    );
    expect(replay(bar, face(rest: 0.02, open: 0.10)), isNull);
    expect(bar.value, 0.15);
  });

  group('the other gestures', () {
    test('partial blinks raise the eyes-closed cutoff past them', () {
      final closed = AdaptiveThreshold(
        name: 'blinkEyeClosed',
        defaultValue: 0.3,
        passWhenBelow: true,
        autoAdjust: true,
        tolerance: 0.8,
        triggerFraction: 0.5,
      );
      // Open eyes, and a blink every 1.5 s that only gets down to 0.45.
      for (var t = 0; t < 15000; t += 143) {
        final blinking = t > 1000 && t % 1500 < 200;
        closed.observe(blinking ? 0.45 : 0.98, Duration(milliseconds: t), 100);
      }
      expect(closed.value, greaterThan(0.45));
      expect(closed.value, lessThanOrEqualTo(0.3 * 1.8));
    });

    test('eyes that never read wide open lower the eyes-open bar', () {
      final open = AdaptiveThreshold(
        name: 'blinkEyeOpen',
        defaultValue: 0.7,
        passWhenBelow: false,
        autoAdjust: true,
        tolerance: 0.8,
        triggerFraction: 0.5,
        holdMs: 700,
        fromRest: false,
      );
      for (var t = 0; t < 10000; t += 143) {
        open.observe(0.62, Duration(milliseconds: t), 100);
      }
      expect(open.value, lessThan(0.62));
    });

    test('eyes that already read open leave the eyes-open bar alone', () {
      final open = AdaptiveThreshold(
        name: 'blinkEyeOpen',
        defaultValue: 0.7,
        passWhenBelow: false,
        autoAdjust: true,
        tolerance: 0.8,
        triggerFraction: 0.5,
        holdMs: 700,
        fromRest: false,
      );
      for (var t = 0; t < 10000; t += 143) {
        open.observe(0.79, Duration(milliseconds: t), 100);
      }
      expect(open.value, 0.7);
    });

    test('a small turn is helped, a head held still is not', () {
      AdaptiveThreshold turn() => AdaptiveThreshold(
        name: 'turnAngle',
        defaultValue: 15,
        passWhenBelow: false,
        autoAdjust: true,
        tolerance: 0.8,
        triggerFraction: 0.5,
      );
      final turning = turn();
      final still = turn();
      for (var t = 0; t < 20000; t += 143) {
        final at = Duration(milliseconds: t);
        // Turns to 10° and back every 2 s.
        turning.observe(t > 1000 && t % 2000 < 800 ? 10 : 1, at, 100);
        still.observe(1 + (t % 3) * 0.5, at, 100);
      }
      expect(turning.value, lessThan(10));
      expect(still.value, 15);
    });
  });
}
