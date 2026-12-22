part of 'liveness_controller.dart';

/// All per-step thresholds resolved from [LivenessThresholds]: config value if
/// set, package default otherwise. The gesture thresholds are [AdaptiveThreshold]s;
/// frame counts and capture-quality gates are plain values (configurable, never
/// auto-adjusted).
class _ResolvedThresholds {
  _ResolvedThresholds(LivenessThresholds c)
    : blinkCount = c.blinkCount ?? 2,
      mouthOpenFrames = c.mouthOpenFrameCount ?? (Platform.isIOS ? 6 : 4),
      smileFrames = c.smileFrameCount ?? 16,
      headShakeReversals = c.headShakeReversals ?? (Platform.isIOS ? 2 : 1),
      nodReversals = c.nodReversals ?? 1,
      captureYaw = c.captureYawDegrees ?? 5.0,
      capturePitch = c.capturePitchDegrees ?? 8.0,
      captureRoll = c.captureRollDegrees ?? 8.0,
      minFaceWidthRatio = c.minFaceWidthRatio ?? 0.26,
      maxFaceWidthRatio = c.maxFaceWidthRatio ?? 0.72,
      maxFaceCenterOffset = c.maxFaceCenterOffset ?? 0.18,
      faceCenterY = c.faceCenterTargetY ?? 0.5,
      minBrightness = c.minFrameBrightness ?? 55,
      maxBrightness = c.maxFrameBrightness ?? 225,
      holdFrames = c.captureHoldFrames ?? 20,
      blinkOpen = AdaptiveThreshold(
        name: 'blinkEyeOpen',
        defaultValue: c.blinkEyeOpenProbability ?? 0.7,
        passWhenBelow: false,
        autoAdjust: c.autoAdjust,
        tolerance: c.autoAdjustTolerance,
        triggerFraction: c.autoAdjustTriggerFraction,
        // Open eyes are the resting state itself, kept up between blinks.
        holdMs: 700,
        fromRest: false,
      ),
      blinkClosed = AdaptiveThreshold(
        name: 'blinkEyeClosed',
        defaultValue: c.blinkEyeClosedProbability ?? 0.3,
        passWhenBelow: true,
        autoAdjust: c.autoAdjust,
        tolerance: c.autoAdjustTolerance,
        triggerFraction: c.autoAdjustTriggerFraction,
      ),
      mouthRatio = AdaptiveThreshold(
        name: 'mouthOpenRatio',
        defaultValue: c.mouthOpenRatio ?? (Platform.isIOS ? 0.2 : 0.18),
        passWhenBelow: false,
        autoAdjust: c.autoAdjust,
        tolerance: c.autoAdjustTolerance,
        triggerFraction: c.autoAdjustTriggerFraction,
        // The mouth has to stay open for a few frames to pass.
        holdMs: 700,
      ),
      smileProb = AdaptiveThreshold(
        name: 'smileProbability',
        defaultValue: c.smileProbability ?? (Platform.isIOS ? 0.8 : 0.7),
        passWhenBelow: false,
        autoAdjust: c.autoAdjust,
        tolerance: c.autoAdjustTolerance,
        triggerFraction: c.autoAdjustTriggerFraction,
        holdMs: 700,
      ),
      headShakeAngle = AdaptiveThreshold(
        name: 'headShakeAngle',
        defaultValue: c.headShakeAngle ?? (Platform.isIOS ? 11.5 : 10),
        passWhenBelow: false,
        autoAdjust: c.autoAdjust,
        tolerance: c.autoAdjustTolerance,
        triggerFraction: c.autoAdjustTriggerFraction,
      ),
      nodAngle = AdaptiveThreshold(
        name: 'nodAngle',
        defaultValue: c.nodAngle ?? 10.0,
        passWhenBelow: false,
        autoAdjust: c.autoAdjust,
        tolerance: c.autoAdjustTolerance,
        triggerFraction: c.autoAdjustTriggerFraction,
      ),
      turnAngle = AdaptiveThreshold(
        name: 'turnAngle',
        defaultValue: c.turnAngle ?? 15.0,
        passWhenBelow: false,
        autoAdjust: c.autoAdjust,
        tolerance: c.autoAdjustTolerance,
        triggerFraction: c.autoAdjustTriggerFraction,
      );

