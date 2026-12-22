// language: Dart, file: test/bus_glide_test.dart, target: flutter test
// Headless coverage for the animated bus marker's glide math: the easing,
// the position blend, and the shortest-arc heading rule. The map screen
// owns when a glide STARTS; this pins down what a glide RENDERS.

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:university_point_locator/utils/bus_glide.dart';

void main() {
  final start = DateTime.utc(2026, 12, 22, 8, 0, 0);
  const hop = Duration(milliseconds: 1000);
  const from = LatLng(24.8600, 67.0100);
  const to = LatLng(24.8610, 67.0120);

  BusGlide glide({DateTime? began, Duration? duration}) => BusGlide(
    from: from,
    to: to,
    headingFrom: 350,
    headingTo: 10,
    startedAt: began ?? start,
    duration: duration ?? hop,
  );

  group('easeInOutCubic', () {
    test('anchors at 0 and 1', () {
      expect(easeInOutCubic(0), 0);
      expect(easeInOutCubic(1), 1);
      // Clamped outside the range: a late frame must not overshoot.
      expect(easeInOutCubic(-0.5), 0);
      expect(easeInOutCubic(1.5), 1);
    });

    test('is symmetric through the midpoint', () {
      expect(easeInOutCubic(0.5), 0.5);
      // 4t^3 on the first half; the mirror on the second.
      expect(easeInOutCubic(0.25), closeTo(0.0625, 1e-9));
      expect(easeInOutCubic(0.75), closeTo(0.9375, 1e-9));
      // Ease means slow at the ends: the first quarter covers less than
      // a quarter of the distance.
      expect(easeInOutCubic(0.25), lessThan(0.25));
    });
  });

  group('BusGlide.pointAt', () {
    test('rest state sits exactly on the fix at any time', () {
      final rest = BusGlide.atRest(to, 42, start);
      expect(rest.isDone(start), isTrue);
      expect(rest.progress(start), 1);
      expect(rest.pointAt(start).latitude, to.latitude);
      expect(rest.pointAt(start).longitude, to.longitude);
      expect(rest.pointAt(start.add(const Duration(hours: 1))), to);
    });

    test('starts at from, lands on to', () {
      final g = glide();
      expect(g.pointAt(start), from);
      expect(g.pointAt(start.add(hop)), to);
      // Past the end stays parked on the target.
      expect(g.pointAt(start.add(const Duration(seconds: 5))), to);
      expect(g.isDone(start), isFalse);
      expect(g.isDone(start.add(hop)), isTrue);
    });

    test('midpoint is the halfway blend', () {
      final g = glide();
      final mid = g.pointAt(start.add(const Duration(milliseconds: 500)));
      expect(mid.latitude, closeTo((from.latitude + to.latitude) / 2, 1e-9));
      expect(mid.longitude, closeTo((from.longitude + to.longitude) / 2, 1e-9));
    });

    test('easing holds the marker near the old fix early in the hop', () {
      final g = glide();
      // 25% of the time covers only ~6% of the distance (ease-in).
      final early = g.pointAt(start.add(const Duration(milliseconds: 250)));
      final span = to.latitude - from.latitude;
      expect(
        (early.latitude - from.latitude) / span,
        closeTo(0.0625, 1e-9),
      );
    });

    test('a glide never runs past its own duration', () {
      final g = glide(began: start.subtract(const Duration(seconds: 2)));
      expect(g.isDone(start), isTrue);
      expect(g.pointAt(start), to);
    });
  });

  group('BusGlide.headingAt', () {
    test('shortest arc: 350 -> 10 turns +20 through north', () {
      final g = glide();
      expect(g.headingAt(start), 350);
      expect(g.headingAt(start.add(hop)), 10);
      // Halfway is exactly north (360 normalised to 0), never the long
      // way round through 180.
      expect(
        g.headingAt(start.add(const Duration(milliseconds: 500))),
        closeTo(0, 1e-9),
      );
    });

    test('result always stays inside [0, 360)', () {
      final g = glide(
        began: start,
        duration: const Duration(milliseconds: 700),
      );
      for (var ms = 0; ms <= 700; ms += 70) {
        final h = g.headingAt(start.add(Duration(milliseconds: ms)));
        expect(h, greaterThanOrEqualTo(0));
        expect(h, lessThan(360));
      }
    });

    test('rest state reports the fix heading directly', () {
      final rest = BusGlide.atRest(to, 275, start);
      expect(rest.headingAt(start), 275);
    });
  });
}
