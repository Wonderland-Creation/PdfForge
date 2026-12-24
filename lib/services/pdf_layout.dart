/// PDF → blocchi: ricostruisce paragrafi, titoli, elenchi, tabelle, colonne e
/// immagini dalla posizione reale di ogni scritta sulla pagina.
///
/// Dart puro (nessun import Flutter): gira in un isolate.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf_cos/pdf_cos.dart';
import 'package:pdf_document/pdf_document.dart';
import 'package:pdf_graphics/pdf_graphics.dart';

import 'doc_model.dart';

/// Pagine senza testo utilizzabile ma coperte da un'immagine: serve l'OCR.
List<int> scannedPages(PdfDocument doc) =>
    [for (var i = 0; i < doc.pageCount; i++) if (pdfPageLooksScanned(doc, i)) i];

/// Converte tutto il documento. Con [images] falso le figure vengono saltate
/// (esportazione in solo testo).
DocLayout pdfToLayout(PdfDocument doc, {bool images = true}) {
  final pages = [for (var i = 0; i < doc.pageCount; i++) _PageReader(doc, i, images).read()];
  final body = _bodySize(pages);
  final blocks = <DocBlock>[];
  double? left, right, top, bottom;
  double min(double? a, double b) => a == null ? b : math.min(a, b);
  for (final p in pages) {
    if (blocks.isNotEmpty) blocks.add(const DocBlock.pageBreak());
    blocks.addAll(_PageBuilder(p, body).build());
    if (p.lines.isEmpty) continue;
    left = min(left, p.lines.map((l) => l.x0).reduce(math.min));
    right = min(right, p.width - p.lines.map((l) => l.x1).reduce(math.max));
    top = min(top, p.lines.map((l) => l.top).reduce(math.min));
    bottom = min(bottom, p.height - p.lines.map((l) => l.bottom).reduce(math.max));
  }
  double margin(double? v) => (v ?? 56.7).clamp(28.0, 85.0);
  return DocLayout(
    blocks,
    pageWidth: pages.isEmpty ? 595.28 : pages.first.width,
    pageHeight: pages.isEmpty ? 841.89 : pages.first.height,
    marginLeft: margin(left),
    marginRight: margin(right),
    marginTop: margin(top),
    marginBottom: margin(bottom),
  );
}

