import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onfeed/src/theme/glass_theme.dart';
import 'package:onfeed/src/theme/reelish_icons.dart';
import 'package:onfeed/src/widgets/count_badge.dart';
import 'package:onfeed/src/widgets/error_line.dart';

void main() {
  Widget app(Widget child) => MaterialApp(
    theme: GlassTheme.dark,
    home: Scaffold(body: Center(child: child)),
  );

  testWidgets('an error is an icon and words, not its colour alone', (
    tester,
  ) async {
    for (final centered in [false, true]) {
      await tester.pumpWidget(
        app(
          SizedBox(
            width: 200,
            // Long enough to wrap: it must not overflow a narrow form.
            child: ErrorLine(
              'That code is not right. Check it and try again.',
              centered: centered,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byIcon(ReelishIcons.error), findsOneWidget);
      final words = tester.widget<Text>(find.textContaining('That code'));
      expect(words.style!.color, GlassTheme.dangerText);
      expect(words.style!.fontSize, 12);
    }
  });

  testWidgets('a count reads on the accent, and inverted on the page', (
    tester,
  ) async {
    for (final inverted in [false, true]) {
      await tester.pumpWidget(
        app(
          CountBadge(
            count: 3,
            inverted: inverted,
            child: const Icon(ReelishIcons.play),
          ),
        ),
      );
      final badge = tester.widget<Badge>(find.byType(Badge));
      expect(
        badge.textColor,
        inverted ? GlassTheme.primary : GlassTheme.onPrimary,
      );
      expect(badge.textColor, isNot(Colors.white));
    }
  });
}
