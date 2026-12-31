import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import '../theme/reelish_icons.dart';

import '../models/media_item.dart';
import '../services/paged_feed_controller.dart';
import '../theme/design_tokens.dart';
import '../theme/glass_theme.dart';
import '../widgets/poster_image.dart';
import '../widgets/artwork_image.dart';

/// Sizes for the Windows interface, derived from the space available rather
/// than the screen, so every window size from 960 px to 4K fills cleanly.
abstract final class DesktopMetrics {
  static const gap = 16.0;
  static const pagePadding = 40.0;

  /// Text under a poster: title and one line of metadata.
  static const captionHeight = 54.0;

  /// Poster width that fills [available] with whole cards, 140–220 px:
  /// about 185 px, so a laptop shows five and a 1080p monitor eight.
  static double posterWidth(double available) {
    final count = (available / 185).floor().clamp(5, 12);
    return ((available - gap * (count - 1)) / count).clamp(140.0, 220.0);
  }

  /// Columns of [posterWidth]-sized cards that fit [available].
  static int columns(double available) {
    final width = posterWidth(available);
    return ((available + gap) / (width + gap)).floor().clamp(2, 14);
  }

  static double cardHeight(double posterWidth) =>
      posterWidth * 1.5 + captionHeight;

  /// Width of a 16:9 card (Continue watching) that fills [available] with
  /// whole cards, 260–440 px: four on a laptop, five on a 1080p monitor.
  static double landscapeWidth(double available) {
    final count = (available / 340).floor().clamp(2, 7);
    return ((available - gap * (count - 1)) / count).clamp(260.0, 440.0);
  }
}

/// Decode width for a poster [pixels] wide, rounded up to 64 px steps so a
/// window resize that changes card widths slightly reuses decoded images
/// instead of reloading every poster.
int posterDecodeWidth(double pixels) => ((pixels / 64).ceil() * 64).toInt();

/// The Windows interface's surfaces, shared by the shell, hero, details and
/// pages so they read as one system. Phone and TV keep their own.
abstract final class DesktopSurfaces {
  /// The sidebar, a step darker than the page so the artwork leads.
  static Color get sidebar => GlassTheme.surfaces.sidebar;

  /// Frosted panels laid over artwork (episode panel, previews).
  static Color get glass => Color.lerp(
    GlassTheme.surface,
    GlassTheme.background,
    .4,
  )!.withValues(alpha: .7);
  static Color get hairline => GlassTheme.textPrimary.withValues(alpha: .12);
  static const radius = AppRadius.card;

  /// Entrances and selection changes; hover uses [desktopMotion]'s default.
  static const curve = AppMotion.enter;
}

/// Calls [loadMore] after this frame if [controller]'s content does not
/// fill its view. A tall or wide window can show a whole first page with
/// nothing to scroll, so the scroll that asks for the next page could never
/// happen. Content that scrolls at all is left to that scroll, so a page
/// that fills the window costs no extra request.
void loadMoreIfShort(ScrollController controller, VoidCallback loadMore) {
  SchedulerBinding.instance.addPostFrameCallback((_) {
    if (!controller.hasClients) return;
    final position = controller.position;
    if (position.hasContentDimensions &&
        position.maxScrollExtent <= position.minScrollExtent) {
      loadMore();
    }
  });
}

/// [milliseconds] (by default [AppMotion.hover]), or zero under reduced
/// motion.
Duration desktopMotion(BuildContext context, [int? milliseconds]) =>
    AppMotion.resolve(
      context,
      milliseconds == null
          ? AppMotion.hover
          : Duration(milliseconds: milliseconds),
    );

/// A movie or series poster for mouse and keyboard: lifts and outlines on
/// hover, shows a coral ring when focused, opens on click or Enter.
class DesktopPosterCard extends StatefulWidget {
  const DesktopPosterCard({
    super.key,
    required this.item,
    required this.width,
    required this.onOpen,
    this.progress = 0,
    this.isFavorite = false,
    this.rank,
    this.onHighlightChanged,
    this.onFocusChange,
    this.onToggleFavorite,
    this.onRemove,
    this.removeLabel = 'Remove from watch history',
    this.caption = '',
    this.showType = true,
    this.landscape = false,
    this.onDetails,
  });