double _bodySize(List<_Page> pages) {
  final weight = <double, int>{};
  for (final p in pages) {
    for (final l in p.lines) {
      for (final w in l.words) {
        weight.update(w.size, (v) => v + w.text.length, ifAbsent: () => w.text.length);
      }
    }
  }
  if (weight.isEmpty) return 11;
  return (weight.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
}

// ================================================================ lettura

/// Un tratto di testo con lo stesso stile. Le y crescono verso il basso.
class _Word {
  _Word(this.text, this.x0, this.x1, this.base, this.size, this.style);
  String text;
  final double x0;
  double x1;
  final double base, size;
  final DocRun style;
  double get top => base - size * .8;
  double get bottom => base + size * .22;
}

/// Tratti vicini sulla stessa riga: una "cella" potenziale.
class _Seg {
  _Seg(this.words);
  final List<_Word> words;
  double get x0 => words.first.x0;
  double get x1 => words.last.x1;
  double get mid => (x0 + x1) / 2;
  double get size => words.map((w) => w.size).reduce(math.max);
  String get text => words.map((w) => w.text).join().trim();
}

class _Line {
  _Line(this.segs);
  final List<_Seg> segs;
  Iterable<_Word> get words => segs.expand((s) => s.words);
  double get x0 => segs.first.x0;
  double get x1 => segs.last.x1;
  double get base => words.first.base;
  double get top => words.map((w) => w.top).reduce(math.min);
  double get bottom => words.map((w) => w.bottom).reduce(math.max);

  /// Corpo prevalente.
  double get size {
    final m = <double, int>{};
    for (final w in words) {
      m.update(w.size, (v) => v + w.text.length, ifAbsent: () => w.text.length);
    }
    return m.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  }

  bool get allBold => words.where((w) => w.text.trim().isNotEmpty).every((w) => w.style.bold);
  String get text => segs.map((s) => s.text).join(' ').trim();
}

class _Pic {
  _Pic(this.image, this.x0, this.y0, this.x1, this.y1);
  final DocImage image;
  final double x0, y0, x1, y1;
}

/// Segmento orizzontale o verticale disegnato sulla pagina.
class _Rule {
  _Rule(this.pos, this.a, this.b);
  final double pos, a, b;
}

class _Page {
  _Page(this.width, this.height, this.lines, this.pics, this.h, this.v);
  final double width, height;
  final List<_Line> lines;
  final List<_Pic> pics;
  final List<_Rule> h, v;
}

final _subset = RegExp(r'^[A-Z]{6}\+');
final _boldName = RegExp(r'bold|black|heavy|semibold|demi', caseSensitive: false);
final _italicName = RegExp(r'italic|oblique|corsivo', caseSensitive: false);

/// Nome del font del PDF → famiglia che Word conosce.
String? wordFont(String? pdfName) {
  if (pdfName == null) return null;
  final n = pdfName.replaceFirst(_subset, '');
  final l = n.toLowerCase();
  if (l.startsWith('helvetica') || l.startsWith('arial')) return 'Arial';
  if (l.startsWith('times')) return 'Times New Roman';
  if (l.startsWith('courier')) return 'Courier New';
  final family = n
      .split(RegExp(r'[-,]'))
      .first
      .replaceAll(RegExp(r'(PS)?MT$|PS$'), '')
      .replaceAll(RegExp(r'(Bold|Italic|Regular|Oblique)+$'), '')
      .replaceAllMapped(RegExp(r'([a-z])([A-Z])'), (m) => '${m[1]} ${m[2]}')
      .trim();
  // nomi generati (F1, CIDFont+F2, g_d0_f1): non dicono nulla
  if (family.length < 4 || RegExp(r'\d|_|\+').hasMatch(family)) return null;
  return family;
}

class _PageReader {
  _PageReader(this.doc, this.index, this.wantImages);
  final PdfDocument doc;
  final int index;
  final bool wantImages;

  late final PdfPage page = doc.page(index);
  late final PdfRect box = page.cropBox;
  late final int rot = ((page.rotation % 360) + 360) % 360;
  late final bool turned = rot == 90 || rot == 270;
  double get w => turned ? box.height : box.width;
  double get h => turned ? box.width : box.height;

  /// Coordinate PDF (y in su) → pagina come si vede (y in giù).
  (double, double) at(double x, double y) {
    final u = x - box.left, v = y - box.bottom;
    return switch (rot) {
      90 => (v, u),
      180 => (box.width - u, v),
      270 => (box.height - v, box.width - u),
      _ => (u, box.height - v),
    };
  }

  final _words = <_Word>[];
  final _pics = <_Pic>[];
  final _h = <_Rule>[], _v = <_Rule>[];

  _Page read() {
    final device = RecordingPdfDevice();
    PdfInterpreter(cos: doc.cos, device: device, resolveOverprint: false, collectCharOffsets: true)
        .drawPage(page);
    _walk(device.commands, 0, 0);
    // Una scansione con lo strato OCR: tengo il testo, non la foto della pagina.
    if (_words.isNotEmpty) {
      _pics.removeWhere((p) => (p.x1 - p.x0) * (p.y1 - p.y0) > .85 * w * h);
    }
    return _Page(w, h, _lines(), _pics, _h, _v);
  }

  void _walk(List<PdfRenderCommand> commands, double dx, double dy) {
    for (final c in commands) {
      switch (c) {
        case PdfDrawTextCommand(:final run):
          _text(run, dx, dy);
        case PdfDrawImageCommand(:final request):
          if (wantImages) _image(request, dx, dy);
        case PdfStrokePathCommand(:final path):
          _rules(path, dx, dy, false);
        case PdfFillPathCommand(:final path):
          _rules(path, dx, dy, true);
        case PdfDrawTiledCellCommand(:final cellCommands, :final originsX, :final originsY):
          for (var i = 0; i < originsX.length && i < 4000; i++) {
            _walk(cellCommands, dx + originsX[i], dy + originsY[i]);
          }
        default:
      }
    }
  }

  void _text(PdfTextRun r, double dx, double dy) {
    if (r.text.isEmpty) return;
    final m = r.transform;
    final (x0, y0) = at(m.transformX(0, 0) + dx, m.transformY(0, 0) + dy);
    final (x1, y1) = at(m.transformX(r.width, 0) + dx, m.transformY(r.width, 0) + dy);
    final (ux, uy) = at(m.transformX(0, 1) + dx, m.transformY(0, 1) + dy);
    final em = math.sqrt((ux - x0) * (ux - x0) + (uy - y0) * (uy - y0));
    if (em < 1 || !em.isFinite || !x0.isFinite || !x1.isFinite) return;
    // testo ruotato (filigrane, etichette verticali): resta leggibile come
    // tratto a sé, senza mescolarsi alle righe
    if ((y1 - y0).abs() > (x1 - x0).abs() * .2 && r.text.trim().length > 1) {
      _words.add(_Word(r.text.trim(), math.min(x0, x1), math.min(x0, x1) + em, y0,
          _half(em), DocRun('', size: _half(em))));
      return;
    }
    if (y0 < -em || y0 > h + em || x1 < 0 || x0 > w) return;
    final name = r.fontName ?? '';
    final c = r.color;
    int ch(double v) => (v.clamp(0, 1) * 255).round();
    var rgb = ch(c.red) << 16 | ch(c.green) << 8 | ch(c.blue);
    if (r.invisible || rgb == 0 || rgb == 0xFFFFFF) rgb = 0;
    final size = _half(em);
    _words.add(_Word(
      r.text.replaceAll('\u00AD', '').replaceAll('\x7F', '•'),
      math.min(x0, x1),
      math.max(x0, x1),
      y0,
      size,
      DocRun('',
          bold: _boldName.hasMatch(name),
          italic: _italicName.hasMatch(name),
          size: size,
          color: rgb == 0 ? null : rgb,
          font: r.invisible ? null : wordFont(r.fontName)),
    ));
  }

  static double _half(double v) => (v * 2).round() / 2;

  void _rules(PdfPath path, double dx, double dy, bool filled) {
    var minX = double.infinity, minY = double.infinity, maxX = -minX, maxY = -minY;
    (double, double)? cur, start;
    var curves = false, n = 0;
    final segs = <(double, double, double, double)>[];
    void grow((double, double) p) {
      minX = math.min(minX, p.$1);
      maxX = math.max(maxX, p.$1);
      minY = math.min(minY, p.$2);
      maxY = math.max(maxY, p.$2);
    }

    for (final s in path.segments) {
      if (++n > 2000) return;
      switch (s) {
        case PdfMoveTo(:final x, :final y):
          cur = start = at(x + dx, y + dy);
          grow(cur);
        case PdfLineTo(:final x, :final y):
          final p = at(x + dx, y + dy);
          if (cur != null) segs.add((cur.$1, cur.$2, p.$1, p.$2));
          cur = p;
          grow(p);
        case PdfCubicTo():
          curves = true;
        case PdfClosePath():
          if (cur != null && start != null) segs.add((cur.$1, cur.$2, start.$1, start.$2));
          cur = start;
      }
    }
    if (segs.isEmpty) return;
    if (filled) {
      // un rettangolo sottile riempito è una riga di tabella
      if (curves) return;
      final rw = maxX - minX, rh = maxY - minY;
      if (rh <= 2.5 && rw > 6) _h.add(_Rule((minY + maxY) / 2, minX, maxX));
      if (rw <= 2.5 && rh > 6) _v.add(_Rule((minX + maxX) / 2, minY, maxY));
      return;
    }
    for (final (ax, ay, bx, by) in segs) {
      if ((ay - by).abs() < .7 && (ax - bx).abs() > 6) {
        _h.add(_Rule((ay + by) / 2, math.min(ax, bx), math.max(ax, bx)));
      } else if ((ax - bx).abs() < .7 && (ay - by).abs() > 6) {
        _v.add(_Rule((ax + bx) / 2, math.min(ay, by), math.max(ay, by)));
      }
    }
  }

  void _image(PdfImageRequest r, double dx, double dy) {
    try {
      final m = r.transform;
      (double, double) p(double x, double y) => at(m.transformX(x, y) + dx, m.transformY(x, y) + dy);
      final o = p(0, 0), ex = p(1, 0), ey = p(0, 1), far = p(1, 1);
      final xs = [o.$1, ex.$1, ey.$1, far.$1], ys = [o.$2, ex.$2, ey.$2, far.$2];
      final x0 = xs.reduce(math.min), x1 = xs.reduce(math.max);
      final y0 = ys.reduce(math.min), y1 = ys.reduce(math.max);
      if (x1 - x0 < 10 || y1 - y0 < 10 || _pics.length >= 60) return;
      if (x1 <= 0 || y1 <= 0 || x0 >= w || y0 >= h) return;
      // la stessa figura ridisegnata nello stesso punto (sfondi, filigrane)
      if (_pics.any((q) =>
          (q.x0 - x0).abs() < 1 && (q.y0 - y0).abs() < 1 && (q.x1 - x1).abs() < 1 && (q.y1 - y1).abs() < 1)) {
        return;
      }
      final sideways = (ex.$1 - o.$1).abs() < (ex.$2 - o.$2).abs();
      final upright = !sideways && ex.$1 > o.$1 && ey.$2 < o.$2;
      final cos = doc.cos, dict = r.stream.dictionary;
      Uint8List? bytes;
      var ext = 'jpg';
      final jpeg = _lastFilterIsJpeg(cos, dict)
          ? cos.decodeStreamData(r.stream, stopBeforeFilter: 'DCTDecode')
          : null;
      if (jpeg != null && upright && _plainColors(cos, dict) && jpeg.length > 3 && jpeg[0] == 0xFF && jpeg[1] == 0xD8) {
        bytes = Uint8List.fromList(jpeg);
      }
      if (bytes == null) {
        var im = _pixels(cos, r, jpeg);
        if (im == null) return;
        if (!upright) {
          // riporta la figura al verso in cui si vede sulla pagina
          if (sideways) {
            im = img.copyRotate(im, angle: ex.$2 > o.$2 ? 90 : -90);
            if ((ex.$2 > o.$2) == (ey.$1 < o.$1)) im = img.flipVertical(im);
          } else {
            if (ex.$1 < o.$1) im = img.flipHorizontal(im);
            if (ey.$2 > o.$2) im = img.flipVertical(im);
          }
        }
        const maxSide = 2000;
        if (im.width > maxSide || im.height > maxSide) {
          im = im.width >= im.height
              ? img.copyResize(im, width: maxSide, interpolation: img.Interpolation.average)
              : img.copyResize(im, height: maxSide, interpolation: img.Interpolation.average);
        }
        final flat = !im.hasAlpha;
        ext = flat && im.width * im.height > 250000 ? 'jpg' : 'png';
        bytes = ext == 'jpg' ? img.encodeJpg(im, quality: 88) : img.encodePng(im);
      }
      _pics.add(_Pic(DocImage(bytes, ext, x1 - x0, y1 - y0), x0, y0, x1, y1));
    } catch (_) {
      // una figura illeggibile non deve fermare la conversione
    }
  }

  bool _lastFilterIsJpeg(CosDocument cos, CosDictionary d) {
    var f = cos.resolve(d['Filter']);
    if (f is CosArray && f.length > 0) f = cos.resolve(f[f.length - 1]);
    return f is CosName && (f.value == 'DCTDecode' || f.value == 'DCT');
  }

  /// JPEG incorporabile così com'è: RGB o grigio, senza maschere né inversioni.
  bool _plainColors(CosDocument cos, CosDictionary d) {
    if (d['SMask'] != null || d['Mask'] != null || d['Decode'] != null || d['ImageMask'] != null) {
      return false;
    }
    final cs = cos.resolve(d['ColorSpace']);
    if (cs is CosArray && cs.length > 1) {
      final name = cos.resolve(cs[0]);
      if (name is! CosName || name.value != 'ICCBased') return false;
      final icc = cos.resolve(cs[1]);
      final n = icc is CosStream ? cos.resolve(icc.dictionary['N']) : null;
      return n is CosInteger && n.value != 4;
    }
    return cs is CosName && (cs.value == 'DeviceRGB' || cs.value == 'DeviceGray');
  }

  img.Image? _pixels(CosDocument cos, PdfImageRequest r, Uint8List? jpeg) {
    final px = decodePdfImage(cos, r.stream);
    Uint8List rgba;
    int width, height;
    if (px != null) {
      rgba = Uint8List.fromList(px.rgba);
      width = px.width;
      height = px.height;
      for (var i = 0; i < rgba.length; i += 4) {
        final a = rgba[i + 3];
        if (a == 255 || a == 0) continue;
        // da premoltiplicato a normale
        for (var k = 0; k < 3; k++) {
          rgba[i + k] = math.min(255, rgba[i + k] * 255 ~/ a);
        }
      }
    } else {
      final base = jpeg == null ? null : img.decodeJpg(jpeg);
      if (base == null) return null;
      rgba = base.convert(numChannels: 4, alpha: 255).toUint8List();
      width = base.width;
      height = base.height;
      final mask = pdfImageSoftMask(cos, r.stream.dictionary);
      if (mask != null) (rgba, width, height) = pdfApplyImageAlpha(rgba, width, height, mask);
    }
    if (width < 2 || height < 2) return null;
    if (r.isStencil) {
      final c = r.stencilColor;
      for (var i = 0; i < rgba.length; i += 4) {
        rgba[i] = (c.red * 255).round();
        rgba[i + 1] = (c.green * 255).round();
        rgba[i + 2] = (c.blue * 255).round();
      }
    }
    var alpha = false;
    for (var i = 3; i < rgba.length && !alpha; i += 4) {
      alpha = rgba[i] != 255;
    }
    final im = img.Image.fromBytes(
        width: width, height: height, bytes: rgba.buffer, bytesOffset: rgba.offsetInBytes, numChannels: 4);
    return alpha ? im : im.convert(numChannels: 3);
  }

  // ------------------------------------------------------------- righe

  List<_Line> _lines() {
    final ws = _words.where((w) => w.text.isNotEmpty).toList()
      ..sort((a, b) => a.base != b.base ? a.base.compareTo(b.base) : a.x0.compareTo(b.x0));
    final rows = <List<_Word>>[];
    for (final w in ws) {
      if (w.text.trim().isEmpty && rows.isEmpty) continue;
      List<_Word>? row;
      for (final r in rows.reversed.take(6)) {
        final ref = r.reduce((a, b) => a.size >= b.size ? a : b);
        final tol = math.max(ref.size, w.size) * .38;
        if ((ref.base - w.base).abs() <= tol) {
          row = r;
          break;
        }
      }
      row == null ? rows.add([w]) : row.add(w);
    }
    final out = <_Line>[];
    for (final r in rows) {
      r.sort((a, b) => a.x0.compareTo(b.x0));
      final segs = <_Seg>[];
      _Word? prev;
      for (final w in r) {
        final gap = prev == null ? double.infinity : w.x0 - prev.x1;
        final em = prev == null ? w.size : math.max(prev.size, w.size);
        // lo stesso testo disegnato due volte (finto grassetto)
        if (prev != null && prev.text == w.text && (w.x0 - prev.x0).abs() < em * .12) continue;
        if (w.text.trim().isEmpty) {
          if (prev != null && gap < em) {
            if (!prev.text.endsWith(' ')) prev.text += ' ';
            prev.x1 = math.max(prev.x1, w.x1);
          }
          continue;
        }
        if (prev == null || gap > em * 1.35) {
          segs.add(_Seg([w]));
        } else {
          if (gap > em * .16 && !prev.text.endsWith(' ') && !w.text.startsWith(' ')) prev.text += ' ';
          segs.last.words.add(w);
        }
        prev = w;
      }
      if (segs.isNotEmpty) out.add(_Line(segs));
    }
    out.sort((a, b) => a.base.compareTo(b.base));
    return out;
  }
}

// ================================================================ costruzione

/// Segno d'elenco: pallini, «1.», «2)», «3.1», «3.1.2.», «a)», «IV.».
final listMarker = RegExp(
    r'^\s*([•◦▪▫■□●○‣⁃·∙\uF0B7\uF0A7\uF0D8]|[\-–—*](?=\s)|\(?(?:\d{1,3}(?:\.\d{1,3}){0,4}|[a-zA-Z]|[ivxIVX]{2,5})[.)](?=\s|$)|\d{1,3}(?:\.\d{1,3}){1,4}(?=\s))\s*');
final _glyphBullet = RegExp('[\uF0B7\uF0A7\uF0D8]');

class _PageBuilder {
  _PageBuilder(this.page, this.body);
  final _Page page;
  final double body;

  List<DocBlock> build() {
    final items = <(double, List<DocBlock>)>[];
    final free = [...page.lines];

    for (final t in _ruledTables(free)) {
      items.add((t.$1, [t.$2]));
    }
    for (final t in _alignedTables(free)) {
      items.add((t.$1, [t.$2]));
    }
    for (final p in page.pics) {
      final mid = (p.x0 + p.x1) / 2, off = (mid - page.width / 2).abs();
      items.add((
        p.y0,
        [
          DocBlock(DocBlockKind.image,
              image: p.image,
              align: off < page.width * .06
                  ? DocAlign.center
                  : p.x0 > page.width * .55
                      ? DocAlign.right
                      : DocAlign.left)
        ]
      ));
    }
    items.sort((a, b) => a.$1.compareTo(b.$1));

    // Il testo scorre fra una tabella (o figura) e l'altra.
    final out = <DocBlock>[];
    var from = double.negativeInfinity;
    void text(double to) {
      final part = free.where((l) => l.base > from && l.base <= to).toList();
      final flows = _columns(part);
      for (final flow in flows) {
        out.addAll(_paragraphs(flow, narrow: flows.length > 1));
      }
      from = to;
    }

    for (final (y, b) in items) {
      text(y);
      out.addAll(b);
    }
    text(double.infinity);
    return out;
  }

  // ------------------------------------------------- tabelle con le righe

  List<(double, DocBlock)> _ruledTables(List<_Line> free) {
    final out = <(double, DocBlock)>[];
    if (page.h.length < 2 || page.v.length < 2) return out;
    final hs = _mergeRules(page.h), vs = _mergeRules(page.v);
    final used = <_Rule>{};
    for (final seed in hs) {
      if (used.contains(seed)) continue;
      // gruppo di righe che si toccano
      final gh = {seed}, gv = <_Rule>{};
      for (var grown = true; grown;) {
        grown = false;
        for (final v in vs) {
          if (!gv.contains(v) && gh.any((h) => _touch(h, v))) grown = gv.add(v);
        }
        for (final h in hs) {
          if (!gh.contains(h) && gv.any((v) => _touch(h, v))) grown = gh.add(h);
        }
      }
      used.addAll(gh);
      final ys = _levels(gh.map((r) => r.pos)), xs = _levels(gv.map((r) => r.pos));
      if (ys.length < 2 || xs.length < 2 || (ys.length - 1) * (xs.length - 1) < 2) continue;
      if (xs.length > 40 || ys.length > 300) continue;
      final table = _grid(xs, ys, gh, gv, free);
      if (table != null) out.add((ys.first, table));
    }
    return out;
  }

  static bool _touch(_Rule h, _Rule v) =>
      v.pos >= h.a - 2.5 && v.pos <= h.b + 2.5 && h.pos >= v.a - 2.5 && h.pos <= v.b + 2.5;

  static List<_Rule> _mergeRules(List<_Rule> rules) {
    final s = [...rules]..sort((a, b) => (a.pos - b.pos).abs() > 1.2 ? a.pos.compareTo(b.pos) : a.a.compareTo(b.a));
    final out = <_Rule>[];
    for (final r in s) {
      final p = out.isEmpty ? null : out.last;
      if (p != null && (p.pos - r.pos).abs() <= 1.2 && r.a <= p.b + 2) {
        out[out.length - 1] = _Rule(p.pos, math.min(p.a, r.a), math.max(p.b, r.b));
      } else {
        out.add(r);
      }
    }
    return out;
  }

  static List<double> _levels(Iterable<double> v) {
    final s = v.toList()..sort();
    final out = <double>[];
    for (final x in s) {
      if (out.isEmpty || x - out.last > 3) out.add(x);
    }
    return out;
  }

  DocBlock? _grid(List<double> xs, List<double> ys, Set<_Rule> gh, Set<_Rule> gv, List<_Line> free) {
    final cols = xs.length - 1, rows = ys.length - 1;
    bool wall(double x, double y0, double y1) {
      final m = (y0 + y1) / 2;
      return gv.any((r) => (r.pos - x).abs() <= 3 && r.a <= m && r.b >= m);
    }

    bool floor(double y, double x0, double x1) {
      final m = (x0 + x1) / 2;
      return gh.any((r) => (r.pos - y).abs() <= 3 && r.a <= m && r.b >= m);
    }

    // parole → celle
    final cell = <(int, int), List<_Word>>{};
    final taken = <_Line>[];
    for (final l in free) {
      if (l.base < ys.first - 1 || l.base > ys.last + 2) continue;
      final inside = l.words.where((w) {
        final m = (w.x0 + w.x1) / 2;
        return m > xs.first - 2 && m < xs.last + 2;
      }).toList();
      if (inside.isEmpty) continue;
      if (inside.length != l.words.length) return null; // riquadro attorno a parte del testo
      final cy = l.base - l.size * .3;
      final r = ys.lastIndexWhere((y) => y <= cy + 1).clamp(0, rows - 1);
      for (final w in inside) {
        final m = math.min((w.x0 + w.x1) / 2, w.x0 + 12);
        final c = xs.lastIndexWhere((x) => x <= m + 1).clamp(0, cols - 1);
        cell.putIfAbsent((r, c), () => []).add(w);
      }
      taken.add(l);
    }
    if (cell.isEmpty) return null;

    final table = <List<DocCell>>[];
    for (var r = 0; r < rows; r++) {
      final row = <DocCell>[];
      for (var c = 0; c < cols;) {
        var span = 1;
        while (c + span < cols && !wall(xs[c + span], ys[r], ys[r + 1])) {
          span++;
        }
        final ws = [for (var k = c; k < c + span; k++) ...?cell[(r, k)]];
        final open = r > 0 && ws.isEmpty && !floor(ys[r], xs[c], xs[c + span]);
        row.add(DocCell(_cellBlocks(ws), span: span, continued: open));
        c += span;
      }
      table.add(row);
    }
    // una cornice con dentro del testo normale non è una tabella
    if (table.length == 1 && table.first.length == 1) return null;
    free.removeWhere(taken.contains);
    return DocBlock(DocBlockKind.table,
        cells: table, widths: [for (var i = 0; i < cols; i++) xs[i + 1] - xs[i]]);
  }

  List<DocBlock> _cellBlocks(List<_Word> ws) {
    if (ws.isEmpty) return const [];
    final lines = <List<_Word>>[];
    for (final w in [...ws]..sort((a, b) => a.base.compareTo(b.base))) {
      if (lines.isNotEmpty && (lines.last.first.base - w.base).abs() < w.size * .4) {
        lines.last.add(w);
      } else {
        lines.add([w]);
      }
    }
    final ls = [for (final l in lines) _Line([_Seg(l..sort((a, b) => a.x0.compareTo(b.x0)))])];
    return _paragraphs(ls, inCell: true);
  }

  // ------------------------------------------- tabelle senza righe disegnate

  List<(double, DocBlock)> _alignedTables(List<_Line> free) {
    final out = <(double, DocBlock)>[];
    for (var i = 0; i < free.length;) {
      final n = _tableRun(free, i);
      if (n <= 0) {
        i += n == 0 ? 1 : -n; // negativo: colonne di testo, da saltare tutte
        continue;
      }
      final part = free.sublist(i, i + n);
      out.add((part.first.base - .01, _tableFrom(part)));
      free.removeRange(i, i + n);
    }
    return out;
  }

  /// Quante righe consecutive da [i] formano una tabella. 0 = nessuna;
  /// negativo = sono colonne di testo affiancate.
  int _tableRun(List<_Line> l, int i) {
    if (!_tabular(l[i])) return 0;
    var n = 1;
    while (i + n < l.length) {
      final a = l[i + n - 1], b = l[i + n];
      if (b.base - a.base > math.max(a.size, b.size) * 3.2) break;
      if (_tabular(b) && _aligned(l.sublist(i, i + n), b)) {
        n++;
        continue;
      }
      // continuazione di una cella su più righe
      if (b.segs.length < l[i].segs.length &&
          b.base - a.base < a.size * 1.45 &&
          i + n + 1 < l.length &&
          b.segs.every((s) => l[i].segs.skip(1).any((t) => (t.x0 - s.x0).abs() < 4)) &&
          _tabular(l[i + n + 1])) {
        n++;
        continue;
      }
      break;
    }
    final rows = l.sublist(i, i + n).where(_tabular).toList();
    final cols = rows.map((r) => r.segs.length).reduce(math.max);
    if (rows.length < 2 || (cols == 2 && rows.length < 3)) return 0;
    if (_looksLikeColumns(rows)) return -n;
    return n;
  }

  bool _tabular(_Line l) {
    if (l.segs.length < 2) return false;
    // «1.   Oggetto»: è un elenco, non una tabella a due colonne
    if (l.segs.length == 2 && listMarker.stringMatch('${l.segs.first.text} ')?.trim() == l.segs.first.text) {
      return false;
    }
    return true;
  }

  /// Almeno due colonne della riga cadono sulle colonne già viste.
  bool _aligned(List<_Line> seen, _Line b) {
    final refs = seen.where(_tabular).expand((l) => l.segs).toList();
    var hit = 0;
    for (final s in b.segs) {
      if (refs.any((t) =>
          (t.x0 - s.x0).abs() < 4 || (t.x1 - s.x1).abs() < 4 || (t.mid - s.mid).abs() < 4)) {
        hit++;
      }
    }
    return hit >= 2;
  }

  /// Due colonne di giornale: righe piene di testo, non celle.
  bool _looksLikeColumns(List<_Line> rows) {
    if (rows.length < 5 || rows.any((r) => r.segs.length > 3)) return false;
    final long = rows.expand((r) => r.segs).where((s) => s.text.length >= 24).length;
    return long >= rows.expand((r) => r.segs).length * .6;
  }

  DocBlock _tableFrom(List<_Line> part) {
    // colonne = gruppi di celle che si sovrappongono in orizzontale
    final cols = <(double, double)>[];
    final segs = part.where(_tabular).expand((l) => l.segs).toList()
      ..sort((a, b) => a.x0.compareTo(b.x0));
    for (final s in segs) {
      final k = cols.indexWhere((c) => s.x0 < c.$2 - 1 && s.x1 > c.$1 + 1);
      if (k < 0) {
        cols.add((s.x0, s.x1));
      } else {
        cols[k] = (math.min(cols[k].$1, s.x0), math.max(cols[k].$2, s.x1));
      }
    }
    cols.sort((a, b) => a.$1.compareTo(b.$1));
    int col(_Seg s) {
      var best = 0;
      var d = double.infinity;
      for (var i = 0; i < cols.length; i++) {
        final o = math.min(s.x1, cols[i].$2) - math.max(s.x0, cols[i].$1);
        final v = o > 0 ? -o : math.min((s.x0 - cols[i].$2).abs(), (s.x1 - cols[i].$1).abs());
        if (v < d) {
          d = v;
          best = i;
        }
      }
      return best;
    }

    final rows = <List<List<_Word>>>[];
    for (final l in part) {
      final row = _tabular(l) || rows.isEmpty ? List.generate(cols.length, (_) => <_Word>[]) : rows.last;
      if (!identical(row, rows.isEmpty ? null : rows.last)) rows.add(row);
      for (final s in l.segs) {
        row[col(s)].addAll(s.words);
      }
    }
    final edges = [for (var i = 0; i < cols.length; i++) i == 0 ? cols[0].$1 : (cols[i - 1].$2 + cols[i].$1) / 2, cols.last.$2];
    return DocBlock(
      DocBlockKind.table,
      borders: false,
      cells: [for (final r in rows) [for (final c in r) DocCell(_cellBlocks(c))]],
      widths: [for (var i = 0; i < cols.length; i++) math.max(12, edges[i + 1] - edges[i])],
    );
  }

  // ------------------------------------------------------- colonne di testo

  /// Divide le righe in flussi da leggere uno dopo l'altro.
  List<List<_Line>> _columns(List<_Line> lines) {
    if (lines.length < 6) return [lines];
    final x0 = lines.map((l) => l.x0).reduce(math.min), x1 = lines.map((l) => l.x1).reduce(math.max);
    // corridoio verticale senza testo, nella parte centrale
    double? gutter;
    var best = 0.0;
    for (var x = x0 + (x1 - x0) * .25; x < x0 + (x1 - x0) * .75; x += 2) {
      final both = lines.where((l) => l.segs.any((s) => s.x1 < x) && l.segs.any((s) => s.x0 > x)).length;
      final cross = lines.where((l) => l.segs.any((s) => s.x0 < x && s.x1 > x)).length;
      final leftN = lines.where((l) => l.segs.any((s) => s.x1 < x)).length;
      final rightN = lines.where((l) => l.segs.any((s) => s.x0 > x)).length;
      if (both < 4 || leftN < 5 || rightN < 5 || cross > lines.length * .35) continue;
      final score = both - cross * 1.5;
      if (score > best) {
        best = score;
        gutter = x;
      }
    }
    if (gutter == null) return [lines];
    final g = gutter;
    final out = <List<_Line>>[];
    var left = <_Line>[], right = <_Line>[], whole = <_Line>[];
    void flushCols() {
      if (left.isNotEmpty) out.add(left);
      if (right.isNotEmpty) out.add(right);
      left = [];
      right = [];
    }

    for (final l in lines) {
      if (l.segs.any((s) => s.x0 < g && s.x1 > g)) {
        flushCols();
        whole.add(l);
        continue;
      }
      if (whole.isNotEmpty) out.add(whole);
      whole = [];
      final a = l.segs.where((s) => s.x1 <= g).toList(), b = l.segs.where((s) => s.x0 >= g).toList();
      if (a.isNotEmpty) left.add(_Line(a));
      if (b.isNotEmpty) right.add(_Line(b));
    }
    flushCols();
    if (whole.isNotEmpty) out.add(whole);
    return out;
  }

  // -------------------------------------------------------------- paragrafi

  List<DocBlock> _paragraphs(List<_Line> lines, {bool inCell = false, bool narrow = false}) {
    if (lines.isEmpty) return const [];
    final left = lines.map((l) => l.x0).reduce(math.min);
    var right = lines.map((l) => l.x1).reduce(math.max);
    if (!inCell && !narrow) {
      // Poche righe corte: il margine destro vero è più in là del testo.
      final full = lines.where((l) => right - l.x1 < (right - left) * .06).length;
      if (full < 3) right = math.max(right, page.width - math.min(left, 85));
    }
    final groups = <List<_Line>>[];
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      if (groups.isEmpty || _breaks(groups.last, l, left, right)) {
        groups.add([l]);
      } else {
        groups.last.add(l);
      }
    }
    return [for (final g in groups) _block(g, left, right, inCell)];
  }

  bool _breaks(List<_Line> group, _Line b, double left, double right) {
    final a = group.last, first = group.first;
    if (listMarker.hasMatch('${b.text} ')) return true;
    if ((a.size - b.size).abs() > .8 || a.allBold != b.allBold) return true;
    final step = b.base - a.base;
    if (step > a.size * 1.75) return true;
    if (group.length > 1 && step > (a.base - group[group.length - 2].base) * 1.3) return true;
    // la prima parola della riga dopo ci sarebbe stata: chi ha scritto è andato a capo
    final word = b.text.split(' ').first.length * b.size * .5;
    final centered = _centered(a, left, right) && _centered(b, left, right);
    if (!centered && right - a.x1 > word + a.size * 1.2) return true;
    final marker = listMarker.hasMatch('${first.text} ');
    if (!marker && !centered && b.x0 - a.x0 > a.size * .9 && a.x0 - left < 2) return true; // capoverso
    return false;
  }

  static bool _centered(_Line l, double left, double right) {
    final w = right - left;
    return w > 0 &&
        l.x0 - left > w * .06 &&
        ((l.x0 - left) - (right - l.x1)).abs() < math.max(4, w * .03);
  }

  DocBlock _block(List<_Line> g, double left, double right, bool inCell) {
    final runs = <DocRun>[];
    void add(String t, DocRun s) {
      if (t.isEmpty) return;
      if (runs.isNotEmpty && runs.last.sameStyle(s)) {
        runs[runs.length - 1] = s.withText(runs.last.text + t);
      } else {
        runs.add(s.withText(t));
      }
    }

    for (var i = 0; i < g.length; i++) {
      final ws = g[i].segs;
      for (var k = 0; k < ws.length; k++) {
        if (k > 0) add('\t', ws[k].words.first.style);
        for (final w in ws[k].words) {
          add(w.text, w.style);
        }
      }
      if (i + 1 < g.length && runs.isNotEmpty) {
        final t = runs.last.text.trimRight(), next = g[i + 1].text;
        final cut = RegExp(r'([A-Za-zÀ-ÿ]+)-$').firstMatch(t);
        if (cut != null && cut[1]!.length > 2 && next.isNotEmpty && RegExp(r'^[a-zà-ÿ]').hasMatch(next)) {
          // parola sillabata a fine riga («e-» di «e-mail» invece resta)
          runs[runs.length - 1] = runs.last.withText(t.substring(0, t.length - 1));
        } else if (t.endsWith('-') && !t.endsWith(' -')) {
          runs[runs.length - 1] = runs.last.withText(t);
        } else {
          runs[runs.length - 1] = runs.last.withText('$t ');
        }
      }
    }
    if (runs.isNotEmpty) runs[runs.length - 1] = runs.last.withText(runs.last.text.trimRight());
    final text = runs.map((r) => r.text).join();
    final first = g.first, size = first.size;

    final short = g.length <= 3 && text.length <= 140;
    final bold = g.every((l) => l.allBold);
    DocBlockKind? head;
    if (!inCell && short && text.trim().length > 1) {
      if (size >= body * 1.45) {
        head = DocBlockKind.heading1;
      } else if (size >= body * 1.2) {
        head = DocBlockKind.heading2;
      } else if (bold && g.length == 1 && text.length <= 90 && !RegExp(r'[,;]$').hasMatch(text)) {
        head = DocBlockKind.heading3;
      }
    }

    final m = head == null ? listMarker.firstMatch('$text ') : null;
    if (m != null) {
      final mark = m[1]!.replaceAll(_glyphBullet, '•');
      final rest = _dropPrefix(runs, math.min(m.end, text.length));
      if (rest.any((r) => r.text.trim().isNotEmpty)) {
        final level = inCell ? 0 : ((first.x0 - left) / 18).round().clamp(0, 4);
        return DocBlock(DocBlockKind.listItem, runs: rest, marker: mark, level: level);
      }
    }
    var align = DocAlign.left;
    if (g.every((l) => _centered(l, left, right)) ||
        (g.length == 1 && !inCell && _centered(first, page.width * .1, page.width * .9))) {
      align = DocAlign.center;
    } else if (!inCell && first.x0 - left > (right - left) * .45 && right - g.last.x1 < 4) {
      align = DocAlign.right;
    }
    return DocBlock(head ?? DocBlockKind.paragraph, runs: runs, align: align);
  }

  static List<DocRun> _dropPrefix(List<DocRun> runs, int n) {
    final out = <DocRun>[];
    var skip = n;
    for (final r in runs) {
      if (skip >= r.text.length) {
        skip -= r.text.length;
        continue;
      }
      out.add(r.withText(r.text.substring(skip)));
      skip = 0;
    }
    if (out.isNotEmpty) out[0] = out.first.withText(out.first.text.trimLeft());
    return out;
  }
}
