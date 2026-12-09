/// Raddrizzamento documenti da foto, in puro Dart (gira in un isolate):
/// - rilevamento automatico dei 4 angoli del foglio
/// - correzione prospettica (omografia + interpolazione bilineare)
/// - "pulizia" stile scanner: rimuove ombre e illuminazione non uniforme
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Punto con coordinate normalizzate 0..1 rispetto all'immagine.
typedef P = ({double x, double y});

/// Angoli in ordine: alto-sx, alto-dx, basso-dx, basso-sx.
typedef Corners = List<P>;

const Corners fullFrame = [
  (x: 0.0, y: 0.0),
  (x: 1.0, y: 0.0),
  (x: 1.0, y: 1.0),
  (x: 0.0, y: 1.0),
];

/// Immagine RGB a 8 bit, 3 byte per pixel.
class Raster {
  Raster(this.w, this.h, [Uint8List? rgb]) : rgb = rgb ?? Uint8List(w * h * 3);
  final int w, h;
  final Uint8List rgb;
}

Raster decodeRaster(Uint8List bytes, {int maxSide = 0}) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw const FormatException('Formato immagine non supportato');
  var image = img.bakeOrientation(decoded);
  final long = math.max(image.width, image.height);
  if (maxSide > 0 && long > maxSide) {
    image = image.width >= image.height
        ? img.copyResize(image, width: maxSide, interpolation: img.Interpolation.average)
        : img.copyResize(image, height: maxSide, interpolation: img.Interpolation.average);
  }
  final rgb = image.convert(format: img.Format.uint8, numChannels: 3);
  return Raster(rgb.width, rgb.height,
      Uint8List.fromList(rgb.getBytes(order: img.ChannelOrder.rgb)));
}

img.Image rasterToImage(Raster r) =>
    img.Image.fromBytes(width: r.w, height: r.h, bytes: r.rgb.buffer, numChannels: 3);

Uint8List encodeRaster(Raster r, {int quality = 90}) =>
    img.encodeJpg(rasterToImage(r), quality: quality);

// ================================================================ analisi

class AnalyzedPhoto {
  const AnalyzedPhoto(this.jpeg, this.width, this.height, this.corners);

  /// Foto già ruotata secondo EXIF e ridimensionata (niente più EXIF).
  final Uint8List jpeg;
  final int width, height;

  /// Angoli del foglio trovati, o null se non riconosciuto.
  final Corners? corners;
}

/// Normalizza la foto e cerca il foglio.
AnalyzedPhoto analyzePhoto(Uint8List bytes) {
  final r = decodeRaster(bytes, maxSide: 3000);
  return AnalyzedPhoto(encodeRaster(r, quality: 92), r.w, r.h, detectDocument(r));
}

