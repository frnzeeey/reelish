import 'package:flutter/material.dart';
import '../theme/reelish_icons.dart';

import '../models/provider_plugin.dart';
import '../services/plugin_library_repository.dart';
import '../services/provider_plugin_service.dart';
import '../services/stremio_addon_service.dart';
import '../theme/design_tokens.dart';
import '../theme/glass_theme.dart';
import '../widgets/plugin_manager/plugin_transparency.dart';
import '../widgets/plugin_manager/stremio_addons_entry.dart';
import '../widgets/provider_installer_modal.dart';
import 'plugin_collection_screen.dart';
import 'plugin_library_screen.dart';

class PluginsScreen extends StatelessWidget {
  const PluginsScreen({
    super.key,
    required this.pluginService,
    required this.pluginLibrary,
    required this.stremioAddons,
  });

  final ProviderPluginService pluginService;
  final PluginLibraryRepository pluginLibrary;
  final StremioAddonService stremioAddons;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: pluginService,
    builder: (context, _) {
      final plugins = pluginService.repositories
          .expand((repo) => repo.plugins)
          .toList();
      final enabledCount = plugins.where((plugin) => plugin.enabled).length;
      void install() => ProviderInstallerModal.show(context, pluginService);
      void browse() => PluginLibraryScreen.open(
        context,
        repository: pluginLibrary,
        pluginService: pluginService,
      );
      return Scaffold(
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 126),
          children: [
            _PluginsHeader(
              onRefresh: () => pluginService.load(),
              onPaste: install,
            ),
            const SizedBox(height: 18),
            _PluginsHero(
              repositoryCount: pluginService.repositories.length,
              providerCount: plugins.length,
              enabledCount: enabledCount,
            ),
            const SizedBox(height: 12),
            // With nothing installed the empty state below offers it.
            if (pluginService.repositories.isNotEmpty)
              _LibraryEntry(onTap: browse),
            const SizedBox(height: 24),
            _SectionHeading(
              title: 'Your collections',
              detail: pluginService.repositories.isEmpty
                  ? 'Add one to get started'
                  : '${pluginService.repositories.length} installed',
            ),
            const SizedBox(height: 12),
            if (pluginService.repositories.isEmpty)
              _EmptyPlugins(onInstall: install, onBrowse: browse)
            else ...[
              if (enabledCount == 0) ...[
                const SizedBox(height: 12),
                const _NoticeCard(
                  title: 'All providers are switched off',
                  message:
                      'Enable at least one provider below before searching for a stream.',
                ),
                const SizedBox(height: 12),
              ],
              for (final repository in pluginService.repositories)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _RepositoryCard(
                    key: ValueKey(repository.url),
                    repository: repository,
                    service: pluginService,
                    library: pluginLibrary,
                  ),
                ),
            ],
            const SizedBox(height: 14),
            StremioAddonsEntry(service: stremioAddons),
            if (pluginService.errors.isNotEmpty ||
                pluginService.pendingScriptUpdates.isNotEmpty) ...[
              const SizedBox(height: 14),
              _SectionHeading(
                title: 'Needs attention',
                detail: switch (pluginService.errors.length +
                    pluginService.pendingScriptUpdates.length) {
                  1 => '1 issue',
                  final count => '$count issues',
                },
              ),
              const SizedBox(height: 12),
              for (final update in pluginService.pendingScriptUpdates.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: _RepositoryError(
                    name:
                        pluginService.repositories
                            .where((repo) => repo.url == update.key)
                            .firstOrNull
                            ?.name ??
                        update.key,
                    message: update.value.length == 1
                        ? 'A provider was added or changed its code. It is paused until you allow it. Only allow it if you trust this collection.'
                        : '${update.value.length} providers were added or changed their code. They are paused until you allow them. Only allow it if you trust this collection.',
                    onApprove: () =>
                        pluginService.approveScriptUpdates(update.key),
                  ),
                ),
              for (final error in pluginService.errors.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: pluginService.failedRepositoryUrls.contains(error.key)
                      ? _RepositoryError(
                          name: error.key,
                          message: error.value,
                          onRetry: () => pluginService.load(),
                          onRemove: () => _confirmRemoveFailed(
                            context,
                            pluginService,
                            error.key,
                          ),
                        )
                      : _RepositoryError(
                          name: error.key,
                          message: error.value,
                          onDismiss: () =>
                              pluginService.dismissError(error.key),
                        ),
                ),
            ],
          ],
        ),
      );
    },
  );
}

