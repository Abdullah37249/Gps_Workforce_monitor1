// 22 Oct (trip test): pure rules for coarse ghost jumps (Wi-Fi / cell fixes far from a parked phone).

/// Pure (22 Oct, trip test): a coarse fix (Wi-Fi / cell, no speed) far from a precise last point
/// is held for one tick instead of being saved as movement — parked phones jumped 780 m and back.
bool suspectJump({required double? lastAccM, required double fixAccM, required double speed, required double movedM}) {
  if (lastAccM == null || lastAccM > 30) return false;
  if (fixAccM <= 50 || speed >= 1.0) return false;
  return movedM > fixAccM;
}

/// Pure (22 Oct): a held fix was a ghost when the next fix is back at the last point.
bool backAtLast({required double movedM, required double lastAccM, required double fixAccM, required double minDistM}) =>
    movedM <= [lastAccM, fixAccM, minDistM, 20.0].reduce((a, b) => a > b ? a : b);