/// Cerca il foglio: la regione chiara più grande (soglia di Otsu), poi il
/// quadrilatero di area massima inscritto nel suo inviluppo convesso.
Corners? detectDocument(Raster src) {
  const target = 360;
  final scale = target / math.max(src.w, src.h);
  final sw = math.max(8, (src.w * scale).round());
  final sh = math.max(8, (src.h * scale).round());

  // 1) scala di grigi ridotta (media per blocchi)
  var g = Uint8List(sw * sh);
  for (var y = 0; y < sh; y++) {
    final y0 = y * src.h ~/ sh, y1 = math.max(y0 + 1, (y + 1) * src.h ~/ sh);
    for (var x = 0; x < sw; x++) {
      final x0 = x * src.w ~/ sw, x1 = math.max(x0 + 1, (x + 1) * src.w ~/ sw);
      var sum = 0, n = 0;
      for (var yy = y0; yy < y1; yy += 2) {
        for (var xx = x0; xx < x1; xx += 2) {
          final i = (yy * src.w + xx) * 3;
          sum += (src.rgb[i] * 299 + src.rgb[i + 1] * 587 + src.rgb[i + 2] * 114) ~/ 1000;
          n++;
        }
      }
      g[y * sw + x] = sum ~/ n;
    }
  }
  // 2) sfocatura per eliminare testo e rumore dentro al foglio
  g = _boxBlur(_boxBlur(g, sw, sh, 2), sw, sh, 2);

  // 3) soglia di Otsu
  final t = _otsu(g);
  final bin = Uint8List(sw * sh);
  for (var i = 0; i < g.length; i++) {
    bin[i] = g[i] > t ? 1 : 0;
  }

  // 4) componente connessa chiara più grande
  final label = Int32List(sw * sh);
  final queue = Int32List(sw * sh);
  var best = 0, bestSize = 0, next = 0;
  for (var s = 0; s < bin.length; s++) {
    if (bin[s] == 0 || label[s] != 0) continue;
    next++;
    var head = 0, tail = 0, size = 0;
    queue[tail++] = s;
    label[s] = next;
    while (head < tail) {
      final p = queue[head++];
      size++;
      final x = p % sw, y = p ~/ sw;
      void visit(int q) {
        if (bin[q] == 1 && label[q] == 0) {
          label[q] = next;
          queue[tail++] = q;
        }
      }

      if (x > 0) visit(p - 1);
      if (x < sw - 1) visit(p + 1);
      if (y > 0) visit(p - sw);
      if (y < sh - 1) visit(p + sw);
    }
    if (size > bestSize) {
      bestSize = size;
      best = next;
    }
  }
  final total = sw * sh;
  if (bestSize < total * 0.12 || bestSize > total * 0.97) return null;

  // 5) inviluppo convesso dei pixel di bordo della componente
  final pts = <math.Point<double>>[];
  for (var y = 0; y < sh; y++) {
    for (var x = 0; x < sw; x++) {
      final p = y * sw + x;
      if (label[p] != best) continue;
      final edge = x == 0 || y == 0 || x == sw - 1 || y == sh - 1 ||
          label[p - 1] != best || label[p + 1] != best ||
          label[p - sw] != best || label[p + sw] != best;
      if (edge) pts.add(math.Point(x + 0.5, y + 0.5));
    }
  }
  final hull = _convexHull(pts);
  if (hull.length < 4) return null;

  // 6) quadrilatero: punti estremi lungo assi ruotati, si tiene il più grande
  List<math.Point<double>>? quad;
  var quadArea = 0.0;
  for (var deg = 0; deg < 90; deg += 3) {
    final a = deg * math.pi / 180;
    final c = math.cos(a), s = math.sin(a);
    // direzioni diagonali nel sistema ruotato
    final dirs = [(-c + s, -s - c), (c + s, s - c), (c - s, s + c), (-c - s, -s + c)];
    final q = [
      for (final (dx, dy) in dirs)
        hull.reduce((m, p) => p.x * dx + p.y * dy > m.x * dx + m.y * dy ? p : m)
    ];
    final area = _polyArea(q).abs();
    if (area > quadArea) {
      quadArea = area;
      quad = q;
    }
  }
  if (quad == null) return null;
  final hullArea = _polyArea(hull).abs();
  // la regione deve somigliare a un quadrilatero ed essere abbastanza grande
  if (quadArea < hullArea * 0.85 || quadArea < total * 0.12) return null;

  return _order([for (final p in quad) (x: p.x / sw, y: p.y / sh)]);
}

/// Ordina in alto-sx, alto-dx, basso-dx, basso-sx (senso orario sullo schermo).
Corners _order(List<P> p) {
  final cx = p.map((e) => e.x).reduce((a, b) => a + b) / p.length;
  final cy = p.map((e) => e.y).reduce((a, b) => a + b) / p.length;
  final sorted = [...p]..sort((a, b) =>
      math.atan2(a.y - cy, a.x - cx).compareTo(math.atan2(b.y - cy, b.x - cx)));
  // atan2 con y verso il basso: l'ordinamento crescente è orario sullo schermo
  var start = 0;
  for (var i = 1; i < 4; i++) {
    if (sorted[i].x + sorted[i].y < sorted[start].x + sorted[start].y) start = i;
  }
  return [for (var i = 0; i < 4; i++) sorted[(start + i) % 4]];
}

