import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ignosis_sigil_generator/src/engines/kamea_engine.dart';
import 'package:ignosis_sigil_generator/src/models/intent_kernel.dart';
import 'package:ignosis_sigil_generator/src/models/sigil_state.dart';
import 'package:ignosis_sigil_generator/src/services/sigil_print_service.dart';
import 'package:ignosis_sigil_generator/src/services/svg/svg_canvas.dart';
import 'package:ignosis_sigil_generator/src/services/universal_export_service.dart';
import 'package:ignosis_sigil_generator/src/ui/canvas/sigil_canvas.dart';
import 'package:ignosis_sigil_generator/src/ui/canvas/sigil_spec.dart';
import 'package:ignosis_sigil_generator/src/ui/theme/sigil_skins.dart';
import 'package:pdf/widgets.dart' as pw;

SigilSpec _spec(SigilSystem system, {bool inverted = false, String intent = 'I COMMAND RADIANT CLARITY'}) => SigilSpec(
      kernel: IntentKernel.fromText(intent),
      system: system,
      kameaType: PlanetaryKameaType.sol,
      symmetryFolds: 4,
      symmetryGroup: SymmetryGroup.dihedral,
      inverted: inverted,
    );

/// Every opened element is closed, in order.
bool _balanced(String svg) {
  final stack = <String>[];
  for (final m in RegExp(r'<(/?)([a-zA-Z]+)[^>]*?(/?)>').allMatches(svg)) {
    final closing = m.group(1)!.isNotEmpty, selfClosing = m.group(3)!.isNotEmpty;
    if (selfClosing) continue;
    if (closing) {
      if (stack.isEmpty || stack.removeLast() != m.group(2)) return false;
    } else {
      stack.add(m.group(2)!);
    }
  }
  return stack.isEmpty;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skin = SigilSkinTheme.getSkin(SigilSkinId.vellumDraft);

  test('the SVG file is named by prefix and time', () {
    final at = DateTime.fromMillisecondsSinceEpoch(1793078224020);
    expect(UniversalExportService.svgFilename('ignosis_sigil', at), 'ignosis_sigil_1793078224020.svg');
  });

  final cases = <String, SigilSpec>{
    for (final s in SigilSystem.values) s.name: _spec(s),
    'infinite_inverted': _spec(SigilSystem.infinite, inverted: true),
  };

  for (final MapEntry(key: name, value: spec) in cases.entries) {
    test('$name: the settled seal exports as well-formed vector art', () {
      final svg = renderSettledSealSvg(spec, skin);
      expect(svg, startsWith('<svg xmlns="http://www.w3.org/2000/svg"'));
      expect(svg, endsWith('</svg>'));
      expect(_balanced(svg), isTrue);
      // The paper, the guides and the vermilion bind point are always there.
      expect('<circle'.allMatches(svg).length, greaterThanOrEqualTo(3));
      expect(svg, contains('#${(skin.seal.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}'));
      // The seal itself: ink paths beyond the plate.
      expect('<path'.allMatches(svg).length, greaterThan(0), reason: 'no ink in $name');
      expect(svg, isNot(contains('NaN')));
      // Same intent, same sigil: the file is reproducible byte for byte.
      expect(renderSettledSealSvg(spec, skin), svg);
      // A phone can share it: well under a few MB even for 60k-point attractors.
      expect(svg.length, lessThan(4 * 1024 * 1024));
    });
  }

  test('kamea numbers come through as text', () {
    final svg = renderSettledSealSvg(_spec(SigilSystem.kamea), skin);
    expect(svg, contains('<text'));
  });

  test('the vector seal lays out in the PDF burn sheet', () async {
    final font = await SigilPrintService.sealLetteringFont();
    for (final spec in cases.values) {
      final doc = pw.Document()
        ..addPage(pw.Page(
            build: (_) => pw.SvgImage(
                svg: renderSettledSealSvg(spec, skin), width: 280, height: 280, customFontLookup: (_, __, ___) => font)));
      final bytes = await doc.save();
      expect(bytes.length, greaterThan(1000));
    }
  });

  group('SvgCanvas', () {
    test('applies transforms to geometry and stroke width', () {
      final c = SvgCanvas(const Size(100, 100))
        ..translate(10, 20)
        ..scale(2)
        ..drawCircle(const Offset(5, 5), 3, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0xFF112233));
      final svg = c.toSvg();
      expect(svg, contains('<circle cx="20" cy="30" r="6" fill="none" stroke="#112233" stroke-width="3"'));
    });

    test('save and restore undo a transform; layers carry their opacity', () {
      final c = SvgCanvas(const Size(10, 10))
        ..save()
        ..translate(5, 5)
        ..restore()
        ..saveLayer(null, Paint()..color = const Color.fromRGBO(0, 0, 0, 0.5))
        ..drawLine(Offset.zero, const Offset(1, 0), Paint()..color = const Color(0xFF000000))
        ..restore();
      final svg = c.toSvg();
      expect(svg, contains('<g opacity="0.5"><line x1="0" y1="0" x2="1" y2="0"'));
      expect(_balanced(svg), isTrue);
    });

    test('blurred halos are left out rather than drawn as hard shapes', () {
      final c = SvgCanvas(const Size(10, 10))
        ..drawCircle(const Offset(5, 5), 2, Paint()..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
      expect(c.toSvg(), isNot(contains('<circle')));
    });

    test('a clip without a save is still closed', () {
      final c = SvgCanvas(const Size(10, 10))..clipRect(const Rect.fromLTWH(0, 0, 5, 5));
      final svg = c.toSvg();
      expect(svg, contains('<clipPath id="c0">'));
      expect(_balanced(svg), isTrue);
    });
  });
}
