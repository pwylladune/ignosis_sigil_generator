import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

/// A [Canvas] that writes SVG instead of pixels, so the seal can leave the app
/// as vector art (SVG file, vector PDF) drawn by the very code that paints it
/// on screen.
///
/// It understands the calls the plate and the scenes make: paths, circles,
/// lines, rects, ovals, points, transforms, clips and opacity layers. Paths are
/// flattened along their arc length, finely enough that curves stay smooth at
/// print size. What has no faithful vector form is left out on purpose:
/// blurred halos (a [MaskFilter]), shaders, and cached [Picture]s (scenes draw
/// their points directly when they see an [SvgCanvas]). Text comes through
/// [drawText], because a laid-out [Paragraph] cannot be read back.
class SvgCanvas implements Canvas {
  SvgCanvas(this.size, {this.flattenStep = 0.6});

  /// The document's size, in the units the caller paints in.
  final Size size;

  /// Distance between flattened points along a curve, in output units.
  final double flattenStep;

  final _defs = StringBuffer();
  final _body = StringBuffer();
  final _stack = <_Frame>[];
  _Affine _m = _Affine.identity;
  int _clipCount = 0;

  /// Groups opened with nothing saved, closed when the document ends.
  int _rootGroups = 0;

  /// The finished document.
  String toSvg() {
    while (_stack.isNotEmpty) {
      restore();
    }
    for (; _rootGroups > 0; _rootGroups--) {
      _body.write('</g>');
    }
    final w = _num(size.width), h = _num(size.height);
    final out = StringBuffer()
      ..write('<svg xmlns="http://www.w3.org/2000/svg" width="$w" height="$h" viewBox="0 0 $w $h">');
    if (_defs.isNotEmpty) out.write('<defs>$_defs</defs>');
    out
      ..write(_body)
      ..write('</svg>');
    return out.toString();
  }

  /// Writes [text] centred on [center], in a plain sans face.
  void drawText(String text, Offset center, double fontSize, Color color, {double letterSpacing = 0}) {
    if (color.a <= 0 || text.isEmpty) return;
    final p = _m.apply(center);
    final s = _m.scale;
    final spacing = letterSpacing == 0 ? '' : ' letter-spacing="${_num(letterSpacing * s)}"';
    _body.write('<text x="${_num(p.dx)}" y="${_num(p.dy)}" font-family="DejaVu Sans, Helvetica, Arial, sans-serif" '
        'font-size="${_num(fontSize * s)}" font-weight="500" text-anchor="middle" dominant-baseline="central"'
        '$spacing${_fill(color)}>${_escape(text)}</text>');
  }

  // ---------------------------------------------------------------- state

  @override
  void save() => _stack.add(_Frame(_m, 0));

  @override
  void saveLayer(Rect? bounds, Paint paint) {
    _stack.add(_Frame(_m, 1));
    _body.write('<g opacity="${_num(paint.color.a)}">');
  }

  @override
  void restore() {
    if (_stack.isEmpty) return;
    final f = _stack.removeLast();
    for (var i = 0; i < f.groups; i++) {
      _body.write('</g>');
    }
    _m = f.matrix;
  }

  @override
  void restoreToCount(int count) {
    while (_stack.length + 1 > count && _stack.isNotEmpty) {
      restore();
    }
  }

  @override
  int getSaveCount() => _stack.length + 1;

  @override
  void translate(double dx, double dy) => _m = _m.times(_Affine(1, 0, 0, 1, dx, dy));

  @override
  void scale(double sx, [double? sy]) => _m = _m.times(_Affine(sx, 0, 0, sy ?? sx, 0, 0));

  @override
  void rotate(double radians) {
    final c = math.cos(radians), s = math.sin(radians);
    _m = _m.times(_Affine(c, s, -s, c, 0, 0));
  }

  @override
  void skew(double sx, double sy) => _m = _m.times(_Affine(1, sy, sx, 1, 0, 0));

  @override
  void transform(Float64List matrix4) =>
      _m = _m.times(_Affine(matrix4[0], matrix4[1], matrix4[4], matrix4[5], matrix4[12], matrix4[13]));

  @override
  Float64List getTransform() => Float64List.fromList(
      [_m.a, _m.b, 0, 0, _m.c, _m.d, 0, 0, 0, 0, 1, 0, _m.e, _m.f, 0, 1]);

  // ---------------------------------------------------------------- clips

  void _clipWith(String d) {
    final id = 'c${_clipCount++}';
    _defs.write('<clipPath id="$id"><path d="$d"/></clipPath>');
    _body.write('<g clip-path="url(#$id)">');
    if (_stack.isNotEmpty) {
      _stack.last.groups++;
    } else {
      _rootGroups++;
    }
  }