  final MediaItem item;
  final double width;
  final ValueChanged<MediaItem> onOpen;
  final double progress;
  final bool isFavorite;

  /// The position in a ranked row (Top 10), read out first. The row draws
  /// the numeral itself, beside the poster.
  final int? rank;

  /// Whether the card is hovered or shows its focus ring, so a ranked row
  /// can highlight the numeral with it.
  final ValueChanged<bool>? onHighlightChanged;

  final ValueChanged<bool>? onFocusChange;

  /// Adds [item] to My list, or takes it off. Shown as a heart on hover and
  /// focus; F on the focused card does the same.
  final Future<void> Function()? onToggleFavorite;

  /// Removes [item] from the list the card is in (watch history, in the
  /// library). Shown as a cross on hover and focus; Delete does the same.
  final Future<void> Function()? onRemove;
  final String removeLabel;

  /// Shown under the title instead of the year and type, in the accent:
  /// where the viewer is ("34 min left"), in Continue watching.
  final String caption;

  /// Whether the line under the title says Movie or Series; a page of one
  /// kind leaves it out.
  final bool showType;

  /// A wide 16:9 card on the title's backdrop, with its name, [caption] and
  /// progress drawn on the art: Continue watching, where where you are
  /// matters more than the poster.
  final bool landscape;

  /// Opens [item]'s details page, for a card whose click does something
  /// else (Continue watching resumes): a right click, a corner button on
  /// hover, and a screen-reader action.
  final VoidCallback? onDetails;

  @override
  State<DesktopPosterCard> createState() => _DesktopPosterCardState();
}

class _ToggleFavoriteIntent extends Intent {
  const _ToggleFavoriteIntent();
}

class _RemoveIntent extends Intent {
  const _RemoveIntent();
}

class _DesktopPosterCardState extends State<DesktopPosterCard> {
  bool _hovered = false;
  bool _focused = false;

  /// An action is saving; further presses are ignored until it is done.
  bool _busy = false;

