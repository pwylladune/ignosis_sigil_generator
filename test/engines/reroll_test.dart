import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ignosis_sigil_generator/main.dart';
import 'package:ignosis_sigil_generator/src/engines/chladni_engine.dart';
import 'package:ignosis_sigil_generator/src/engines/cyber_chaos_engine.dart';
import 'package:ignosis_sigil_generator/src/engines/infinite_engine.dart';
import 'package:ignosis_sigil_generator/src/models/intent_kernel.dart';
import 'package:ignosis_sigil_generator/src/models/sigil_state.dart';
import 'package:ignosis_sigil_generator/src/ui/canvas/sigil_canvas.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final kernel = IntentKernel.fromText('I COMMAND RADIANT CLARITY');

  test('variant 0 is the intent itself, so existing seals never change', () {
    expect(variantText('ICOMMAND', 0), 'ICOMMAND');
    expect(variantText('ICOMMAND', 3), 'ICOMMAND#3');
  });

  test('only the hash-seeded systems re-roll', () {
    expect(SigilSystem.values.where((s) => s.rerolls).toSet(),
        {SigilSystem.cyberChaos, SigilSystem.chladni, SigilSystem.infinite});
  });

  test('Cyber Chaos: each re-roll is another attractor, and the same every time', () {
    final (p0, _) = CyberChaosEngine.seed(kernel);
    final (p1, _) = CyberChaosEngine.seed(kernel, variant: 1);
    final (p1again, _) = CyberChaosEngine.seed(kernel, variant: 1);
    expect((p1.a, p1.b, p1.c, p1.d), isNot((p0.a, p0.b, p0.c, p0.d)));
    expect((p1again.a, p1again.b, p1again.c, p1again.d), (p1.a, p1.b, p1.c, p1.d));
    expect(p1.isChaotic, isTrue);
  });

  test('The Infinite: each re-roll is another c on the edge of the set', () {
    final c0 = JuliaParams.fromKernel(kernel);
    final c1 = JuliaParams.fromKernel(kernel, variant: 1);
    expect(c1.toString(), isNot(c0.toString()));
    expect(JuliaParams.fromKernel(kernel, variant: 1).toString(), c1.toString());
  });

  test('Chladni: re-rolls reach other plate modes', () {
    final modes = {
      for (var v = 0; v < 12; v++)
        (ChladniMode.fromKernel(kernel, variant: v).n, ChladniMode.fromKernel(kernel, variant: v).m,
            ChladniMode.fromKernel(kernel, variant: v).sign)
    };
    expect(modes.length, greaterThan(4));
    final a = ChladniEngine().build(kernel, const Size(400, 400), variant: 2);
    final b = ChladniEngine().build(kernel, const Size(400, 400), variant: 2);
    expect(a.mode.n, b.mode.n);
    expect(a.mode.m, b.mode.m);
  });

  testWidgets('the studio offers RE-ROLL on Cyber Chaos, and ORIGINAL returns to the first seal', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const IgnosisApp());
    await tester.enterText(find.byType(TextField), 'I COMMAND RADIANT CLARITY');
    await tester.pump(const Duration(milliseconds: 400));
    // Circumlocution, the default, is a traditional construction: no re-roll.
    expect(find.text('RE-ROLL'), findsNothing);

    final chaos = find.widgetWithText(ChoiceChip, 'Cyber Chaos');
    await tester.ensureVisible(chaos);
    await tester.tap(chaos);
    await tester.pump(const Duration(milliseconds: 50));
    final reroll = find.text('RE-ROLL');
    expect(reroll, findsOneWidget);
    final first = tester.widget<SigilCanvas>(find.byType(SigilCanvas)).spec;

    await tester.ensureVisible(reroll);
    await tester.tap(reroll);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('RE-ROLL · 2'), findsOneWidget);
    final second = tester.widget<SigilCanvas>(find.byType(SigilCanvas)).spec;
    expect(second.variant, 1);
    expect(second, isNot(first));

    final original = find.text('ORIGINAL');
    await tester.ensureVisible(original);
    await tester.tap(original);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.widget<SigilCanvas>(find.byType(SigilCanvas)).spec, first);

    // A new intent starts from its own seal.
    await tester.tap(find.text('RE-ROLL'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.enterText(find.byType(TextField), 'I STAND WITH STRENGTH');
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widget<SigilCanvas>(find.byType(SigilCanvas)).spec.variant, 0);
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 30));
  });
}
