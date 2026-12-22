// language: Dart, file: lib/utils/bus_glide.dart, target: Flutter (student map)
// Pure glide math for the animated bus marker: where a marker should be
// between two GPS fixes and which way it should face. Deliberately free of
// Flutter imports so the interpolation is unit-testable headlessly.

import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Cubic ease-in-out on [t] clamped to [0, 1]: slow out of the old fix,
/// slow into the new one — a bus glides away and settles instead of
/// sliding at constant speed like a slider knob.
double easeInOutCubic(double t) {
  if (t <= 0) return 0;
  if (t >= 1) return 1;
  return t < 0.5
      ? 4 * t * t * t
      : 1 - math.pow(-2 * t + 2, 3) / 2;
}

/// One marker's motion state between fixes: from [from] to [to] over
/// [duration], with the icon's heading interpolated the same way (shortest
/// arc, so a bus turning through north does not spin the long way round).
class BusGlide {
  final LatLng from;
  final LatLng to;
  final double headingFrom;
  final double headingTo;
  final DateTime startedAt;
  final Duration duration;

  const BusGlide({
    required this.from,
    required this.to,
    required this.headingFrom,
    required this.headingTo,
    required this.startedAt,
    required this.duration,
  });

  /// A marker exactly where its fix says it is — no motion. Used for a
  /// bus's first sighting (it must APPEAR at the bus, never fly in) and
  /// for a hop too large to be motion (a feed gap must not glide the bus
  /// across half the route).
  factory BusGlide.atRest(LatLng point, double heading, DateTime now) =>
      BusGlide(
        from: point,
        to: point,
        headingFrom: heading,
        headingTo: heading,
        startedAt: now,
        duration: Duration.zero,
      );

  /// Whether [now] is at or past the end of the hop.
  bool isDone(DateTime now) =>
      duration == Duration.zero || now.difference(startedAt) >= duration;

  /// Eased progress in [0, 1]; 0 before [startedAt], 1 at/after the end.
  double progress(DateTime now) {
    if (duration == Duration.zero) return 1;
    final elapsed = now.difference(startedAt).inMicroseconds;
    if (elapsed <= 0) return 0;
    final total = duration.inMicroseconds;
    return elapsed >= total ? 1 : elapsed / total;
  }

  /// Rendered position at [now]: [from] before the hop starts, [to] once
  /// it lands, the eased blend in between. Longitude lerp is plain — this
  /// project's routes never cross the anti-meridian.
  LatLng pointAt(DateTime now) {
    if (duration == Duration.zero || !now.isBefore(startedAt.add(duration))) {
      return to;
    }
    final e = easeInOutCubic(progress(now));
    return LatLng(
      from.latitude + (to.latitude - from.latitude) * e,
      from.longitude + (to.longitude - from.longitude) * e,
    );
  }

  /// Rendered heading at [now]: shortest-arc interpolation, normalised to
  /// [0, 360). 350° -> 10° turns +20° through north, never -340° around.
  double headingAt(DateTime now) {
    if (duration == Duration.zero) return headingTo;
    final e = easeInOutCubic(progress(now));
    var delta = (headingTo - headingFrom) % 360;
    if (delta > 180) delta -= 360;
    if (delta < -180) delta += 360;
    final heading = headingFrom + delta * e;
    return (heading % 360 + 360) % 360;
  }
}