  Future<void> _run(Future<void> Function()? action, String failure) async {
    if (action == null || _busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(SnackBar(content: Text(failure)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleFavorite() =>
      _run(widget.onToggleFavorite, 'Could not update My list. Try again.');

  Future<void> _remove() =>
      _run(widget.onRemove, 'Could not remove it. Try again.');

  void _setHighlight({bool? hovered, bool? focused}) {
    final was = _hovered || _focused;
    setState(() {
      _hovered = hovered ?? _hovered;
      _focused = focused ?? _focused;
    });
    final now = _hovered || _focused;
    if (now != was) widget.onHighlightChanged?.call(now);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final width = widget.width;
    final lifted = _hovered || _focused;
    final duration = desktopMotion(context);
    final radius = BorderRadius.circular(14);
    final meta = [
      if (item.year.isNotEmpty) item.year,
      if (widget.showType) item.type == 'series' ? 'Series' : 'Movie',
    ].join(' · ');
    final landscape = widget.landscape;
    final artHeight = landscape ? width * 9 / 16 : width * 1.5;
    final art = landscape && item.background.isNotEmpty
        ? item.background
        : item.poster;
    final rated = item.rating.isNotEmpty && item.rating != '0.0';
    return SizedBox(
      width: width,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (value) => _setHighlight(hovered: value),
        onShowFocusHighlight: (value) => _setHighlight(focused: value),
        onFocusChange: widget.onFocusChange,
        shortcuts: {
          if (widget.onToggleFavorite != null)
            const SingleActivator(LogicalKeyboardKey.keyF):
                const _ToggleFavoriteIntent(),
          if (widget.onRemove != null)
            const SingleActivator(LogicalKeyboardKey.delete):
                const _RemoveIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onOpen(item);
              return null;
            },
          ),
          _ToggleFavoriteIntent: CallbackAction<_ToggleFavoriteIntent>(
            onInvoke: (_) {
              unawaited(_toggleFavorite());
              return null;
            },
          ),
          _RemoveIntent: CallbackAction<_RemoveIntent>(
            onInvoke: (_) {
              unawaited(_remove());
              return null;
            },
          ),
        },
        child: GestureDetector(
          onTap: () => widget.onOpen(item),
          onSecondaryTap: widget.onDetails,
          child: Semantics(
            button: true,
            customSemanticsActions: {
              const CustomSemanticsAction(label: 'Details'): ?widget.onDetails,
            },
            label: [
              if (widget.rank case final rank?) 'Number $rank',
              item.name,
              if (widget.caption.isNotEmpty) widget.caption else meta,
            ].join(', '),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnimatedScale(
                  scale: lifted ? (landscape ? 1.025 : 1.04) : 1,
                  duration: duration,
                  curve: Curves.easeOutCubic,
                  // Sized at once, and only the look animated: a size
                  // eased after a window resize would overflow the row,
                  // which resizes at once.
                  child: SizedBox(
                    width: width,
                    height: artHeight,
                    child: AnimatedContainer(
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        boxShadow: lifted
                            ? [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: .55),
                                  blurRadius: 24,
                                  offset: const Offset(0, 10),
                                ),
                              ]
                            : const [],
                      ),
                      foregroundDecoration: BoxDecoration(
                        borderRadius: radius,
                        border: Border.all(
                          color: _focused
                              ? GlassTheme.coralBright
                              : _hovered
                              ? GlassTheme.textPrimary.withValues(alpha: .4)
                              : GlassTheme.textPrimary.withValues(alpha: .06),
                          width: _focused ? 3 : 1.5,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: radius,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            const PosterPlaceholder(iconSize: 34),
                            if (art.isNotEmpty)
                              ArtworkImage.network(
                                art,
                                fit: BoxFit.cover,
                                cacheWidth: posterDecodeWidth(
                                  width *
                                      MediaQuery.devicePixelRatioOf(context),
                                ),
                                frameBuilder: posterFadeIn(context),
                                errorBuilder: (_, _, _) =>
                                    const SizedBox.shrink(),
                              ),
                            if (landscape)
                              _ResumeOverlay(
                                item: item,
                                caption: widget.caption.isNotEmpty
                                    ? widget.caption
                                    : meta,
                                accentCaption: widget.caption.isNotEmpty,
                                lifted: lifted,
                                duration: duration,
                              )
                            else
                              // Hover: a quiet shade with the rating and a play
                              // glyph, so the card reads as clickable.
                              AnimatedOpacity(
                                opacity: lifted ? 1 : 0,
                                duration: duration,
                                child: const _HoverShade(),
                              ),
                            if (widget.isFavorite)
                              const Positioned(
                                top: 8,
                                left: 8,
                                child: _Badge(
                                  child: Icon(
                                    ReelishIcons.heartFilled,
                                    size: 14,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            if (widget.onToggleFavorite != null ||
                                widget.onRemove != null ||
                                widget.onDetails != null)
                              Positioned(
                                top: 8,
                                right: 8,
                                // Mouse buttons, shown with the hover shade;
                                // keyboard users press F or Delete instead.
                                child: IgnorePointer(
                                  ignoring: !lifted,
                                  child: AnimatedOpacity(
                                    opacity: lifted ? (_busy ? .5 : 1) : 0,
                                    duration: duration,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (widget.onDetails
                                            case final onDetails?) ...[
                                          _CardAction(
                                            icon: ReelishIcons.info,
                                            tooltip: 'Details',
                                            onPressed: onDetails,
                                          ),
                                          if (widget.onToggleFavorite != null ||
                                              widget.onRemove != null)
                                            const SizedBox(width: 6),
                                        ],
                                        if (widget.onToggleFavorite != null)
                                          _CardAction(
                                            icon: ReelishIcons.heart,
                                            filled: widget.isFavorite,
                                            tooltip: widget.isFavorite
                                                ? 'Remove from My list (F)'
                                                : 'Add to My list (F)',
                                            onPressed: () =>
                                                unawaited(_toggleFavorite()),
                                          ),
                                        if (widget.onToggleFavorite != null &&
                                            widget.onRemove != null)
                                          const SizedBox(width: 6),
                                        if (widget.onRemove != null)
                                          _CardAction(
                                            icon: ReelishIcons.close,
                                            tooltip:
                                                '${widget.removeLabel} (Delete)',
                                            onPressed: () =>
                                                unawaited(_remove()),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (widget.progress > 0)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: LinearProgressIndicator(
                                  value: widget.progress.clamp(0, 1),
                                  minHeight: 4,
                                  color: GlassTheme.primary,
                                  backgroundColor: Colors.black54,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (!landscape) ...[
                  const SizedBox(height: 10),
                  Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: lifted ? Colors.white : GlassTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.caption.isNotEmpty ? widget.caption : meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: widget.caption.isNotEmpty
                                ? GlassTheme.coralBright
                                : GlassTheme.muted,
                          ),
                        ),
                      ),
                      // The rating at a glance, without hovering.
                      if (rated && widget.caption.isEmpty) ...[
                        Icon(
                          ReelishIcons.starFilled,
                          size: 13,
                          color: GlassTheme.primary,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          item.rating,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: GlassTheme.textPrimary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HoverShade extends StatelessWidget {
  const _HoverShade();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x00000000), Color(0x22000000), Color(0xCC000000)],
        stops: [0, .5, 1],
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          // The rating is under the poster already.
          const Spacer(),
          DecoratedBox(
            decoration: BoxDecoration(
              color: GlassTheme.primary,
              shape: BoxShape.circle,
            ),
            child: Padding(
              padding: const EdgeInsets.all(7),
              child: Icon(
                ReelishIcons.play,
                size: 18,
                color: GlassTheme.onPrimary,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// The name, where you are and a play glyph, drawn on a landscape card's
/// backdrop. The shade is always there so the text stays readable; the
/// play glyph comes with hover and focus.
class _ResumeOverlay extends StatelessWidget {
  const _ResumeOverlay({
    required this.item,
    required this.caption,
    required this.accentCaption,
    required this.lifted,
    required this.duration,
  });

  final MediaItem item;
  final String caption;
  final bool accentCaption;
  final bool lifted;
  final Duration duration;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00000000), Color(0x33000000), Color(0xE6000000)],
            stops: [.3, .55, 1],
          ),
        ),
      ),
      Center(
        child: AnimatedOpacity(
          opacity: lifted ? 1 : 0,
          duration: duration,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: GlassTheme.primary,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: GlassTheme.primary.withValues(alpha: .45),
                  blurRadius: 22,
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Icon(
                ReelishIcons.play,
                size: 26,
                color: GlassTheme.onPrimary,
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: 14,
        right: 14,
        // Above the progress bar.
        bottom: 14,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                letterSpacing: -.2,
                color: Colors.white,
              ),
            ),
            if (caption.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: accentCaption
                      ? GlassTheme.coralBright
                      : Colors.white.withValues(alpha: .72),
                ),
              ),
            ],
          ],
        ),
      ),
    ],
  );
}

/// A small round button in a poster's corner, for the mouse. It is not a
/// Tab stop: the card handles the keyboard (F, Delete).
class _CardAction extends StatelessWidget {
  const _CardAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.filled = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      color: Colors.black.withValues(alpha: .66),
      shape: CircleBorder(
        side: BorderSide(color: Colors.white.withValues(alpha: .16)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        canRequestFocus: false,
        mouseCursor: SystemMouseCursors.click,
        onTap: onPressed,
        child: SizedBox.square(
          dimension: 32,
          child: Icon(
            filled ? ReelishIcons.filled(icon) : icon,
            size: 17,
            color: filled ? GlassTheme.coralBright : Colors.white,
          ),
        ),
      ),
    ),
  );
}

class _Badge extends StatelessWidget {
  const _Badge({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .62),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.white.withValues(alpha: .14)),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      child: child,
    ),
  );
}

/// A row heading in the desktop interface.
class DesktopSectionTitle extends StatelessWidget {
  const DesktopSectionTitle(this.title, {super.key, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      DesktopMetrics.pagePadding,
      30,
      DesktopMetrics.pagePadding,
      10,
    ),
    // Plain type, no accent rule: the accent is kept for what can be acted
    // on, so a page of rows is not striped with it.
    child: Row(
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: AppTextSize.titleLarge,
              fontWeight: FontWeight.w700,
              letterSpacing: -.2,
            ),
          ),
        ),
        const Spacer(),
        ?trailing,
      ],
    ),
  );
}

/// A horizontal row of posters. Scrolls with a trackpad or Shift+wheel, and
/// with arrow buttons that appear on hover; asks for more near its end.
class DesktopMediaRow extends StatefulWidget {
  const DesktopMediaRow({
    super.key,
    required this.title,
    required this.items,
    required this.onOpen,
    this.progressOf,
    this.captionOf,
    this.isFavorite,
    this.onToggleFavorite,
    this.onRemove,
    this.removeLabel = 'Remove from watch history',
    this.onNearEnd,
    this.loadingMore = false,
    this.landscape = false,
    this.onDetails,
    this.trailing,
  });

