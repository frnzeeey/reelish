import 'package:flutter/material.dart';

import '../../navigation/app_transitions.dart';
import '../../screens/stremio_addons_screen.dart';
import '../../services/stremio_addon_service.dart';
import '../../theme/design_tokens.dart';
import '../../theme/glass_theme.dart';
import '../../theme/reelish_icons.dart';

/// The way from Plugins to the Stremio add-ons, with how many are on and
/// whether one failed. Shared by the phone, TV and Windows Plugins pages.
class StremioAddonsEntry extends StatelessWidget {
  const StremioAddonsEntry({super.key, required this.service});

  final StremioAddonService service;

  String get _summary {
    final addons = service.addons;
    if (service.loadFailed) return 'Your saved add-ons could not be read.';
    if (addons.isEmpty) {
      return 'Add an add-on by its link to search it for streams.';
    }
    if (service.errors.isNotEmpty) {
      return service.errors.length == 1
          ? '1 add-on failed in its last search'
          : '${service.errors.length} add-ons failed in their last search';
    }
    final enabled = addons.where((addon) => addon.enabled).length;
    return '$enabled of ${addons.length} on';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    builder: (context, _) => Material(
      color: GlassTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        side: BorderSide(color: GlassTheme.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          AppPageRoute<void>(
            context: context,
            builder: (_) => StremioAddonsScreen(service: service),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: GlassTheme.primary.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(
                  ReelishIcons.cloud,
                  color: GlassTheme.primary,
                  size: 21,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Stremio add-ons',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: AppTextSize.body,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _summary,
                      style: TextStyle(
                        color: service.errors.isEmpty && !service.loadFailed
                            ? GlassTheme.muted
                            : GlassTheme.warning,
                        fontSize: AppTextSize.caption,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(ReelishIcons.chevronRight, color: GlassTheme.muted),
            ],
          ),
        ),
      ),
    ),
  );
}
