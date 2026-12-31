// A short error under a form or beside the button that failed. The icon
// carries the meaning with the words: GlassTheme.danger alone would not, as
// some accents (coral, Imperial Garnet) are close to it.
import 'package:flutter/material.dart';

import '../theme/design_tokens.dart';
import '../theme/glass_theme.dart';
import '../theme/reelish_icons.dart';

class ErrorLine extends StatelessWidget {
  const ErrorLine(this.message, {super.key, this.centered = false, this.style});

  final String message;

  /// Centres the icon and words together, for centred layouts.
  final bool centered;

  /// Size and weight; the colour is always [GlassTheme.dangerText].
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: centered ? MainAxisSize.max : MainAxisSize.min,
    mainAxisAlignment: centered
        ? MainAxisAlignment.center
        : MainAxisAlignment.start,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 1),
        child: Icon(ReelishIcons.error, size: 16, color: GlassTheme.dangerText),
      ),
      const SizedBox(width: AppSpace.xs),
      Flexible(
        child: Text(
          message,
          style: (style ?? const TextStyle()).copyWith(
            color: GlassTheme.dangerText,
          ),
        ),
      ),
    ],
  );
}