  final String title;
  final List<MediaItem> items;
  final ValueChanged<MediaItem> onOpen;
  final double Function(MediaItem item)? progressOf;

  /// A card's line under its title (see [DesktopPosterCard.caption]).
  final String Function(MediaItem item)? captionOf;
  final bool Function(MediaItem item)? isFavorite;

  /// Adds a title to My list or takes it off, from its card.
  final Future<void> Function(MediaItem item)? onToggleFavorite;

  /// Removes a title from the list this row shows (watch history), or
  /// hides a recommendation; [removeLabel] says which.
  final Future<void> Function(MediaItem item)? onRemove;
  final String removeLabel;
  final VoidCallback? onNearEnd;
  final bool loadingMore;

  /// Wide 16:9 cards on each title's backdrop (see
  /// [DesktopPosterCard.landscape]).
  final bool landscape;

  /// Opens a title's details, for a row whose click does something else
  /// (see [DesktopPosterCard.onDetails]).
  final ValueChanged<MediaItem>? onDetails;

  /// Beside the heading, at the row's right edge ("See all").
  final Widget? trailing;

  @override
  State<DesktopMediaRow> createState() => _DesktopMediaRowState();
}

class _DesktopMediaRowState extends State<DesktopMediaRow> {
  final _scroll = ScrollController();
  bool _hovered = false;
  bool _canBack = false;
  bool _canForward = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Arrows only where there is more to scroll to.
  void _updateArrows() {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    final back = position.pixels > 4;
    final forward = position.extentAfter > 4;
    if (back != _canBack || forward != _canForward) {
      setState(() {
        _canBack = back;
        _canForward = forward;
      });
    }
  }

