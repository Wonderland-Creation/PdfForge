/// Lettura e scrittura di file Word (.docx). Dart puro: gira in un isolate.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:xml/xml.dart';

import 'doc_model.dart';

// ================================================================= lettura

DocLayout parseDocx(Uint8List bytes) => _DocxReader(bytes).read();

String? _attr(XmlElement? e, String local) {
  if (e == null) return null;
  for (final a in e.attributes) {
    if (a.name.local == local) return a.value;
  }
  return null;
}

XmlElement? _child(XmlElement? e, String local) {
  if (e == null) return null;
  for (final c in e.childElements) {
    if (c.name.local == local) return c;
  }
  return null;
}

Iterable<XmlElement> _children(XmlElement e, String local) =>
    e.childElements.where((c) => c.name.local == local);

Iterable<XmlElement> _desc(XmlElement e, String local) =>
    e.descendantElements.where((d) => d.name.local == local);

/// Numero o pallino scritto come testo in testa al paragrafo.
final _typedMarker = RegExp(r'^\s*([•◦▪–\-]|\(?(?:\d{1,3}|[a-zA-Z]|[ivxIVX]{1,5})[.)])\t');

/// Proprietà che un run o uno stile può impostare; null = non detto.
class _Props {
  bool? bold, italic, underline, strike, hidden;
  double? size;
  int? color;

  void apply(XmlElement? rPr) {
    if (rPr == null) return;
    bool? onOff(String n) {
      final e = _child(rPr, n);
      if (e == null) return null;
      final v = _attr(e, 'val');
      return v == null || !(v == '0' || v == 'false' || v == 'off' || v == 'none');
    }

    bold = onOff('b') ?? bold;
    italic = onOff('i') ?? italic;
    underline = onOff('u') ?? underline;
    strike = onOff('strike') ?? strike;
    hidden = onOff('vanish') ?? hidden;
    final sz = double.tryParse(_attr(_child(rPr, 'sz'), 'val') ?? '');
    if (sz != null && sz > 0) size = sz / 2;
    final c = _attr(_child(rPr, 'color'), 'val');
    if (c != null) color = c == 'auto' ? 0 : int.tryParse(c, radix: 16) ?? color;
  }

  DocRun run(String text) => DocRun(text,
      bold: bold ?? false,
      italic: italic ?? false,
      underline: underline ?? false,
      strike: strike ?? false,
      size: size,
      color: color == null || color == 0 || color == 0xFFFFFF ? null : color);
}

class _Level {
  _Level(this.format, this.text, this.start);
  final String format, text;
  final int start;
}

