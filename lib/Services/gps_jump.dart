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

/// Pure (23 Oct, server prod data): a held coarse jump is real movement only when the next fix is
/// also away from the last point AND agrees with the held one (within both accuracies), at a
/// speed a person can travel. Ghosts alternated parked → 780 m → parked, so each was held then
/// let through; now a ghost that is never confirmed is never saved.
bool confirmsHeld({required double heldToFixM, required double heldAccM, required double fixAccM,
        required double movedM, required double secondsSinceLast}) =>
    heldToFixM <= heldAccM + fixAccM && (secondsSinceLast <= 0 || movedM / secondsSinceLast <= 70);

/// Pure (23 Oct): the same coordinate (6 decimals) as an earlier rejected ghost — cached cell /
/// Wi-Fi fixes repeat exactly (32.502448,74.510623 at 100 m came back four times).
String ghostKey(double lat, double lng) => '${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}';