  void _onScroll() {
    _updateArrows();
    final position = _scroll.position;
    if (position.extentAfter < position.viewportDimension) {
      widget.onNearEnd?.call();
    }
  }

  void _page(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final target =
        (position.pixels + direction * position.viewportDimension * .85).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
    _scroll.animateTo(
      target,
      duration: desktopMotion(context, 420),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      DesktopSectionTitle(widget.title, trailing: widget.trailing),
      LayoutBuilder(
        builder: (context, constraints) {
          final available =
              constraints.maxWidth - DesktopMetrics.pagePadding * 2;
          final posterWidth = widget.landscape
              ? DesktopMetrics.landscapeWidth(available)
              : DesktopMetrics.posterWidth(available);
          final artHeight = widget.landscape
              ? posterWidth * 9 / 16
              : posterWidth * 1.5;
          // Room above and below for the hover lift and focus ring.
          final height =
              (widget.landscape
                  ? artHeight
                  : DesktopMetrics.cardHeight(posterWidth)) +
              24;
          final count = widget.items.length + (widget.loadingMore ? 1 : 0);
          return MouseRegion(
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: SizedBox(
              height: height,
              child: Stack(
                children: [
                  // Window resizes and new items change what can scroll.
                  NotificationListener<ScrollMetricsNotification>(
                    onNotification: (_) {
                      SchedulerBinding.instance.addPostFrameCallback(
                        (_) => _updateArrows(),
                      );
                      return false;
                    },
                    child: ListView.separated(
                      controller: _scroll,
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: DesktopMetrics.pagePadding,
                        vertical: 12,
                      ),
                      itemCount: count,
                      separatorBuilder: (_, _) =>
                          const SizedBox(width: DesktopMetrics.gap),
                      itemBuilder: (context, index) {
                        if (index >= widget.items.length) {
                          return SizedBox(
                            width: posterWidth * .6,
                            child: const Center(
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          );
                        }
                        final item = widget.items[index];
                        return DesktopPosterCard(
                          item: item,
                          width: posterWidth,
                          onOpen: widget.onOpen,
                          progress: widget.progressOf?.call(item) ?? 0,
                          caption: widget.captionOf?.call(item) ?? '',
                          isFavorite: widget.isFavorite?.call(item) ?? false,
                          onToggleFavorite: bindItem(
                            widget.onToggleFavorite,
                            item,
                          ),
                          onRemove: bindItem(widget.onRemove, item),
                          removeLabel: widget.removeLabel,
                          landscape: widget.landscape,
                          onDetails: switch (widget.onDetails) {
                            final onDetails? => () => onDetails(item),
                            null => null,
                          },
                        );
                      },
                    ),
                  ),
                  if (_hovered && _canBack)
                    DesktopRowArrow(
                      alignment: Alignment.centerLeft,
                      icon: ReelishIcons.chevronLeft,
                      label: 'Scroll ${widget.title} back',
                      onPressed: () => _page(-1),
                      height: artHeight,
                      captionGap: !widget.landscape,
                    ),
                  if (_hovered && _canForward)
                    DesktopRowArrow(
                      alignment: Alignment.centerRight,
                      icon: ReelishIcons.chevronRight,
                      label: 'Scroll ${widget.title} forward',
                      onPressed: () => _page(1),
                      height: artHeight,
                      captionGap: !widget.landscape,
                    ),
                ],
              ),
            ),
          );
        },
      ),
    ],
  );
}

class DesktopRowArrow extends StatelessWidget {
  const DesktopRowArrow({
    super.key,
    required this.alignment,
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.height,
    this.captionGap = true,
  });

