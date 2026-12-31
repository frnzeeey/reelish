import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/stremio_addon.dart';
import '../platform/device_capabilities.dart';
import '../services/stremio_addon_service.dart';
import '../theme/design_tokens.dart';
import '../theme/glass_theme.dart';
import '../theme/reelish_icons.dart';
import '../widgets/glass_button.dart';
import '../widgets/settings/settings_components.dart';
import '../widgets/tv/tv_focus.dart';

/// Installs and manages the Stremio add-ons searched for streams, on every
/// interface. Opened from Plugins.
class StremioAddonsScreen extends StatefulWidget {
  const StremioAddonsScreen({super.key, required this.service});

  final StremioAddonService service;

  @override
  State<StremioAddonsScreen> createState() => _StremioAddonsScreenState();
}

class _StremioAddonsScreenState extends State<StremioAddonsScreen> {
  final _url = TextEditingController();
  late bool _loading;
  bool _installing = false;
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loading = widget.service.addons.isEmpty;
    widget.service.load().whenComplete(() {
      if (mounted) setState(() => _loading = false);
    });
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  // Replaces the notice before it, so an answer never waits for it.
  void _note(String message) => ScaffoldMessenger.of(context)
    ..removeCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!mounted || text == null) return;
    setState(() {
      _url.text = text.trim();
      _error = null;
    });
  }

  Future<void> _install() async {
    if (_installing) return;
    if (_url.text.trim().isEmpty) {
      setState(() => _error = 'Enter the add-on’s manifest link.');
      return;
    }
    setState(() {
      _installing = true;
      _error = null;
    });
    try {
      final addon = await widget.service.install(_url.text);
      if (!mounted) return;
      _url.clear();
      _note('${addon.displayName} added');
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'The add-on could not be added.');
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  Future<void> _apply(Future<void> change) async {
    try {
      await change;
    } on FormatException catch (error) {
      if (mounted) _note(error.message);
    }
  }

  Future<void> _refresh() async {
    setState(() => _refreshing = true);
    String message;
    try {
      final (:updated, :failed) = await widget.service.refresh();
      message = [
        if (updated > 0)
          updated == 1 ? '1 add-on updated.' : '$updated add-ons updated.',
        if (failed > 0)
          failed == 1
              ? '1 add-on could not be checked.'
              : '$failed add-ons could not be checked.',
      ].join(' ');
      if (message.isEmpty) message = 'Your add-ons are up to date.';
    } on FormatException catch (error) {
      message = error.message;
    }
    if (!mounted) return;
    setState(() => _refreshing = false);
    _note(message);
  }

  Future<void> _remove(StremioAddon addon) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${addon.displayName}?'),
        content: const Text(
          'Reelish will stop searching it, and forgets its link and any '
          'setup in it.',
        ),
        actions: [
          TextButton(
            autofocus: true,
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
    if (confirmed == true) await _apply(widget.service.remove(addon));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.service,
    builder: (context, _) => SettingsScaffold(
      title: 'Stremio add-ons',
      subtitle: 'Online services searched for streams when you press Play.',
      icon: ReelishIcons.cloud,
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
                'Add-ons are run by third parties. They receive the title’s '
                'IMDb or TMDB ID, the season and episode, and your IP address. '
                'Add only ones you trust.',
            children: [
              if (widget.service.loadFailed)
                const SettingsTile(
                  icon: ReelishIcons.warning,
                  title: 'Saved add-ons could not be read',
                  description: 'Restart Reelish and try again.',
                )
              else if (widget.service.addons.isEmpty)
                const SettingsTile(
                  icon: ReelishIcons.cloud,
                  title: 'No Stremio add-ons',
                  description: 'Add one below by its manifest link.',
                ),
              for (final addon in widget.service.addons)
                _AddonTile(
                  addon: addon,
                  error: widget.service.errors[addon.sourceId],
                  onToggle: (enabled) =>
                      _apply(widget.service.setEnabled(addon, enabled)),
                  onRemove: () => _remove(addon),
                ),
              if (widget.service.addons.isNotEmpty)
                SettingsTile(
                  icon: ReelishIcons.refresh,
                  title: 'Check for updates',
                  description:
                      'Reads each add-on’s manifest again. Reelish also does '
                      'this once a day.',
                  enabled: !_refreshing,
                  showChevron: false,
                  onTap: _refresh,
                ),
            ],
          ),
          SettingsSection(
            label: 'ADD AN ADD-ON',
            description:
                'Reelish uses add-ons for movie and series streams only, over '
                'HTTPS. Their catalogs, IPFS add-ons and add-ons on your own '
                'network are not supported. Subtitle add-ons have their own '
                'page in Settings.',
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: _field()),
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: 'Paste from clipboard',
                          onPressed: _installing ? null : _paste,
                          icon: const Icon(ReelishIcons.paste),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 50,
                      child: FilledButton.icon(
                        onPressed: _installing ? null : _install,
                        icon: _installing
                            ? const GlassButtonProgress()
                            : const Icon(ReelishIcons.add),
                        label: const Text('Add add-on'),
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
            ],
          ),
        ],
      ],
    ),
  );

  /// The TV keyboard edits the link in a dialog, so the remote is never
  /// trapped in the field.
  Widget _field() => DeviceCapabilities.isTv
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TvTextField(
              value: _url.text,
              hint: 'https://…/manifest.json',
              title: 'Manifest link',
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
          // A configured link can hold a token: keep it out of the
          // keyboard's suggestions.
          enableSuggestions: false,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _install(),
          decoration: InputDecoration(
            hintText: 'https://…/manifest.json',
            labelText: 'Manifest link',
            errorText: _error,
            errorMaxLines: 4,
            fillColor: GlassTheme.elevatedSurface,
          ),
        );
}

class _AddonTile extends StatelessWidget {
  const _AddonTile({
    required this.addon,
    required this.error,
    required this.onToggle,
    required this.onRemove,
  });

  final StremioAddon addon;
  final String? error;
  final ValueChanged<bool> onToggle;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => SettingsTile(
    icon: error == null ? ReelishIcons.cloud : ReelishIcons.warning,
    title: addon.displayName,
    // The host only: the rest of the link can hold tokens.
    description: [
      [
        addon.host,
        if (addon.version.isNotEmpty) 'v${addon.version}',
      ].join(' · '),
      ?error,
    ].join('\n'),
    mergeSemantics: false,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: 'Search ${addon.displayName}',
          child: Switch.adaptive(value: addon.enabled, onChanged: onToggle),
        ),
        IconButton(
          tooltip: 'Remove ${addon.displayName}',
          onPressed: onRemove,
          icon: const Icon(ReelishIcons.trash),
        ),
      ],
    ),
  );
}