class _PluginsHeader extends StatelessWidget {
  const _PluginsHeader({required this.onRefresh, required this.onPaste});

  final VoidCallback onRefresh;
  final VoidCallback onPaste;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'PERSONALIZE PLAYBACK',
              style: TextStyle(
                color: GlassTheme.primary,
                fontSize: AppTextSize.micro,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.7,
              ),
            ),
            const SizedBox(height: 5),
            const Text(
              'Plugins',
              style: TextStyle(
                fontSize: 30,
                height: 1.05,
                fontWeight: FontWeight.w800,
                letterSpacing: -.8,
              ),
            ),
          ],
        ),
      ),
      // Same circular shape as Refresh, in neutral white, so the pair reads
      // as one group with Refresh as the primary action.
      IconButton.filledTonal(
        tooltip: 'Add by link',
        onPressed: onPaste,
        style: IconButton.styleFrom(
          foregroundColor: GlassTheme.textPrimary,
          backgroundColor: GlassTheme.textPrimary.withValues(alpha: .07),
        ),
        icon: const Icon(ReelishIcons.linkAdd),
      ),
      const SizedBox(width: 4),
      IconButton.filledTonal(
        tooltip: 'Refresh collections',
        onPressed: onRefresh,
        style: IconButton.styleFrom(
          foregroundColor: GlassTheme.primary,
          backgroundColor: GlassTheme.primary.withValues(alpha: .1),
        ),
        icon: const Icon(ReelishIcons.refresh),
      ),
    ],
  );
}

class _PluginsHero extends StatelessWidget {
  const _PluginsHero({
    required this.repositoryCount,
    required this.providerCount,
    required this.enabledCount,
  });

  final int repositoryCount;
  final int providerCount;
  final int enabledCount;

  @override
  Widget build(BuildContext context) => Container(
    // The card clips its decorative circle to its own rounded shape. Inside
    // the padding, the Stack cut it off with a hard rectangle.
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(AppRadius.xxl),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          GlassTheme.primary.withValues(alpha: .24),
          const Color(0xFF191923),
          const Color(0xFF121219),
        ],
      ),
      border: Border.all(color: GlassTheme.primary.withValues(alpha: .2)),
    ),
    child: Stack(
      children: [
        Positioned(
          right: -6,
          top: -14,
          child: Container(
            width: 142,
            height: 142,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: GlassTheme.primary.withValues(alpha: .08),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: GlassTheme.primary.withValues(alpha: .16),
                      borderRadius: BorderRadius.circular(AppRadius.card),
                    ),
                    child: Icon(ReelishIcons.hub, color: GlassTheme.primary),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'SOURCE OVERVIEW',
                          style: TextStyle(
                            color: GlassTheme.muted,
                            fontSize: AppTextSize.micro,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.4,
                          ),
                        ),
                        SizedBox(height: 3),
                        Text(
                          'Your sources',
                          style: TextStyle(
                            fontSize: AppTextSize.titleLarge,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(ReelishIcons.bolt, color: GlassTheme.primary, size: 22),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                'Choose which trusted providers Reelish can search when you press play.',
                style: TextStyle(
                  color: GlassTheme.textPrimary.withValues(alpha: .7),
                  height: 1.4,
                  fontSize: AppTextSize.label,
                ),
              ),
              const SizedBox(height: 17),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _MetricPill(value: '$enabledCount', label: 'active'),
                  _MetricPill(value: '$providerCount', label: 'providers'),
                  _MetricPill(
                    value: '$repositoryCount',
                    label: repositoryCount == 1 ? 'collection' : 'collections',
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _MetricPill extends StatelessWidget {
  const _MetricPill({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
    decoration: BoxDecoration(
      color: GlassTheme.textPrimary.withValues(alpha: .06),
      borderRadius: BorderRadius.circular(AppRadius.md),
      border: Border.all(color: GlassTheme.textPrimary.withValues(alpha: .07)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: TextStyle(
            color: GlassTheme.primary,
            fontSize: AppTextSize.label,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            color: GlassTheme.textPrimary.withValues(alpha: .7),
            fontSize: AppTextSize.micro,
          ),
        ),
      ],
    ),
  );
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title, required this.detail});

  final String title;
  final String detail;

  @override
  // The detail sits under the title, as in the Library tab, so neither
  // wraps awkwardly beside the other on narrow phones.
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: const TextStyle(
          fontSize: AppTextSize.title,
          fontWeight: FontWeight.w800,
        ),
      ),
      const SizedBox(height: 3),
      Text(
        detail,
        style: TextStyle(
          color: GlassTheme.muted,
          fontSize: AppTextSize.caption,
        ),
      ),
    ],
  );
}