Uint8List _boxBlur(Uint8List src, int w, int h, int r) {
  final tmp = Uint8List(w * h), out = Uint8List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var s = 0, n = 0;
      for (var k = math.max(0, x - r); k <= math.min(w - 1, x + r); k++) {
        s += src[y * w + k];
        n++;
      }
      tmp[y * w + x] = s ~/ n;
    }
  }
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var s = 0, n = 0;
      for (var k = math.max(0, y - r); k <= math.min(h - 1, y + r); k++) {
        s += tmp[k * w + x];
        n++;
      }
      out[y * w + x] = s ~/ n;
    }
  }
  return out;
}

int _otsu(Uint8List g) {
  final hist = List<int>.filled(256, 0);
  for (final v in g) {
    hist[v]++;
  }
  final total = g.length;
  var sum = 0.0;
  for (var i = 0; i < 256; i++) {
    sum += i * hist[i];
  }
  var sumB = 0.0, wB = 0, best = 0.0, t = 127;
  for (var i = 0; i < 256; i++) {
    wB += hist[i];
    if (wB == 0) continue;
    final wF = total - wB;
    if (wF == 0) break;
    sumB += i * hist[i];
    final mB = sumB / wB, mF = (sum - sumB) / wF;
    final between = wB * wF * (mB - mF) * (mB - mF);
    if (between > best) {
      best = between;
      t = i;
    }
  }
  return t;
}

List<math.Point<double>> _convexHull(List<math.Point<double>> pts) {
  if (pts.length < 3) return pts;
  final p = [...pts]..sort((a, b) => a.x != b.x ? a.x.compareTo(b.x) : a.y.compareTo(b.y));
  double cross(math.Point<double> o, math.Point<double> a, math.Point<double> b) =>
      (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
  final lower = <math.Point<double>>[], upper = <math.Point<double>>[];
  for (final q in p) {
    while (lower.length >= 2 && cross(lower[lower.length - 2], lower.last, q) <= 0) {
      lower.removeLast();
    }
    lower.add(q);
  }
  for (final q in p.reversed) {
    while (upper.length >= 2 && cross(upper[upper.length - 2], upper.last, q) <= 0) {
      upper.removeLast();
    }
    upper.add(q);
  }
  return [...lower.sublist(0, lower.length - 1), ...upper.sublist(0, upper.length - 1)];
}

double _polyArea(List<math.Point<double>> p) {
  var a = 0.0;
  for (var i = 0; i < p.length; i++) {
    final j = (i + 1) % p.length;
    a += p[i].x * p[j].y - p[j].x * p[i].y;
  }
  return a / 2;
}

// ========================================================== raddrizzamento

/// Ritaglia il foglio delimitato da [corners] (normalizzati), lo porta a
/// rettangolo e lo ruota di [quarterTurns] × 90° in senso orario.
Uint8List straightenJpeg(Uint8List jpeg, Corners corners, int quarterTurns) {
  final src = decodeRaster(jpeg);
  var out = _isFull(corners) ? src : warp(src, corners);
  out = rotateQuarter(out, quarterTurns);
  return encodeRaster(out, quality: 92);
}

bool _isFull(Corners c) {
  for (var i = 0; i < 4; i++) {
    if ((c[i].x - fullFrame[i].x).abs() > 1e-3 || (c[i].y - fullFrame[i].y).abs() > 1e-3) {
      return false;
    }
  }
  return true;
}

Raster warp(Raster src, Corners corners, {int maxSide = 3000}) {
  final q = [for (final c in corners) (x: c.x * (src.w - 1), y: c.y * (src.h - 1))];
  double d(P a, P b) => math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2));
  var w = math.max(d(q[0], q[1]), d(q[3], q[2]));
  var h = math.max(d(q[0], q[3]), d(q[1], q[2]));
  final k = math.min(1.0, maxSide / math.max(w, h));
  final ow = math.max(1, (w * k).round()), oh = math.max(1, (h * k).round());

  // omografia: rettangolo di uscita → quadrilatero sorgente
  final hm = _homography(
    [(x: 0.0, y: 0.0), (x: ow - 1.0, y: 0.0), (x: ow - 1.0, y: oh - 1.0), (x: 0.0, y: oh - 1.0)],
    q,
  );
  final out = Raster(ow, oh);
  final s = src.rgb, o = out.rgb, sw = src.w, maxX = src.w - 1, maxY = src.h - 1;
  for (var y = 0; y < oh; y++) {
    for (var x = 0; x < ow; x++) {
      final den = hm[6] * x + hm[7] * y + 1;
      var fx = (hm[0] * x + hm[1] * y + hm[2]) / den;
      var fy = (hm[3] * x + hm[4] * y + hm[5]) / den;
      fx = fx < 0 ? 0.0 : (fx > maxX ? maxX.toDouble() : fx);
      fy = fy < 0 ? 0.0 : (fy > maxY ? maxY.toDouble() : fy);
      final x0 = fx.floor(), y0 = fy.floor();
      final x1 = math.min(x0 + 1, maxX), y1 = math.min(y0 + 1, maxY);
      final ax = fx - x0, ay = fy - y0;
      final i00 = (y0 * sw + x0) * 3, i10 = (y0 * sw + x1) * 3;
      final i01 = (y1 * sw + x0) * 3, i11 = (y1 * sw + x1) * 3;
      final oi = (y * ow + x) * 3;
      for (var c = 0; c < 3; c++) {
        final top = s[i00 + c] + (s[i10 + c] - s[i00 + c]) * ax;
        final bot = s[i01 + c] + (s[i11 + c] - s[i01 + c]) * ax;
        o[oi + c] = (top + (bot - top) * ay).round();
      }
    }
  }
  return out;
}