class _DocxReader {
  _DocxReader(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('Non è un file Word (.docx) valido');
    }
    for (final f in archive.files) {
      if (f.isFile) _files[f.name.replaceAll('\\', '/')] = f;
    }
  }

  final _files = <String, ArchiveFile>{};
  final _styles = <String, XmlElement>{};
  String? _defaultStyle;
  XmlElement? _docDefaults;
  final _nums = <String, Map<int, _Level>>{};
  final _abstractOf = <String, String>{};
  final _counters = <String, List<int>>{};
  var _rels = <String, String>{};

  Uint8List? _bytes(String name) {
    final f = _files[name];
    return f == null ? null : Uint8List.fromList(List<int>.from(f.content as List));
  }

  XmlElement? _xml(String name) {
    final b = _bytes(name);
    return b == null ? null : XmlDocument.parse(utf8.decode(b, allowMalformed: true)).rootElement;
  }

  Map<String, String> _relsOf(String part) {
    final i = part.lastIndexOf('/');
    final dir = i < 0 ? '' : part.substring(0, i + 1);
    final root = _xml('${dir}_rels/${part.substring(i + 1)}.rels');
    if (root == null) return {};
    return {
      for (final r in _children(root, 'Relationship'))
        if (_attr(r, 'TargetMode') != 'External' && _attr(r, 'Id') != null)
          _attr(r, 'Id')!: _join(dir, _attr(r, 'Target') ?? ''),
    };
  }

  static String _join(String dir, String target) {
    if (target.startsWith('/')) return target.substring(1);
    final parts = [...dir.split('/').where((p) => p.isNotEmpty)];
    for (final p in target.split('/')) {
      if (p == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else if (p != '.') {
        parts.add(p);
      }
    }
    return parts.join('/');
  }

  DocLayout read() {
    const main = 'word/document.xml';
    final root = _xml(main);
    if (root == null) throw const FormatException('Non è un file Word (.docx) valido');
    _loadStyles();
    _loadNumbering();
    _rels = _relsOf(main);
    final body = _desc(root, 'body').firstOrNull;
    if (body == null) return const DocLayout([]);

    final sect = _children(body, 'sectPr').lastOrNull ?? _desc(body, 'sectPr').lastOrNull;
    final size = _child(sect, 'pgSz'), mar = _child(sect, 'pgMar');
    double tw(XmlElement? e, String a, double d) => (double.tryParse(_attr(e, a) ?? '') ?? d * 20).abs() / 20;
    final w = tw(size, 'w', 595.28), h = tw(size, 'h', 841.89);
    final left = tw(mar, 'left', 56.7), right = tw(mar, 'right', 56.7);
    _contentWidth = math.max(100, w - left - right);

    final blocks = _blocks(body);
    final headers = <String, List<DocBlock>>{};
    if (sect != null) {
      for (final kind in ['header', 'footer']) {
        final ref = _children(sect, '${kind}Reference')
            .where((r) => (_attr(r, 'type') ?? 'default') == 'default')
            .firstOrNull;
        final part = ref == null ? null : _rels[_attr(ref, 'id')];
        final x = part == null ? null : _xml(part);
        if (x == null) continue;
        final keep = _rels;
        _rels = _relsOf(part!);
        headers[kind] = _blocks(x).where((b) => !b.isEmpty && b.kind != DocBlockKind.pageBreak).toList();
        _rels = keep;
      }
    }
    return DocLayout(
      blocks,
      pageWidth: w.clamp(100, 3000),
      pageHeight: h.clamp(100, 3000),
      marginLeft: left.clamp(0, w * .4),
      marginRight: right.clamp(0, w * .4),
      marginTop: tw(mar, 'top', 56.7).clamp(0, h * .35),
      marginBottom: tw(mar, 'bottom', 56.7).clamp(0, h * .35),
      header: headers['header'] ?? const [],
      footer: headers['footer'] ?? const [],
    );
  }

  double _contentWidth = 480;

  // --------------------------------------------------------- stili ed elenchi

  void _loadStyles() {
    final root = _xml('word/styles.xml');
    if (root == null) return;
    _docDefaults = _desc(root, 'rPrDefault').firstOrNull;
    for (final s in _children(root, 'style')) {
      final id = _attr(s, 'styleId');
      if (id == null) continue;
      _styles[id] = s;
      if (_attr(s, 'type') == 'paragraph' && _attr(s, 'default') == '1') _defaultStyle = id;
    }
  }

  /// Lo stile e i suoi antenati, dal più generale al più specifico.
  List<XmlElement> _chain(String? id) {
    final out = <XmlElement>[];
    final seen = <String>{};
    for (var s = id; s != null && seen.add(s);) {
      final e = _styles[s];
      if (e == null) break;
      out.insert(0, e);
      s = _attr(_child(e, 'basedOn'), 'val');
    }
    return out;
  }

  void _loadNumbering() {
    final root = _xml('word/numbering.xml');
    if (root == null) return;
    final abstract = <String, Map<int, _Level>>{};
    _Level level(XmlElement l) => _Level(
          _attr(_child(l, 'numFmt'), 'val') ?? 'decimal',
          _attr(_child(l, 'lvlText'), 'val') ?? '',
          int.tryParse(_attr(_child(l, 'start'), 'val') ?? '') ?? 1,
        );
    for (final a in _children(root, 'abstractNum')) {
      abstract[_attr(a, 'abstractNumId') ?? ''] = {
        for (final l in _children(a, 'lvl')) int.tryParse(_attr(l, 'ilvl') ?? '') ?? 0: level(l),
      };
    }
    for (final n in _children(root, 'num')) {
      final id = _attr(n, 'numId') ?? '';
      final ab = _attr(_child(n, 'abstractNumId'), 'val') ?? '';
      final levels = {...?abstract[ab]};
      var own = false;
      for (final o in _children(n, 'lvlOverride')) {
        final i = int.tryParse(_attr(o, 'ilvl') ?? '') ?? 0;
        final l = _child(o, 'lvl');
        if (l != null) levels[i] = level(l);
        final st = int.tryParse(_attr(_child(o, 'startOverride'), 'val') ?? '');
        final base = levels[i];
        if (st != null && base != null) {
          levels[i] = _Level(base.format, base.text, st);
          own = true;
        }
      }
      _nums[id] = levels;
      // elenchi con lo stesso modello continuano la numerazione, salvo riavvio
      _abstractOf[id] = own ? 'num$id' : ab;
    }
  }

  static String _format(int n, String f) {
    String letters(int v) => v <= 0 ? '' : String.fromCharCode(97 + (v - 1) % 26) * ((v - 1) ~/ 26 + 1);
    String roman(int v) {
      const r = [
        (1000, 'm'), (900, 'cm'), (500, 'd'), (400, 'cd'), (100, 'c'), (90, 'xc'), //
        (50, 'l'), (40, 'xl'), (10, 'x'), (9, 'ix'), (5, 'v'), (4, 'iv'), (1, 'i')
      ];
      final s = StringBuffer();
      for (final (k, t) in r) {
        while (v >= k) {
          s.write(t);
          v -= k;
        }
      }
      return s.toString();
    }

    return switch (f) {
      'lowerLetter' => letters(n),
      'upperLetter' => letters(n).toUpperCase(),
      'lowerRoman' => roman(n),
      'upperRoman' => roman(n).toUpperCase(),
      'decimalZero' => n.toString().padLeft(2, '0'),
      'none' => '',
      _ => '$n',
    };
  }

  /// Il segno della voce, con i contatori aggiornati. Null = non è un elenco.
  String? _marker(String numId, int ilvl) {
    final levels = _nums[numId];
    final l = levels?[ilvl];
    if (levels == null || l == null) return null;
    if (l.format == 'bullet') {
      return switch (l.text) {
        'o' => '◦',
        '-' || '–' || '—' => '–',
        '\uF0A7' || '§' || '▪' => '▪',
        _ => '•',
      };
    }
    final c = _counters.putIfAbsent(_abstractOf[numId] ?? numId, () => List.filled(9, -1));
    c[ilvl] = c[ilvl] < 0 ? l.start : c[ilvl] + 1;
    for (var i = ilvl + 1; i < 9; i++) {
      c[i] = -1;
    }
    return l.text.replaceAllMapped(RegExp(r'%(\d)'), (m) {
      final k = int.parse(m[1]!) - 1;
      final lv = levels[k];
      if (lv == null) return '';
      return _format(c[k] < 0 ? lv.start : c[k], lv.format);
    });
  }

  // --------------------------------------------------------------- contenuto

  List<DocBlock> _blocks(XmlElement parent) {
    final out = <DocBlock>[];
    for (final el in parent.childElements) {
      switch (el.name.local) {
        case 'p':
          out.addAll(_paragraph(el));
        case 'tbl':
          final t = _table(el);
          if (t != null) out.add(t);
        case 'sdt':
          final c = _child(el, 'sdtContent');
          if (c != null) out.addAll(_blocks(c));
        case 'customXml' || 'ins' || 'smartTag':
          out.addAll(_blocks(el));
      }
    }
    return out;
  }

  DocBlock? _table(XmlElement t) {
    final rows = <List<DocCell>>[];
    for (final tr in _desc(t, 'tr').where((r) => _owner(r, 'tbl') == t)) {
      final row = <DocCell>[];
      for (final tc in _desc(tr, 'tc').where((c) => _owner(c, 'tr') == tr)) {
        final pr = _child(tc, 'tcPr');
        final merge = _child(pr, 'vMerge');
        final cont = merge != null && _attr(merge, 'val') != 'restart';
        row.add(DocCell(
          cont ? const [] : _blocks(tc).where((b) => !b.isEmpty && b.kind != DocBlockKind.pageBreak).toList(),
          span: math.max(1, int.tryParse(_attr(_child(pr, 'gridSpan'), 'val') ?? '') ?? 1),
          continued: cont,
        ));
      }
      if (row.isNotEmpty) rows.add(row);
    }
    if (rows.isEmpty) return null;
    final grid = _child(t, 'tblGrid');
    final widths = grid == null
        ? const <double>[]
        : [for (final g in _children(grid, 'gridCol')) double.tryParse(_attr(g, 'w') ?? '') ?? 0.0];
    final cols = rows.map((r) => r.fold<int>(0, (s, c) => s + c.span)).reduce(math.max);
    final pr = _child(t, 'tblPr');
    return DocBlock(DocBlockKind.table,
        cells: rows,
        borders: _hasBorders(pr),
        widths: widths.length == cols && widths.every((w) => w > 0) ? widths : const []);
  }

  bool _hasBorders(XmlElement? tblPr) {
    bool? of(XmlElement? pr) {
      final b = _child(pr, 'tblBorders');
      if (b == null) return null;
      return b.childElements.any((e) => !{'nil', 'none', null}.contains(_attr(e, 'val')));
    }

    final own = of(tblPr);
    if (own != null) return own;
    for (final s in _chain(_attr(_child(tblPr, 'tblStyle'), 'val')).reversed) {
      final v = of(_child(s, 'tblPr'));
      if (v != null) return v;
    }
    return false;
  }

  static XmlElement? _owner(XmlElement e, String local) {
    for (XmlNode? p = e.parent; p != null; p = p.parent) {
      if (p is XmlElement && p.name.local == local) return p;
    }
    return null;
  }

  List<DocBlock> _paragraph(XmlElement p) {
    final pPr = _child(p, 'pPr');
    final styleId = _attr(_child(pPr, 'pStyle'), 'val') ?? _defaultStyle;
    final chain = _chain(styleId);

    final base = _Props()..apply(_child(_docDefaults, 'rPr'));
    base.size ??= 11;
    for (final s in chain) {
      base.apply(_child(s, 'rPr'));
    }

    // titolo: dal livello di struttura o dal nome dello stile (anche italiano)
    var outline = int.tryParse(_attr(_child(pPr, 'outlineLvl'), 'val') ?? '');
    String? jc = _attr(_child(pPr, 'jc'), 'val'), numId, ilvl;
    for (final s in chain.reversed) {
      final sp = _child(s, 'pPr');
      outline ??= int.tryParse(_attr(_child(sp, 'outlineLvl'), 'val') ?? '');
      jc ??= _attr(_child(sp, 'jc'), 'val');
      final n = _child(sp, 'numPr');
      numId ??= _attr(_child(n, 'numId'), 'val');
      ilvl ??= _attr(_child(n, 'ilvl'), 'val');
    }
    final own = _child(pPr, 'numPr');
    numId = _attr(_child(own, 'numId'), 'val') ?? numId;
    ilvl = _attr(_child(own, 'ilvl'), 'val') ?? ilvl;

    final name = ('${styleId ?? ''} ${chain.isEmpty ? '' : _attr(_child(chain.last, 'name'), 'val') ?? ''}').toLowerCase();
    DocBlockKind? head;
    if (RegExp(r'\b(title|titolo)( |$)').hasMatch(name) && !name.contains('sub') && !name.contains('sotto')) {
      head = DocBlockKind.heading1;
    } else if (name.contains('subtitle') || name.contains('sottotitolo')) {
      head = DocBlockKind.heading2;
    }
    final m = RegExp(r'(?:heading|titolo) ?([1-9])').firstMatch(name);
    final lv = outline != null && outline < 9 ? outline : (m == null ? null : int.parse(m[1]!) - 1);
    if (lv != null) {
      head = switch (lv) { 0 => DocBlockKind.heading1, 1 => DocBlockKind.heading2, _ => DocBlockKind.heading3 };
    }

    final level = int.tryParse(ilvl ?? '') ?? 0;
    final marker = numId == null || numId == '0' ? null : _marker(numId, level.clamp(0, 8));
    final align = switch (jc) {
      'center' => DocAlign.center,
      'right' || 'end' => DocAlign.right,
      'both' || 'distribute' => DocAlign.justify,
      _ => DocAlign.left,
    };

    final out = <DocBlock>[];
    var runs = <DocRun>[];
    var first = true;
    void flush() {
      if (runs.isEmpty) return;
      final list = marker != null && first;
      if (head != null && list) runs = [runs.first.withText('$marker '), ...runs];
      // Elenchi scritti a mano, con il numero nel testo seguito da un tab
      // (così li scrive anche buildDocx, per conservare i numeri originali).
      final typed = head == null && !list && first ? _typedMarker.firstMatch(runs.first.text) : null;
      if (typed != null) {
        final rest = runs.first.text.substring(typed.end);
        runs = [if (rest.isNotEmpty) runs.first.withText(rest), ...runs.skip(1)];
      }
      out.add(DocBlock(
        head ?? (list || typed != null ? DocBlockKind.listItem : DocBlockKind.paragraph),
        runs: runs,
        marker: typed?[1] ?? (list && head == null ? marker : null),
        level: marker == null ? 0 : level,
        align: align,
      ));
      first = false;
      runs = [];
    }

    if (_child(pPr, 'pageBreakBefore') != null &&
        !{'0', 'false'}.contains(_attr(_child(pPr, 'pageBreakBefore'), 'val'))) {
      out.add(const DocBlock.pageBreak());
    }

    // Campi (numero di pagina, date...): durante l'istruzione non si scrive;
    // per PAGE/NUMPAGES il risultato salvato si sostituisce con il segnaposto.
    final fields = <({StringBuffer code, List<bool> state})>[];
    void add(String t, _Props props) {
      if (t.isEmpty || props.hidden == true) return;
      final r = props.run(t);
      if (runs.isNotEmpty && runs.last.sameStyle(r)) {
        runs[runs.length - 1] = r.withText(runs.last.text + t);
      } else {
        runs.add(r);
      }
    }

    String? fieldMark(String code) {
      final c = code.trim().toUpperCase();
      if (c.startsWith('PAGE')) return c.startsWith('PAGEREF') ? null : pageNumberMark;
      return c.startsWith('NUMPAGES') || c.startsWith('SECTIONPAGES') ? pageCountMark : null;
    }

    late void Function(XmlElement) walk;
    void drawing(XmlElement e) {
      for (final box in _desc(e, 'txbxContent').where((b) => _owner(b, 'txbxContent') == null || _owner(b, 'txbxContent') == _owner(e, 'txbxContent'))) {
        flush();
        out.addAll(_blocks(box));
      }
      if (_desc(e, 'txbxContent').isNotEmpty) return;
      final pic = _picture(e);
      if (pic != null) {
        flush();
        out.add(DocBlock(DocBlockKind.image, image: pic, align: align));
      }
    }

    void run(XmlElement r) {
      final props = _Props()
        ..bold = base.bold
        ..italic = base.italic
        ..underline = base.underline
        ..strike = base.strike
        ..hidden = base.hidden
        ..size = base.size
        ..color = base.color;
      final rPr = _child(r, 'rPr');
      for (final s in _chain(_attr(_child(rPr, 'rStyle'), 'val'))) {
        props.apply(_child(s, 'rPr'));
      }
      props.apply(rPr);
      for (final c in r.childElements) {
        final inCode = fields.isNotEmpty && !fields.last.state[0];
        final muted = fields.isNotEmpty && fields.last.state[1];
        switch (c.name.local) {
          case 'fldChar':
            switch (_attr(c, 'fldCharType')) {
              case 'begin':
                fields.add((code: StringBuffer(), state: [false, false]));
              case 'separate' when fields.isNotEmpty:
                fields.last.state[0] = true;
                final mark = fieldMark(fields.last.code.toString());
                if (mark != null) {
                  add(mark, props);
                  fields.last.state[1] = true;
                }
              case 'end' when fields.isNotEmpty:
                final f = fields.removeLast();
                final mark = f.state[0] ? null : fieldMark(f.code.toString());
                if (mark != null) add(mark, props);
            }
          case 'instrText':
            if (fields.isNotEmpty) fields.last.code.write(c.innerText);
          case 't':
            if (!inCode && !muted) add(c.innerText, props);
          case 'tab' || 'ptab':
            if (!inCode) add('\t', props);
          case 'br' || 'cr':
            if (_attr(c, 'type') == 'page') {
              flush();
              out.add(const DocBlock.pageBreak());
            } else {
              add('\n', props);
            }
          case 'noBreakHyphen':
            add('-', props);
          case 'sym':
            final code = int.tryParse(_attr(c, 'char') ?? '', radix: 16);
            if (code != null) {
              add(code >= 0xF000 && code <= 0xF0FF ? '•' : String.fromCharCode(code), props);
            }
          case 'drawing' || 'pict' || 'object':
            drawing(c);
          case 'AlternateContent':
            // Word salva la stessa cosa due volte: si legge una versione sola.
            final pick = _child(c, 'Choice') ?? _child(c, 'Fallback');
            for (final d in pick?.childElements ?? const <XmlElement>[]) {
              if ({'drawing', 'pict', 'object'}.contains(d.name.local)) drawing(d);
            }
        }
      }
    }

    walk = (e) {
      for (final c in e.childElements) {
        switch (c.name.local) {
          case 'r':
            run(c);
          case 'hyperlink' || 'ins' || 'smartTag' || 'moveTo' || 'customXml' || 'dir' || 'bdo':
            walk(c);
          case 'fldSimple':
            final mark = fieldMark(_attr(c, 'instr') ?? '');
            mark == null ? walk(c) : add(mark, base);
          case 'sdt':
            final s = _child(c, 'sdtContent');
            if (s != null) walk(s);
          case 'AlternateContent':
            final pick = _child(c, 'Choice') ?? _child(c, 'Fallback');
            if (pick != null) walk(pick);
        }
      }
    };
    walk(p);
    flush();
    return out;
  }

  DocImage? _picture(XmlElement e) {
    String? id;
    for (final b in _desc(e, 'blip')) {
      id = _attr(b, 'embed') ?? id;
    }
    for (final b in _desc(e, 'imagedata')) {
      id ??= _attr(b, 'id');
    }
    final part = id == null ? null : _rels[id];
    final raw = part == null ? null : _bytes(part);
    if (raw == null) return null;
    double? w, h;
    final ext = _desc(e, 'extent').firstOrNull;
    if (ext != null) {
      w = (double.tryParse(_attr(ext, 'cx') ?? '') ?? 0) / 12700;
      h = (double.tryParse(_attr(ext, 'cy') ?? '') ?? 0) / 12700;
    } else {
      final style = _desc(e, 'shape').map((s) => _attr(s, 'style') ?? '').firstOrNull ?? '';
      double? pt(String k) {
        final m = RegExp('(?:^|;)\\s*$k:([\\d.]+)(pt|in|cm|mm|px)?').firstMatch(style);
        if (m == null) return null;
        final v = double.parse(m[1]!);
        return switch (m[2]) { 'in' => v * 72, 'cm' => v * 28.35, 'mm' => v * 2.835, 'px' => v * .75, _ => v };
      }

      w = pt('width');
      h = pt('height');
    }
    try {
      final low = part!.toLowerCase();
      final jpg = raw.length > 2 && raw[0] == 0xFF && raw[1] == 0xD8;
      final png = raw.length > 4 && raw[0] == 0x89 && raw[1] == 0x50;
      var bytes = raw;
      img.Image? im;
      if (!jpg && !png) {
        // EMF/WMF/SVG: disegni vettoriali che non sappiamo leggere
        if (low.endsWith('.emf') || low.endsWith('.wmf') || low.endsWith('.svg')) return null;
        im = img.decodeImage(raw);
        if (im == null) return null;
        bytes = img.encodePng(im);
      }
      if (w == null || h == null || w < 1 || h < 1) {
        final info = im ?? img.decodeImage(raw);
        if (info == null) return null;
        w = info.width * .75;
        h = info.height * .75;
      }
      if (w > _contentWidth) {
        h = h * _contentWidth / w;
        w = _contentWidth;
      }
      return DocImage(bytes, jpg ? 'jpg' : 'png', w, h);
    } catch (_) {
      return null;
    }
  }
}