/// Opens the community Plugin Library.
class _LibraryEntry extends StatelessWidget {
  const _LibraryEntry({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: GlassTheme.surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.xl),
      side: BorderSide(color: GlassTheme.border),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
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
                ReelishIcons.store,
                color: GlassTheme.primary,
                size: 21,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Browse Reelish Plugins',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: AppTextSize.body,
                    ),
                  ),
                  SizedBox(height: 3),
                  Text(
                    'Discover community providers and add them from the catalog.',
                    style: TextStyle(
                      color: GlassTheme.muted,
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
  );
}

class _EmptyPlugins extends StatelessWidget {
  const _EmptyPlugins({required this.onInstall, required this.onBrowse});

  final VoidCallback onInstall;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(22, 26, 22, 22),
    decoration: BoxDecoration(
      color: GlassTheme.surface,
      borderRadius: BorderRadius.circular(AppRadius.xl),
      border: Border.all(color: GlassTheme.border),
    ),
    child: Column(
      children: [
        Container(
          width: 62,
          height: 62,
          decoration: BoxDecoration(
            color: GlassTheme.primary.withValues(alpha: .12),
            shape: BoxShape.circle,
          ),
          child: Icon(ReelishIcons.explore, color: GlassTheme.primary),
        ),
        const SizedBox(height: 14),
        const Text(
          'Add your first collection',
          style: TextStyle(
            fontSize: AppTextSize.bodyLarge,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 7),
        Text(
          'Collections give Reelish places to look for streams. Browse the library or add one by its link. You can turn each provider on or off at any time.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: GlassTheme.muted,
            height: 1.45,
            fontSize: AppTextSize.label,
          ),
        ),
        const SizedBox(height: 18),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 10,
          runSpacing: 10,
          children: [
            FilledButton.icon(
              onPressed: onBrowse,
              icon: const Icon(ReelishIcons.store),
              label: const Text('Browse the library'),
            ),
            OutlinedButton.icon(
              onPressed: onInstall,
              icon: const Icon(ReelishIcons.add),
              label: const Text('Add by link'),
            ),
          ],
        ),
      ],
    ),
  );
}

class _RepositoryCard extends StatefulWidget {
  const _RepositoryCard({
    super.key,
    required this.repository,
    required this.service,
    required this.library,
  });

  final ProviderRepository repository;
  final ProviderPluginService service;
  final PluginLibraryRepository library;

  @override
  State<_RepositoryCard> createState() => _RepositoryCardState();
}

