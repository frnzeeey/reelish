import 'package:flutter/material.dart';
import '../theme/reelish_icons.dart';

import '../models/subtitle_addon.dart';
import '../platform/device_capabilities.dart';
import '../services/subtitle_addon_service.dart';
import '../theme/design_tokens.dart';
import '../theme/glass_theme.dart';
import '../widgets/glass_button.dart';
import '../widgets/settings/addon_settings_tile.dart';
import '../widgets/settings/settings_components.dart';
import '../widgets/tv/tv_focus.dart';

/// Stremio subtitle addons the player searches while you watch.
/// OpenSubtitles v3 is preinstalled.
class SubtitleAddonsScreen extends StatefulWidget {
  const SubtitleAddonsScreen({super.key, this.service});

  final SubtitleAddonService? service;

  @override
  State<SubtitleAddonsScreen> createState() => _SubtitleAddonsScreenState();
}

class _SubtitleAddonsScreenState extends State<SubtitleAddonsScreen> {
  late final SubtitleAddonService _service =
      widget.service ?? SubtitleAddonService();
  final _url = TextEditingController();
  List<SubtitleAddon> _addons = const [];
  bool _loading = true;
  bool _installing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final addons = await _service.addons();
    if (mounted) {
      setState(() {
        _addons = addons;
        _loading = false;
      });
    }
  }

  Future<void> _install() async {
    final url = _url.text.trim();
    if (url.isEmpty || _installing) return;
    setState(() {
      _installing = true;
      _error = null;
    });
    try {
      final addon = await _service.install(url);
      _url.clear();
      await _reload();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('${addon.name} added')));
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _remove(SubtitleAddon addon) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${addon.name}?'),
        content: const Text(
          'Its subtitles will no longer appear in the player.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _service.remove(addon);
    await _reload();
  }

  /// The TV keyboard edits the link in a dialog, so the remote is never
  /// trapped in the field.
  Widget _field() => DeviceCapabilities.isTv
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TvTextField(
              value: _url.text,
              hint: 'https://…/manifest.json',
              title: 'Manifest URL',
              icon: ReelishIcons.link,
              keyboardType: TextInputType.url,
              onChanged: (value) => setState(() => _url.text = value),
              onSubmitted: (_) => _install(),
            ),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        )
      : TextField(
          controller: _url,
          keyboardType: TextInputType.url,
          autocorrect: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _install(),
          decoration: InputDecoration(
            hintText: 'https://…/manifest.json',
            labelText: 'Manifest URL',
            errorText: _error,
            fillColor: GlassTheme.elevatedSurface,
          ),
        );

  @override
  Widget build(BuildContext context) => SettingsScaffold(
    title: 'Subtitle addons',
    subtitle: 'Sources searched for subtitles while you watch.',
    icon: ReelishIcons.subtitles,
    children: [
      if (_loading)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 40),
          child: Center(
            child: CircularProgressIndicator(color: GlassTheme.primary),
          ),
        )
      else ...[
        SettingsSection(
          label: 'INSTALLED',
          description:
              'While a title plays, Reelish asks these Stremio subtitle '
              'addons for subtitles. Addons only receive the IMDb id, season '
              'and episode.',
          children: [
            for (final addon in _addons)
              AddonSettingsTile(
                icon: ReelishIcons.subtitles,
                name: addon.name,
                // Host only: configured addon URLs can contain tokens.
                description: Uri.tryParse(addon.manifestUrl)?.host ?? '',
                enabled: addon.enabled,
                onToggle: (enabled) async {
                  await _service.setEnabled(addon, enabled);
                  await _reload();
                },
                onRemove: () => _remove(addon),
              ),
            if (_addons.isEmpty)
              const SettingsTile(
                icon: ReelishIcons.subtitlesOff,
                title: 'No subtitle addons',
                description: 'Add one below to get external subtitles.',
              ),
          ],
        ),
        SettingsSection(
          label: 'ADD AN ADDON',
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _field(),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 50,
                    child: FilledButton.icon(
                      onPressed: _installing ? null : _install,
                      icon: _installing
                          ? const GlassButtonProgress()
                          : const Icon(ReelishIcons.add),
                      label: const Text('Add addon'),
                      style: FilledButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.lg),
                        ),
                        backgroundBuilder: GlassButtonStyle.layer(
                          radius: AppRadius.lg,
                        ),
                        textStyle: const TextStyle(
                          fontFamily: GlassTheme.fontFamily,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (!_addons.any(
              (addon) => addon.id == SubtitleAddon.openSubtitlesV3.id,
            ))
              SettingsTile(
                icon: ReelishIcons.restore,
                title: 'Restore OpenSubtitles v3',
                description: 'Reinstall the default subtitle addon.',
                onTap: _installing
                    ? null
                    : () {
                        _url.text = SubtitleAddon.openSubtitlesV3.manifestUrl;
                        _install();
                      },
              ),
          ],
        ),
      ],
    ],
  );
}