// =============================================================== scrittura

final _invalidXml = RegExp('[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]');

String _esc(String s) => s
    .replaceAll(_invalidXml, '')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

Uint8List buildDocx(DocLayout doc, {String title = ''}) => _DocxWriter(doc, title).build();

class _DocxWriter {
  _DocxWriter(this.doc, this.title);
  final DocLayout doc;
  final String title;
  final _images = <DocImage>[];

  static int _tw(double pt) => (pt * 20).round();

  String _run(DocRun r) {
    final p = StringBuffer();
    if (r.font != null) p.write('<w:rFonts w:ascii="${_esc(r.font!)}" w:hAnsi="${_esc(r.font!)}" w:cs="${_esc(r.font!)}"/>');
    if (r.bold) p.write('<w:b/>');
    if (r.italic) p.write('<w:i/>');
    if (r.strike) p.write('<w:strike/>');
    if (r.color != null) {
      p.write('<w:color w:val="${(r.color! & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}"/>');
    }
    if (r.size != null) {
      final h = (r.size! * 2).round();
      p.write('<w:sz w:val="$h"/><w:szCs w:val="$h"/>');
    }
    if (r.underline) p.write('<w:u w:val="single"/>');
    final sb = StringBuffer('<w:r>${p.isEmpty ? '' : '<w:rPr>$p</w:rPr>'}');
    final parts = r.text.split('\n');
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) sb.write('<w:br/>');
      final tabs = parts[i].split('\t');
      for (var j = 0; j < tabs.length; j++) {
        if (j > 0) sb.write('<w:tab/>');
        if (tabs[j].isNotEmpty) sb.write('<w:t xml:space="preserve">${_esc(tabs[j])}</w:t>');
      }
    }
    sb.write('</w:r>');
    return sb.toString();
  }

  String _image(DocImage im, double maxWidth) {
    _images.add(im);
    final n = _images.length;
    final k = im.width > maxWidth ? maxWidth / im.width : 1.0;
    final cx = (im.width * k * 12700).round(), cy = (im.height * k * 12700).round();
    return '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
        '<wp:extent cx="$cx" cy="$cy"/><wp:docPr id="$n" name="Immagine $n"/>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic><pic:nvPicPr><pic:cNvPr id="$n" name="image$n.${im.extension}"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="rIdImg$n"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
        '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>';
  }

  static String _jc(DocAlign a) => switch (a) {
        DocAlign.center => '<w:jc w:val="center"/>',
        DocAlign.right => '<w:jc w:val="right"/>',
        DocAlign.justify => '<w:jc w:val="both"/>',
        _ => '',
      };

  void _block(StringBuffer out, DocBlock b, double width, {bool inCell = false}) {
    switch (b.kind) {
      case DocBlockKind.pageBreak:
        if (!inCell) out.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
      case DocBlockKind.image:
        if (b.image != null) {
          out.write('<w:p><w:pPr>${_jc(b.align)}</w:pPr>${_image(b.image!, width)}</w:p>');
        }
      case DocBlockKind.table:
        _table(out, b, width);
      default:
        final style = switch (b.kind) {
          DocBlockKind.heading1 => 'Heading1',
          DocBlockKind.heading2 => 'Heading2',
          DocBlockKind.heading3 => 'Heading3',
          DocBlockKind.listItem => 'ListParagraph',
          _ => null,
        };
        final p = StringBuffer();
        if (style != null) p.write('<w:pStyle w:val="$style"/>');
        final marker = b.kind == DocBlockKind.listItem ? b.marker ?? '•' : null;
        if (inCell) p.write('<w:spacing w:after="0"/>');
        if (marker != null) {
          // Il segno è testo vero: il numero resta quello dell'originale.
          final hang = math.max(360, 130 * marker.length + 130), left = 360 * b.level + hang;
          p.write('<w:ind w:left="$left" w:hanging="$hang"/>');
        }
        p.write(_jc(b.align));
        out.write('<w:p>${p.isEmpty ? '' : '<w:pPr>$p</w:pPr>'}');
        if (marker != null) {
          final s = b.runs.isEmpty ? const DocRun('') : b.runs.first;
          out.write(_run(DocRun('$marker\t', size: s.size, font: s.font, color: s.color, bold: s.bold)));
        }
        for (final r in b.runs) {
          out.write(_run(r));
        }
        out.write('</w:p>');
    }
  }

  void _table(StringBuffer out, DocBlock t, double width) {
    if (t.cells.isEmpty) return;
    final cols = t.cells.map((r) => r.fold<int>(0, (s, c) => s + c.span)).reduce(math.max);
    final rel = t.widths.length == cols ? t.widths : List.filled(cols, 1.0);
    final sum = rel.fold<double>(0, (a, b) => a + b);
    // tabelle da PDF: larghezza vera in punti, se sta nella pagina
    final total = t.widths.length == cols && sum > 40 && sum < width ? sum : width;
    final tw = [for (final r in rel) math.max(200, _tw(r / sum * total))];

    /// La cella di colonna [c] nella riga [r], se comincia proprio lì.
    DocCell? at(int r, int c) {
      if (r >= t.cells.length) return null;
      var k = 0;
      for (final cell in t.cells[r]) {
        if (k == c) return cell;
        k += cell.span;
      }
      return null;
    }

    final line = t.borders ? 'w:val="single" w:sz="4" w:space="0" w:color="808080"' : 'w:val="nil"';
    out.write('<w:tbl><w:tblPr><w:tblW w:w="${tw.fold<int>(0, (a, b) => a + b)}" w:type="dxa"/><w:tblBorders>'
        '${['top', 'left', 'bottom', 'right', 'insideH', 'insideV'].map((s) => '<w:$s $line/>').join()}'
        '</w:tblBorders><w:tblLayout w:type="fixed"/>'
        '<w:tblCellMar><w:left w:w="80" w:type="dxa"/><w:right w:w="80" w:type="dxa"/></w:tblCellMar></w:tblPr>'
        '<w:tblGrid>${tw.map((w) => '<w:gridCol w:w="$w"/>').join()}</w:tblGrid>');
    for (var r = 0; r < t.cells.length; r++) {
      out.write('<w:tr>');
      var c = 0;
      for (final cell in t.cells[r]) {
        final w = tw.skip(c).take(cell.span).fold<int>(0, (a, b) => a + b);
        final merge = cell.continued
            ? '<w:vMerge/>'
            : (at(r + 1, c)?.continued ?? false)
                ? '<w:vMerge w:val="restart"/>'
                : '';
        out.write('<w:tc><w:tcPr><w:tcW w:w="$w" w:type="dxa"/>'
            '${cell.span > 1 ? '<w:gridSpan w:val="${cell.span}"/>' : ''}$merge</w:tcPr>');
        final inner = StringBuffer();
        for (final b in cell.blocks) {
          _block(inner, b, w / 20 - 8, inCell: true);
        }
        if (cell.blocks.isEmpty || cell.blocks.last.kind == DocBlockKind.table) inner.write('<w:p/>');
        out.write('$inner</w:tc>');
        c += cell.span;
      }
      for (; c < cols; c++) {
        out.write('<w:tc><w:tcPr><w:tcW w:w="${tw[c]}" w:type="dxa"/></w:tcPr><w:p/></w:tc>');
      }
      out.write('</w:tr>');
    }
    out.write('</w:tbl><w:p><w:pPr><w:spacing w:after="60" w:line="120" w:lineRule="exact"/></w:pPr></w:p>');
  }

  Uint8List build() {
    final body = StringBuffer();
    for (final b in doc.blocks) {
      _block(body, b, doc.contentWidth);
    }
    const ns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"';
    const xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
    const rel = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    final land = doc.pageWidth > doc.pageHeight ? ' w:orient="landscape"' : '';
    final document = '$xml<w:document $ns><w:body>$body'
        '<w:sectPr><w:pgSz w:w="${_tw(doc.pageWidth)}" w:h="${_tw(doc.pageHeight)}"$land/>'
        '<w:pgMar w:top="${_tw(doc.marginTop)}" w:right="${_tw(doc.marginRight)}" '
        'w:bottom="${_tw(doc.marginBottom)}" w:left="${_tw(doc.marginLeft)}" '
        'w:header="500" w:footer="500" w:gutter="0"/></w:sectPr></w:body></w:document>';

    final archive = Archive();
    void add(String name, List<int> data) => archive.addFile(ArchiveFile(name, data.length, data));
    void text(String name, String s) => add(name, utf8.encode(s));
    text('[Content_Types].xml', '$xml<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Default Extension="jpg" ContentType="image/jpeg"/><Default Extension="png" ContentType="image/png"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
        '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>');
    text('_rels/.rels', '$xml<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="$rel/officeDocument" Target="word/document.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
        '</Relationships>');
    text('word/_rels/document.xml.rels', '$xml<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="$rel/styles" Target="styles.xml"/>'
        '${[for (var i = 0; i < _images.length; i++) '<Relationship Id="rIdImg${i + 1}" Type="$rel/image" Target="media/image${i + 1}.${_images[i].extension}"/>'].join()}'
        '</Relationships>');
    text('word/document.xml', document);
    text('word/styles.xml', _stylesXml);
    text('docProps/core.xml', '$xml<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>${_esc(title)}</dc:title><dc:creator>PDFForge</dc:creator></cp:coreProperties>');
    for (var i = 0; i < _images.length; i++) {
      add('word/media/image${i + 1}.${_images[i].extension}', _images[i].bytes);
    }
    final List<int>? zipped = ZipEncoder().encode(archive);
    return Uint8List.fromList(zipped!);
  }
}