  @override
  void clipPath(Path path, {bool doAntiAlias = true}) => _clipWith(_pathData(path));

  @override
  void clipRect(Rect rect, {ClipOp clipOp = ClipOp.intersect, bool doAntiAlias = true}) {
    if (clipOp == ClipOp.intersect) _clipWith(_pathData(Path()..addRect(rect)));
  }

  @override
  void clipRRect(RRect rrect, {bool doAntiAlias = true}) => _clipWith(_pathData(Path()..addRRect(rrect)));

  // ---------------------------------------------------------------- drawing

  @override
  void drawPath(Path path, Paint paint) {
    if (!_visible(paint)) return;
    final d = _pathData(path);
    if (d.isEmpty) return;
    _body.write('<path d="$d"${_paint(paint)}/>');
  }

  @override
  void drawCircle(Offset c, double radius, Paint paint) {
    if (!_visible(paint)) return;
    if (!_m.isSimilarity) {
      drawPath(Path()..addOval(Rect.fromCircle(center: c, radius: radius)), paint);
      return;
    }
    final p = _m.apply(c);
    _body.write('<circle cx="${_num(p.dx)}" cy="${_num(p.dy)}" r="${_num(radius * _m.scale)}"${_paint(paint)}/>');
  }

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) {
    if (!_visible(paint)) return;
    final a = _m.apply(p1), b = _m.apply(p2);
    _body.write('<line x1="${_num(a.dx)}" y1="${_num(a.dy)}" x2="${_num(b.dx)}" y2="${_num(b.dy)}"'
        '${_paint(paint, forceStroke: true)}/>');
  }

  @override
  void drawRect(Rect rect, Paint paint) => drawPath(Path()..addRect(rect), paint);

  @override
  void drawRRect(RRect rrect, Paint paint) => drawPath(Path()..addRRect(rrect), paint);

  @override
  void drawDRRect(RRect outer, RRect inner, Paint paint) =>
      drawPath(Path.combine(PathOperation.difference, Path()..addRRect(outer), Path()..addRRect(inner)), paint);

  @override
  void drawOval(Rect rect, Paint paint) => drawPath(Path()..addOval(rect), paint);

  @override
  void drawArc(Rect rect, double startAngle, double sweepAngle, bool useCenter, Paint paint) {
    final p = Path();
    if (useCenter) p.moveTo(rect.center.dx, rect.center.dy);
    p.arcTo(rect, startAngle, sweepAngle, !useCenter);
    if (useCenter) p.close();
    drawPath(p, paint);
  }

  @override
  void drawPaint(Paint paint) => drawRect(Offset.zero & size, Paint()..color = paint.color);

  @override
  void drawColor(Color color, BlendMode blendMode) => drawRect(Offset.zero & size, Paint()..color = color);

  @override
  void drawPoints(PointMode pointMode, List<Offset> points, Paint paint) {
    final flat = Float32List(points.length * 2);
    for (var i = 0; i < points.length; i++) {
      flat[2 * i] = points[i].dx;
      flat[2 * i + 1] = points[i].dy;
    }
    drawRawPoints(pointMode, flat, paint);
  }

  @override
  void drawRawPoints(PointMode pointMode, Float32List points, Paint paint) {
    if (!_visible(paint) || points.length < 2) return;
    final d = StringBuffer();
    final n = points.length ~/ 2;
    Offset at(int i) => _m.apply(Offset(points[2 * i], points[2 * i + 1]));
    switch (pointMode) {
      case PointMode.points:
        // A dot is a tiny stroke with round caps. Faint dots must darken where
        // they overlap, as they do on screen, but overlaps inside one SVG
        // element do not add up; so the dots go out in short runs. Successive
        // points of an orbit land far apart, so a run rarely overlaps itself.
        final attrs = _paint(paint, forceStroke: true, cap: StrokeCap.round);
        const run = 24;
        for (var start = 0; start < n; start += run) {
          final chunk = StringBuffer();
          for (var i = start; i < n && i < start + run; i++) {
            final p = at(i);
            chunk.write('M${_num(p.dx)} ${_num(p.dy)}h.01');
          }
          _body.write('<path d="$chunk"$attrs/>');
        }
        return;
      case PointMode.lines:
        for (var i = 0; i + 1 < n; i += 2) {
          final a = at(i), b = at(i + 1);
          d.write('M${_num(a.dx)} ${_num(a.dy)}L${_num(b.dx)} ${_num(b.dy)}');
        }
      case PointMode.polygon:
        for (var i = 0; i < n; i++) {
          final p = at(i);
          d.write('${i == 0 ? 'M' : 'L'}${_num(p.dx)} ${_num(p.dy)}');
        }
    }
    final cap = pointMode == PointMode.points ? StrokeCap.round : paint.strokeCap;
    _body.write('<path d="$d"${_paint(paint, forceStroke: true, cap: cap)}/>');
  }

  /// Cached pictures cannot be read back; scenes draw directly for SVG.
  @override
  void drawPicture(Picture picture) {}

  /// Laid-out paragraphs cannot be read back; scenes call [drawText] instead.
  @override
  void drawParagraph(Paragraph paragraph, Offset offset) {}

  @override
  void drawImage(Image image, Offset offset, Paint paint) {}

  @override
  void drawImageRect(Image image, Rect src, Rect dst, Paint paint) {}

  @override
  void drawImageNine(Image image, Rect center, Rect dst, Paint paint) {}

  @override
  void drawAtlas(Image atlas, List<RSTransform> transforms, List<Rect> rects, List<Color>? colors,
      BlendMode? blendMode, Rect? cullRect, Paint paint) {}

  @override
  void drawRawAtlas(Image atlas, Float32List rstTransforms, Float32List rects, Int32List? colors, BlendMode? blendMode,
      Rect? cullRect, Paint paint) {}

  @override
  void drawShadow(Path path, Color color, double elevation, bool transparentOccluder) {}

  @override
  void drawVertices(Vertices vertices, BlendMode blendMode, Paint paint) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;

  // ---------------------------------------------------------------- helpers

  /// A blurred halo or a shader has no faithful vector form here; skip it.
  bool _visible(Paint paint) => paint.color.a > 0 && paint.maskFilter == null;

  String _pathData(Path path) {
    final d = StringBuffer();
    for (final metric in path.computeMetrics()) {
      final len = metric.length;
      if (len <= 0) continue;
      final steps = math.max(1, (len * _m.scale / flattenStep).ceil());
      for (var i = 0; i <= steps; i++) {
        final t = metric.getTangentForOffset(len * i / steps);
        if (t == null) continue;
        final p = _m.apply(t.position);
        d.write('${i == 0 ? 'M' : 'L'}${_num(p.dx)} ${_num(p.dy)}');
      }
      if (metric.isClosed) d.write('Z');
    }
    return d.toString();
  }

  String _paint(Paint paint, {bool forceStroke = false, StrokeCap? cap}) {
    if (paint.style == PaintingStyle.fill && !forceStroke) return _fill(paint.color);
    final w = paint.strokeWidth == 0 ? 1.0 : paint.strokeWidth * _m.scale;
    final c = cap ?? paint.strokeCap;
    final capName = switch (c) { StrokeCap.round => 'round', StrokeCap.square => 'square', _ => 'butt' };
    final joinName = switch (paint.strokeJoin) { StrokeJoin.round => 'round', StrokeJoin.bevel => 'bevel', _ => 'miter' };
    final opacity = paint.color.a >= 1 ? '' : ' stroke-opacity="${_num(paint.color.a)}"';
    return ' fill="none" stroke="${_hex(paint.color)}"$opacity stroke-width="${_num(w)}"'
        ' stroke-linecap="$capName" stroke-linejoin="$joinName"';
  }

  static String _fill(Color c) {
    final opacity = c.a >= 1 ? '' : ' fill-opacity="${_num(c.a)}"';
    return ' fill="${_hex(c)}"$opacity';
  }

  static String _hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  /// Two decimals, without trailing zeros: small files that still print sharp.
  static String _num(double v) {
    if (!v.isFinite) return '0';
    final r = (v * 100).round() / 100;
    if (r == r.roundToDouble()) return r.toInt().toString();
    var s = r.toStringAsFixed(2);
    if (s.endsWith('0')) s = s.substring(0, s.length - 1);
    return s;
  }

  static String _escape(String s) =>
      s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
}

class _Frame {
  _Frame(this.matrix, this.groups);
  final _Affine matrix;

  /// SVG groups opened within this frame, closed by its restore.
  int groups;
}

/// A 2D affine map: x' = a·x + c·y + e, y' = b·x + d·y + f.
class _Affine {
  const _Affine(this.a, this.b, this.c, this.d, this.e, this.f);
  static const identity = _Affine(1, 0, 0, 1, 0, 0);
  final double a, b, c, d, e, f;

  _Affine times(_Affine o) => _Affine(
        a * o.a + c * o.b,
        b * o.a + d * o.b,
        a * o.c + c * o.d,
        b * o.c + d * o.d,
        a * o.e + c * o.f + e,
        b * o.e + d * o.f + f,
      );

  Offset apply(Offset p) => Offset(a * p.dx + c * p.dy + e, b * p.dx + d * p.dy + f);

  /// The mean linear scale, for stroke widths and radii.
  double get scale => math.sqrt((a * d - b * c).abs());

  /// Rotation and uniform scale only, so a circle stays a circle.
  bool get isSimilarity => (a - d).abs() < 1e-9 && (b + c).abs() < 1e-9;
}
