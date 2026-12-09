import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfforge/services/doc_scan.dart';

/// Foto sintetica: tavolo scuro con un foglio chiaro inclinato.
Raster _photo(int w, int h, Corners quad) {
  final r = Raster(w, h);
  final q = [for (final c in quad) (x: c.x * (w - 1), y: c.y * (h - 1))];
  bool inside(double x, double y) {
    for (var i = 0; i < 4; i++) {
      final a = q[i], b = q[(i + 1) % 4];
      if ((b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x) < 0) return false;
    }
    return true;
  }

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final paper = inside(x.toDouble(), y.toDouble());
      // righe di "testo" scure dentro al foglio
      final text = paper && y % 24 < 3 && x % 50 < 40;
      final v = text ? 30 : (paper ? 240 : 80);
      final i = (y * w + x) * 3;
      r.rgb[i] = v;
      r.rgb[i + 1] = paper ? v : 60;
      r.rgb[i + 2] = paper ? v : 45;
    }
  }
  return r;
}

void main() {
  const quad = [
    (x: 0.24, y: 0.13),
    (x: 0.83, y: 0.21),
    (x: 0.76, y: 0.89),
    (x: 0.14, y: 0.80),
  ];

  test('trova i 4 angoli del foglio', () {
    final found = detectDocument(_photo(800, 1000, quad));
    expect(found, isNotNull);
    for (var i = 0; i < 4; i++) {
      final d = math.sqrt(math.pow(found![i].x - quad[i].x, 2) + math.pow(found[i].y - quad[i].y, 2));
      expect(d, lessThan(0.03), reason: 'angolo $i: ${found[i]} invece di ${quad[i]}');
    }
  });

  test('foto senza foglio: nessun angolo', () {
    final r = Raster(300, 400)..rgb.fillRange(0, 300 * 400 * 3, 128);
    expect(detectDocument(r), isNull);
  });

  test('raddrizza in un rettangolo con proporzioni plausibili', () {
    final out = warp(_photo(800, 1000, quad), quad);
    expect(out.h / out.w, inInclusiveRange(1.2, 1.5));
    // la zona centrale del risultato è carta (chiara, con un po' di testo)
    var sum = 0, n = 0;
    for (var y = out.h ~/ 2 - 20; y < out.h ~/ 2 + 20; y++) {
      for (var x = out.w ~/ 2 - 20; x < out.w ~/ 2 + 20; x++) {
        sum += out.rgb[(y * out.w + x) * 3];
        n++;
      }
    }
    expect(sum / n, greaterThan(150));
  });

  test('rotazione di 90° scambia le dimensioni', () {
    final r = rotateQuarter(Raster(30, 20), 1);
    expect((r.w, r.h), (20, 30));
  });

  test('effetto scanner: carta in ombra diventa bianca', () {
    final r = Raster(400, 400);
    for (var y = 0; y < 400; y++) {
      for (var x = 0; x < 400; x++) {
        final v = x < 200 ? 230 : 120; // metà in ombra
        final i = (y * 400 + x) * 3;
        r.rgb.fillRange(i, i + 3, v);
      }
    }
    final c = cleanDocument(r);
    expect(c.rgb[(200 * 400 + 350) * 3], greaterThan(230));
  });
}