  final int blinkCount;
  final int mouthOpenFrames;
  final int smileFrames;
  final int headShakeReversals;
  final int nodReversals;
  final double captureYaw;
  final double capturePitch;
  final double captureRoll;
  final double minFaceWidthRatio;
  final double maxFaceWidthRatio;
  final double maxFaceCenterOffset;
  final double faceCenterY;
  final double minBrightness;
  final double maxBrightness;
  final int holdFrames;

  final AdaptiveThreshold blinkOpen;
  final AdaptiveThreshold blinkClosed;
  final AdaptiveThreshold mouthRatio;
  final AdaptiveThreshold smileProb;
  final AdaptiveThreshold headShakeAngle;
  final AdaptiveThreshold nodAngle;
  final AdaptiveThreshold turnAngle;

  List<AdaptiveThreshold> get adaptive => [
    blinkOpen,
    blinkClosed,
    mouthRatio,
    smileProb,
    headShakeAngle,
    nodAngle,
    turnAngle,
  ];
}

/// Per-step tracking of how close the user is getting, and the runtime
/// nudging of the gesture thresholds toward a struggling user.
extension _Adaptation on LivenessController {
  /// Called when a step begins (first step, or after each completed gesture).
  /// Resets the per-step adaptation bookkeeping.
  void _beginStepTracking() {
    _stepStartedAt = DateTime.now();
    _stepBest.clear();
    for (final t in _thr.adaptive) {
      t.beginStep();
    }
  }

  /// Records [measured] for [t] this step (and the user's closest value, for
  /// the result) and lets auto-adjust ease [t] toward a user who is clearly
  /// trying and landing short. See [AdaptiveThreshold].
  void _trackApproach(AdaptiveThreshold t, double measured, Face face) {
    final prev = _stepBest[t.name];
    final closer =
        prev == null || (t.passWhenBelow ? measured < prev : measured > prev);
    if (closer) _stepBest[t.name] = measured;

    final elapsed = DateTime.now().difference(_stepStartedAt);
    if (t.observe(measured, elapsed, face.boundingBox.width)) {
      debugPrint(
        'adapt ${t.name}: ${t.value.toStringAsFixed(3)} '
        '(default ${t.defaultValue.toStringAsFixed(3)}, '
        'rest ${t.rest?.toStringAsFixed(3) ?? '-'}, '
        'held ${t.held?.toStringAsFixed(3) ?? '-'})',
      );
    }
  }

  /// The representative adaptive threshold behind [g] (blink is reported by
  /// its harder eyes-closed cutoff).
  AdaptiveThreshold? _thresholdFor(LivenessGesture g) => switch (g) {
    LivenessGesture.blink => _thr.blinkClosed,
    LivenessGesture.mouthOpen => _thr.mouthRatio,
    LivenessGesture.smile => _thr.smileProb,
    LivenessGesture.headShake => _thr.headShakeAngle,
    LivenessGesture.nod => _thr.nodAngle,
    LivenessGesture.turnLeft || LivenessGesture.turnRight => _thr.turnAngle,
  };

  /// Snapshots where [gesture]'s threshold landed, for the result payload.
  void _recordThresholdOutcome(LivenessGesture gesture) {
    final t = _thresholdFor(gesture);
    if (t == null) return;
    _thresholdAdjustments[gesture.name] = {
      'default': t.defaultValue,
      'effective': t.value,
      'relaxations': t.relaxations.toDouble(),
      if (_stepBest[t.name] != null) 'bestApproach': _stepBest[t.name]!,
    };
  }
}