class _RepositoryCardState extends State<_RepositoryCard> {
  bool _expanded = false;

  Future<void> _confirmRemove() async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove collection?'),
        content: Text(
          'Providers from ${widget.repository.name} will no longer be available.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (remove == true) await widget.service.remove(widget.repository);
  }

  @override
  Widget build(BuildContext context) {
    final repository = widget.repository;
    final enabledCount = repository.plugins
        .where((plugin) => plugin.enabled)
        .length;
    return AnimatedContainer(
      duration: AppMotion.resolve(context, AppMotion.hover),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: GlassTheme.surface,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        border: Border.all(
          color: _expanded
              ? GlassTheme.primary.withValues(alpha: .28)
              : GlassTheme.border,
        ),
      ),
      // The tiles' ink paints on this Material, above the card colour.
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            ListTile(
              onTap: () => setState(() => _expanded = !_expanded),
              contentPadding: const EdgeInsets.fromLTRB(14, 5, 8, 5),
              leading: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: GlassTheme.primary.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(
                  ReelishIcons.server,
                  color: GlassTheme.primary,
                  size: 21,
                ),
              ),
              title: Text(
                repository.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: AppTextSize.bodySmall,
                ),
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '$enabledCount of ${repository.plugins.length} providers active',
                  style: TextStyle(
                    color: GlassTheme.muted,
                    fontSize: AppTextSize.micro,
                  ),
                ),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip:
                        widget.service.pendingScriptUpdates.containsKey(
                          repository.url,
                        )
                        ? 'Manage collection (new code to review)'
                        : 'Manage collection',
                    onPressed: () => PluginCollectionScreen.open(
                      context,
                      repositoryUrl: repository.url,
                      pluginService: widget.service,
                      pluginLibrary: widget.library,
                    ),
                    icon: Badge(
                      isLabelVisible: widget.service.pendingScriptUpdates
                          .containsKey(repository.url),
                      backgroundColor: GlassTheme.warning,
                      smallSize: 8,
                      child: const Icon(ReelishIcons.tune, size: 20),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove collection',
                    onPressed: _confirmRemove,
                    icon: const Icon(ReelishIcons.trash, size: 20),
                  ),
                  AnimatedRotation(
                    turns: _expanded ? .5 : 0,
                    duration: AppMotion.resolve(context, AppMotion.hover),
                    child: const Icon(ReelishIcons.chevronDown),
                  ),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            AnimatedCrossFade(
              duration: AppMotion.resolve(context, AppMotion.hover),
              crossFadeState: _expanded
                  ? CrossFadeState.showSecond
                  : CrossFadeState.showFirst,
              firstChild: const SizedBox(width: double.infinity),
              secondChild: Column(
                children: [
                  Divider(height: 1, color: GlassTheme.border),
                  for (
                    var index = 0;
                    index < repository.plugins.length;
                    index++
                  )
                    _ProviderTile(
                      plugin: repository.plugins[index],
                      // Asks first before switching on a provider its
                      // author disables on this device.
                      onChanged: (enabled) => setProviderEnabled(
                        context,
                        service: widget.service,
                        repository: repository,
                        plugin: repository.plugins[index],
                        enabled: enabled,
                      ),
                      showDivider: index < repository.plugins.length - 1,
                    ),
                  if (repository.plugins.isEmpty)
                    Padding(
                      padding: EdgeInsets.all(18),
                      child: Text(
                        'This collection has no valid providers.',
                        style: TextStyle(
                          color: GlassTheme.muted,
                          fontSize: AppTextSize.label,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProviderTile extends StatelessWidget {
  const _ProviderTile({
    required this.plugin,
    required this.onChanged,
    required this.showDivider,
  });

  final ProviderPlugin plugin;
  final ValueChanged<bool> onChanged;
  final bool showDivider;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 11, 12, 11),
        child: Row(
          children: [
            Icon(
              plugin.enabled
                  ? ReelishIcons.filled(
                      plugin.enabled
                          ? ReelishIcons.checkCircle
                          : ReelishIcons.radioOff,
                    )
                  : (plugin.enabled
                        ? ReelishIcons.checkCircle
                        : ReelishIcons.radioOff),
              color: plugin.enabled ? GlassTheme.primary : GlassTheme.disabled,
              size: 17,
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    plugin.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: AppTextSize.label,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (plugin.description.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      plugin.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: GlassTheme.muted,
                        fontSize: AppTextSize.micro,
                        height: 1.3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch.adaptive(
              value: plugin.enabled,
              onChanged: onChanged,
              activeTrackColor: GlassTheme.primary.withValues(alpha: .6),
              activeThumbColor: GlassTheme.primary,
            ),
          ],
        ),
      ),
      if (showDivider)
        Padding(
          padding: const EdgeInsets.only(left: 43),
          child: Divider(height: 1, color: GlassTheme.border),
        ),
    ],
  );
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: GlassTheme.warning.withValues(alpha: .08),
      borderRadius: BorderRadius.circular(AppRadius.lg),
      border: Border.all(color: GlassTheme.warning.withValues(alpha: .2)),
    ),
    child: Row(
      children: [
        const Icon(ReelishIcons.power, color: GlassTheme.warning, size: 20),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: GlassTheme.warning,
                  fontWeight: FontWeight.w700,
                  fontSize: AppTextSize.label,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                message,
                style: TextStyle(
                  color: GlassTheme.muted,
                  fontSize: AppTextSize.micro,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// Removing an unreachable repository is permanent, so it is confirmed: the
/// usual cause is a missing connection, not a broken repository.
Future<void> _confirmRemoveFailed(
  BuildContext context,
  ProviderPluginService service,
  String url,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Remove collection?'),
      content: Text(
        'This uninstalls $url. If it failed only because you are offline, '
        'use Retry instead.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('Remove'),
        ),
      ],
    ),
  );
  if (confirmed == true) await service.removeFailed(url);
}

/// A repository that did not load ([onRetry] and [onRemove]), provider code
/// waiting for approval ([onApprove]) or a provider lookup error
/// ([onDismiss]).
class _RepositoryError extends StatelessWidget {
  const _RepositoryError({
    required this.name,
    required this.message,
    this.onDismiss,
    this.onRetry,
    this.onRemove,
    this.onApprove,
  });

  final String name;
  final String message;
  final VoidCallback? onDismiss;
  final VoidCallback? onRetry;
  final VoidCallback? onRemove;
  final VoidCallback? onApprove;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
    decoration: BoxDecoration(
      color: GlassTheme.warning.withValues(alpha: .07),
      borderRadius: BorderRadius.circular(AppRadius.lg),
      border: Border.all(color: GlassTheme.warning.withValues(alpha: .18)),
    ),
    child: Row(
      children: [
        const Icon(ReelishIcons.warning, color: GlassTheme.warning, size: 20),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: AppTextSize.caption,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: GlassTheme.muted,
                  fontSize: AppTextSize.micro,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
        if (onApprove != null)
          TextButton(onPressed: onApprove, child: const Text('Allow update')),
        if (onRetry != null)
          IconButton(
            tooltip: 'Retry',
            visualDensity: VisualDensity.compact,
            onPressed: onRetry,
            icon: const Icon(ReelishIcons.refresh, size: 18),
          ),
        if (onRemove != null)
          IconButton(
            tooltip: 'Remove collection',
            onPressed: onRemove,
            icon: const Icon(ReelishIcons.trash, size: 18),
          ),
        if (onDismiss != null)
          IconButton(
            tooltip: 'Dismiss',
            visualDensity: VisualDensity.compact,
            onPressed: onDismiss,
            icon: const Icon(ReelishIcons.close, size: 18),
          ),
      ],
    ),
  );
}