  final Alignment alignment;
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final double height;

  /// Whether the cards have text under the art to keep clear of.
  final bool captionGap;

  @override
  Widget build(BuildContext context) => Align(
    alignment: alignment,
    child: Padding(
      padding: EdgeInsets.only(
        bottom: captionGap ? DesktopMetrics.captionHeight : 0,
      ),
      // The page's edge fades over the cards, with a round button on it,
      // rather than a solid bar across the posters.
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: alignment == Alignment.centerLeft
                ? Alignment.centerLeft
                : Alignment.centerRight,
            end: alignment == Alignment.centerLeft
                ? Alignment.centerRight
                : Alignment.centerLeft,
            colors: [
              GlassTheme.background.withValues(alpha: .92),
              GlassTheme.background.withValues(alpha: 0),
            ],
          ),
        ),
        child: SizedBox(
          width: DesktopMetrics.pagePadding + 32,
          height: height,
          child: Center(
            child: Tooltip(
              message: label,
              child: Material(
                color: DesktopSurfaces.glass,
                shape: CircleBorder(
                  side: BorderSide(color: DesktopSurfaces.hairline),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  // Mouse only: keyboard users move through the cards.
                  canRequestFocus: false,
                  hoverColor: GlassTheme.primary.withValues(alpha: .22),
                  onTap: onPressed,
                  child: SizedBox.square(
                    dimension: 46,
                    child: Icon(icon, size: 30),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// A row backed by a paged TMDB feed: loads when first built, pages as it
/// nears its end, and shows loading and retry states in place.
class DesktopPagedRow extends StatelessWidget {
  const DesktopPagedRow({
    super.key,
    required this.title,
    required this.feed,
    required this.onOpen,
    this.isFavorite,
    this.onToggleFavorite,
    this.loadWhenShown = true,
  });

  final String title;
  final PagedFeedController feed;
  final ValueChanged<MediaItem> onOpen;
  final bool Function(MediaItem item)? isFavorite;

  /// Adds a title to My list or takes it off, from its card.
  final Future<void> Function(MediaItem item)? onToggleFavorite;
  final bool loadWhenShown;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: feed,
    builder: (context, _) {
      final state = feed.state;
      if (loadWhenShown && state.status == PagedFeedStatus.idle) {
        SchedulerBinding.instance.addPostFrameCallback(
          (_) => unawaited(feed.ensureLoaded()),
        );
      }
      if (state.items.isEmpty) {
        return switch (state.status) {
          PagedFeedStatus.ready => const SizedBox.shrink(),
          PagedFeedStatus.failed => DesktopRowNotice(
            title: title,
            message: 'Could not load this row.',
            onRetry: () => unawaited(feed.retry()),
          ),
          _ => DesktopRowNotice(title: title, loading: true),
        };
      }
      return DesktopMediaRow(
        title: title,
        items: state.items,
        onOpen: onOpen,
        isFavorite: isFavorite,
        onToggleFavorite: onToggleFavorite,
        loadingMore: state.isLoadingMore,
        onNearEnd: state.hasMore ? () => unawaited(feed.loadMore()) : null,
      );
    },
  );
}

class DesktopRowNotice extends StatelessWidget {
  const DesktopRowNotice({
    super.key,
    required this.title,
    this.message,
    this.loading = false,
    this.onRetry,
  });

  final String title;
  final String? message;
  final bool loading;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      DesktopSectionTitle(title),
      Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DesktopMetrics.pagePadding,
          vertical: 24,
        ),
        child: loading
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Row(
                children: [
                  Text(
                    message ?? '',
                    style: TextStyle(color: GlassTheme.muted),
                  ),
                  const SizedBox(width: 12),
                  if (onRetry != null)
                    TextButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(ReelishIcons.refresh, size: 18),
                      label: const Text('Retry'),
                    ),
                ],
              ),
      ),
    ],
  );
}

/// A responsive grid of posters for catalog, search and library pages.
class DesktopPosterGrid extends StatelessWidget {
  const DesktopPosterGrid({
    super.key,
    required this.items,
    required this.onOpen,
    this.isFavorite,
    this.onToggleFavorite,
    this.progressOf,
    this.footer,
    this.showType = true,
  });

