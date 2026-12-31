// Imperial Garnet: the one palette of the Founder's Sovereign treatments. The
// Sovereign Edition theme (supporter_themes.dart), the Sovereign profile card
// and laurel, the Sovereign avatar frame, the Founder badge's Sovereign finish
// and the Founder Collection's mark all take their colours from here. The
// Sovereign Crest (launcher icon and launch screen) is artwork drawn in the
// same colours by tool/branding/generate_sovereign_crest.mjs: after a change
// here, change sovereign_shared.mjs beside it and run it again.
import 'package:flutter/material.dart';

/// Garnet lacquer and pale platinum on near-black wine. Garnet is for
/// interaction, platinum for fine marks and metal, wine only for light.
abstract final class SovereignColors {
  /// The page, and the darkest colour of every Sovereign treatment.
  static const background = Color(0xFF100B10);
  static const surface = Color(0xFF1A121A);
  static const raised = Color(0xFF261922);

  static const text = Color(0xFFF4EDF1);
  static const textSecondary = Color(0xFFB9A8B2);

  /// The accent. Light enough to read as text on its own tint (a selected
  /// chip on a card), where a deeper garnet falls under AA.
  static const garnet = Color(0xFFE47C88);

  /// Garnet's lighter partner: selected and focused states. Still garnet, so
  /// it is never mistaken for ordinary text, as platinum would be.
  static const garnetLight = Color(0xFFEE9BA4);

  /// Gradient ends and lacquer. Too dark for text on the page (3.5 : 1).
  static const garnetDeep = Color(0xFFA9475B);

  /// The soft light on pages and cards.
  static const wine = Color(0xFF713447);

  /// Between [background] and the lacquer, so the blend never bands.
  static const wineDeep = Color(0xFF421D2B);

  /// Hairlines, the laurel and crown, and lettering on the card.
  static const platinum = Color(0xFFE5D7D9);
  static const platinumLight = Color(0xFFFFF9FA);
  static const platinumShade = Color(0xFFA08C92);

  /// Platinum lit from the upper left.
  static const metal = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [platinumLight, platinum, platinumShade, platinum],
    stops: [0, .4, .75, 1],
  );
}
