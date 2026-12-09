import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/doc_scan.dart';

class CropResult {
  const CropResult(this.corners, this.quarterTurns);
  final Corners corners;
  final int quarterTurns;
}

/// Regolazione manuale dei 4 angoli del foglio + rotazione.
class CropPage extends StatefulWidget {
  const CropPage({
    super.key,
    required this.photo,
    required this.width,
    required this.height,
    required this.corners,
    required this.autoCorners,
    required this.quarterTurns,
  });

  final Uint8List photo;
  final int width, height;
  final Corners corners;
  final Corners? autoCorners;
  final int quarterTurns;

  @override
  State<CropPage> createState() => _CropPageState();
}

class _CropPageState extends State<CropPage> {
  late List<P> _c = [...widget.corners];
  late int _turns = widget.quarterTurns;
  int? _drag; // indice dell'angolo trascinato
  Offset? _finger; // posizione sullo schermo, per la lente

  static const _lens = 120.0;
  static const _lensLift = 90.0;

  Rect _fit(Size box) {
    final s = math.min(box.width / widget.width, box.height / widget.height);
    final w = widget.width * s, h = widget.height * s;
    return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
  }

  Offset _toScreen(P p, Rect r) => Offset(r.left + p.x * r.width, r.top + p.y * r.height);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Raddrizza'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, CropResult(_c, _turns)),
            child: const Text('Fatto'),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: LayoutBuilder(builder: (context, box) {
                  final r = _fit(box.biggest);
                  final pts = [for (final p in _c) _toScreen(p, r)];
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanStart: (d) {
                      var best = -1;
                      var bestDist = 56.0;
                      for (var i = 0; i < 4; i++) {
                        final dist = (pts[i] - d.localPosition).distance;
                        if (dist < bestDist) {
                          bestDist = dist;
                          best = i;
                        }
                      }
                      if (best >= 0) {
                        setState(() {
                          _drag = best;
                          _finger = pts[best];
                        });
                      }
                    },
                    onPanUpdate: (d) {
                      final i = _drag;
                      if (i == null) return;
                      final p = _toScreen(_c[i], r) + d.delta;
                      setState(() {
                        _c[i] = (
                          x: ((p.dx - r.left) / r.width).clamp(0.0, 1.0).toDouble(),
                          y: ((p.dy - r.top) / r.height).clamp(0.0, 1.0).toDouble(),
                        );
                        _finger = _toScreen(_c[i], r);
                      });
                    },
                    onPanEnd: (_) => setState(() {
                      _drag = null;
                      _finger = null;
                    }),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned.fromRect(
                          rect: r,
                          child: Image.memory(widget.photo, fit: BoxFit.fill, gaplessPlayback: true),
                        ),
                        Positioned.fill(
                          child: CustomPaint(
                            painter: _QuadPainter(pts, r, scheme.primary, _drag),
                          ),
                        ),
                        if (_finger != null)
                          Positioned(
                            left: _finger!.dx - _lens / 2,
                            top: _finger!.dy - _lens / 2 - _lensLift,
                            child: RawMagnifier(
                              size: const Size(_lens, _lens),
                              magnificationScale: 2.5,
                              focalPointOffset: const Offset(0, _lensLift),
                              decoration: MagnifierDecoration(
                                shape: CircleBorder(
                                  side: BorderSide(color: scheme.primary, width: 3),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                }),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 4,
                children: [
                  _Btn(Icons.auto_fix_high, 'Auto',
                      widget.autoCorners == null
                          ? null
                          : () => setState(() => _c = [...widget.autoCorners!])),
                  _Btn(Icons.fullscreen, 'Foto intera',
                      () => setState(() => _c = [...fullFrame])),
                  _Btn(Icons.rotate_left, 'Ruota', () => setState(() => _turns = (_turns + 3) % 4)),
                  _Btn(Icons.rotate_right, 'Ruota', () => setState(() => _turns = (_turns + 1) % 4)),
                ],
              ),
            ),
            if (_turns != 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text('Il risultato verrà ruotato di ${_turns * 90}°',
                    style: const TextStyle(color: Colors.white70)),
              ),
          ],
        ),
      ),
    );
  }
}

class _Btn extends StatelessWidget {
  const _Btn(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(foregroundColor: Colors.white),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 12)),
        ]),
      );
}

class _QuadPainter extends CustomPainter {
  _QuadPainter(this.pts, this.image, this.color, this.active);
  final List<Offset> pts;
  final Rect image;
  final Color color;
  final int? active;

  @override
  void paint(Canvas canvas, Size size) {
    final quad = Path()..addPolygon(pts, true);
    // oscura tutto ciò che resta fuori dal foglio
    canvas.drawPath(
      Path.combine(PathOperation.difference, Path()..addRect(image), quad),
      Paint()..color = Colors.black.withValues(alpha: 0.55),
    );
    canvas.drawPath(
      quad,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
    for (var i = 0; i < 4; i++) {
      canvas.drawCircle(pts[i], i == active ? 16 : 12, Paint()..color = color.withValues(alpha: 0.35));
      canvas.drawCircle(
        pts[i],
        i == active ? 16 : 12,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
    }
  }

  @override
  bool shouldRepaint(_QuadPainter old) => true;
}