/// Coefficienti h0..h7 (h8 = 1) che mappano [from] → [to].
List<double> _homography(List<P> from, List<P> to) {
  final a = List.generate(8, (_) => List<double>.filled(9, 0));
  for (var i = 0; i < 4; i++) {
    final (x, y) = (from[i].x, from[i].y);
    final (u, v) = (to[i].x, to[i].y);
    a[2 * i].setAll(0, [x, y, 1, 0, 0, 0, -u * x, -u * y, u]);
    a[2 * i + 1].setAll(0, [0, 0, 0, x, y, 1, -v * x, -v * y, v]);
  }
  // eliminazione di Gauss con pivot parziale
  for (var c = 0; c < 8; c++) {
    var piv = c;
    for (var r = c + 1; r < 8; r++) {
      if (a[r][c].abs() > a[piv][c].abs()) piv = r;
    }
    final tmp = a[c];
    a[c] = a[piv];
    a[piv] = tmp;
    final p = a[c][c];
    if (p.abs() < 1e-12) throw const FormatException('Angoli non validi');
    for (var k = c; k < 9; k++) {
      a[c][k] /= p;
    }
    for (var r = 0; r < 8; r++) {
      if (r == c) continue;
      final f = a[r][c];
      if (f == 0) continue;
      for (var k = c; k < 9; k++) {
        a[r][k] -= f * a[c][k];
      }
    }
  }
  return [for (var r = 0; r < 8; r++) a[r][8]];
}

Raster rotateQuarter(Raster src, int quarterTurns) {
  final t = quarterTurns % 4;
  if (t == 0) return src;
  final out = t == 2 ? Raster(src.w, src.h) : Raster(src.h, src.w);
  for (var y = 0; y < src.h; y++) {
    for (var x = 0; x < src.w; x++) {
      final (nx, ny) = switch (t) {
        1 => (src.h - 1 - y, x),
        2 => (src.w - 1 - x, src.h - 1 - y),
        _ => (y, src.w - 1 - x),
      };
      final si = (y * src.w + x) * 3, oi = (ny * out.w + nx) * 3;
      out.rgb[oi] = src.rgb[si];
      out.rgb[oi + 1] = src.rgb[si + 1];
      out.rgb[oi + 2] = src.rgb[si + 2];
    }
  }
  return out;
}