  final List<MediaItem> items;
  final ValueChanged<MediaItem> onOpen;
  final bool Function(MediaItem item)? isFavorite;

  /// See [DesktopPosterCard.showType]: off for a page of one kind.
  final bool showType;

  /// Adds a title to My list or takes it off, from its card.
  final Future<void> Function(MediaItem item)? onToggleFavorite;
  final double Function(MediaItem item)? progressOf;
  final Widget? footer;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final available =
          constraints.crossAxisExtent - DesktopMetrics.pagePadding * 2;
      final columns = DesktopMetrics.columns(available);
      final width = (available - DesktopMetrics.gap * (columns - 1)) / columns;
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(
          DesktopMetrics.pagePadding,
          8,
          DesktopMetrics.pagePadding,
          40,
        ),
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: DesktopMetrics.gap,
            mainAxisSpacing: 26,
            childAspectRatio: width / DesktopMetrics.cardHeight(width),
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) => DesktopPosterCard(
              item: items[index],
              width: width,
              onOpen: onOpen,
              isFavorite: isFavorite?.call(items[index]) ?? false,
              onToggleFavorite: bindItem(onToggleFavorite, items[index]),
              progress: progressOf?.call(items[index]) ?? 0,
              showType: showType,
            ),
            childCount: items.length,
          ),
        ),
      );
    },
  );
}

/// A page title with optional actions, at the top of desktop pages.
class DesktopPageHeader extends StatelessWidget {
  const DesktopPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    // A faint accent light in the top corner, so pages without artwork
    // still share the hero's atmosphere.
    decoration: BoxDecoration(
      gradient: RadialGradient(
        center: const Alignment(-1, -1.6),
        radius: 1.6,
        colors: [
          GlassTheme.primary.withValues(alpha: .1),
          GlassTheme.primary.withValues(alpha: 0),
        ],
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(
        DesktopMetrics.pagePadding,
        40,
        DesktopMetrics.pagePadding,
        14,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 36,
                    height: 1.1,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -1,
                  ),
                ),
                if (subtitle case final subtitle?) ...[
                  const SizedBox(height: 6),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: GlassTheme.muted,
                      fontSize: AppTextSize.body,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    ),
  );
}

/// An empty, loading or error state that fills a desktop page.
class DesktopMessage extends StatelessWidget {
  const DesktopMessage({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: GlassTheme.primary.withValues(alpha: .14),
                shape: BoxShape.circle,
              ),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Icon(icon, size: 34, color: GlassTheme.primary),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: GlassTheme.muted, height: 1.45),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 20),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    ),
  );
}

/// [action] bound to [item], for a card's no-argument callback; null when
/// there is no action.
Future<void> Function()? bindItem(
  Future<void> Function(MediaItem item)? action,
  MediaItem item,
) => action == null ? null : () => action(item);