String _heading(int n, int size, int before, int after) =>
    '<w:style w:type="paragraph" w:styleId="Heading$n"><w:name w:val="heading $n"/><w:basedOn w:val="Normal"/>'
    '<w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="$before" w:after="$after"/>'
    '<w:outlineLvl w:val="${n - 1}"/></w:pPr><w:rPr><w:b/><w:sz w:val="$size"/><w:szCs w:val="$size"/></w:rPr></w:style>';

final _stylesXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
    '<w:docDefaults><w:rPrDefault><w:rPr>'
    '<w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" w:cs="Calibri"/>'
    '<w:sz w:val="22"/><w:szCs w:val="22"/><w:lang w:val="it-IT"/></w:rPr></w:rPrDefault>'
    '<w:pPrDefault><w:pPr><w:spacing w:after="120" w:line="259" w:lineRule="auto"/></w:pPr></w:pPrDefault>'
    '</w:docDefaults>'
    '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>'
    '${_heading(1, 36, 240, 120)}${_heading(2, 28, 200, 80)}${_heading(3, 24, 160, 60)}'
    '<w:style w:type="paragraph" w:styleId="ListParagraph"><w:name w:val="List Paragraph"/><w:basedOn w:val="Normal"/>'
    '<w:qFormat/><w:pPr><w:spacing w:after="60"/></w:pPr></w:style>'
    '</w:styles>';