// ============================================================ pulizia scan

/// Effetto scanner: stima lo sfondo (carta) per zone, divide per lo sfondo
/// così ombre e luce non uniforme spariscono, poi alza il contrasto.
/// Risultato in scala di grigi.
Raster cleanDocument(Raster src) {
  final w = src.w, h = src.h;
  final g = Uint8List(w * h);
  for (var i = 0, j = 0; i < g.length; i++, j += 3) {
    g[i] = (src.rgb[j] * 299 + src.rgb[j + 1] * 587 + src.rgb[j + 2] * 114) ~/ 1000;
  }

  // sfondo per blocchi: 90° percentile (ignora il testo, che è scuro)
  final b = math.max(16, math.max(w, h) ~/ 40);
  final bw = (w + b - 1) ~/ b, bh = (h + b - 1) ~/ b;
  var bg = Float64List(bw * bh);
  final hist = Int32List(256);
  for (var by = 0; by < bh; by++) {
    for (var bx = 0; bx < bw; bx++) {
      hist.fillRange(0, 256, 0);
      var n = 0;
      for (var y = by * b; y < math.min(h, (by + 1) * b); y += 2) {
        for (var x = bx * b; x < math.min(w, (bx + 1) * b); x += 2) {
          hist[g[y * w + x]]++;
          n++;
        }
      }
      final want = (n * 0.9).floor();
      var acc = 0, v = 255;
      for (var i = 0; i < 256; i++) {
        acc += hist[i];
        if (acc > want) {
          v = i;
          break;
        }
      }
      bg[by * bw + bx] = v.toDouble();
    }
  }
  // ammorbidisce la mappa dello sfondo
  for (var pass = 0; pass < 2; pass++) {
    final s = Float64List(bw * bh);
    for (var y = 0; y < bh; y++) {
      for (var x = 0; x < bw; x++) {
        var sum = 0.0, n = 0;
        for (var yy = math.max(0, y - 1); yy <= math.min(bh - 1, y + 1); yy++) {
          for (var xx = math.max(0, x - 1); xx <= math.min(bw - 1, x + 1); xx++) {
            sum += bg[yy * bw + xx];
            n++;
          }
        }
        s[y * bw + x] = sum / n;
      }
    }
    bg = s;
  }

  const black = 45.0, white = 225.0;
  final out = Raster(w, h);
  for (var y = 0; y < h; y++) {
    // interpolazione bilineare tra i centri dei blocchi
    final fy = ((y + 0.5) / b - 0.5).clamp(0.0, bh - 1.0).toDouble();
    final y0 = fy.floor(), y1 = math.min(y0 + 1, bh - 1);
    final ay = fy - y0;
    for (var x = 0; x < w; x++) {
      final fx = ((x + 0.5) / b - 0.5).clamp(0.0, bw - 1.0).toDouble();
      final x0 = fx.floor(), x1 = math.min(x0 + 1, bw - 1);
      final ax = fx - x0;
      final top = bg[y0 * bw + x0] + (bg[y0 * bw + x1] - bg[y0 * bw + x0]) * ax;
      final bot = bg[y1 * bw + x0] + (bg[y1 * bw + x1] - bg[y1 * bw + x0]) * ax;
      final paper = math.max(24.0, top + (bot - top) * ay);
      var v = g[y * w + x] * 255.0 / paper;
      v = ((v - black) * 255.0 / (white - black)).clamp(0.0, 255.0).toDouble();
      final i = (y * w + x) * 3;
      final iv = v.round();
      out.rgb[i] = iv;
      out.rgb[i + 1] = iv;
      out.rgb[i + 2] = iv;
    }
  }
  return out;
}
