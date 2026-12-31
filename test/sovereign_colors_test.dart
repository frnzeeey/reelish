import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onfeed/src/theme/sovereign_colors.dart';

void main() {
  // The Sovereign Crest (launcher icon, launch screen) is drawn by a script
  // with its own copy of the palette, so the two must not drift apart.
  test('the crest script draws in the app\'s Sovereign palette', () {
    final script = File(
      'tool/branding/sovereign_shared.mjs',
    ).readAsStringSync();
    const palette = {
      'background': SovereignColors.background,
      'garnet': SovereignColors.garnet,
      'garnetLight': SovereignColors.garnetLight,
      'garnetDeep': SovereignColors.garnetDeep,
      'wine': SovereignColors.wine,
      'wineDeep': SovereignColors.wineDeep,
      'platinum': SovereignColors.platinum,
      'platinumLight': SovereignColors.platinumLight,
      'platinumShade': SovereignColors.platinumShade,
    };
    for (final MapEntry(key: name, value: color) in palette.entries) {
      final hex = RegExp(
        '\\b$name: \'#([0-9A-F]{6})\'',
      ).firstMatch(script)?.group(1);
      expect(hex, isNotNull, reason: name);
      expect(
        Color(0xFF000000 | int.parse(hex!, radix: 16)),
        color,
        reason: name,
      );
    }
  });
}
