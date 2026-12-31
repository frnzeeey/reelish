import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../theme/reelish_icons.dart';
import 'package:video_player/video_player.dart';

import '../../platform/device_capabilities.dart';
import '../../theme/glass_theme.dart';
import '../glass_button.dart';
import 'player_marquee_text.dart';
import 'player_progress_bar.dart';
import 'player_volume_control.dart';

/// Shared timing for player motion; controls should feel responsive rather
/// than decorative.
const playerFade = Duration(milliseconds: 220);

/// Translucent surface used instead of a blur: a backdrop filter over playing
/// video would be re-rendered every video frame.
const _glassFill = Color(0x6B000000);
const _glassBorder = Color(0x2EFFFFFF);

/// Remote focus on a player control: a strong accent fill that reads over
/// any frame of video. Touch never shows it.
Color get _focusFill => GlassTheme.playerPrimary.withValues(alpha: .55);

/// The playback controls drawn over the video. It never contains the video
/// itself, so showing, hiding or updating controls leaves the surface alone.
class PlayerControlsOverlay extends StatelessWidget {
  const PlayerControlsOverlay({
    super.key,
    required this.controller,
    required this.title,
    required this.subtitle,
    required this.sourceLabel,
    required this.subtitleEnabled,
    required this.showAudio,
    required this.showSources,
    required this.landscapeLocked,
    required this.onBack,
    required this.onTogglePlay,
    required this.onSeekBy,
    required this.onSeekTo,
    required this.onScrubChanged,
    required this.onSubtitles,
    required this.onAudio,
    required this.onSources,
    this.onEpisodes,
    required this.onSettings,
    required this.onPip,
    required this.onRotate,
    this.onFullscreen,
    this.fullscreen = false,
    this.onNextEpisode,
    this.nextEpisodeCountdown,
    this.onSpeedReset,
    this.pauseScreen,
    this.onLock,
    this.playFocusNode,
    this.volume,
    this.onVolumeChanged,
    this.onToggleMute,
    this.partyAction,
  });

  final VideoPlayerController controller;
  final String title;

  /// Episode label (`S2 · E3`) or provider, under the title.
  final String subtitle;

  /// Current source, such as `1080p · Provider`.
  final String sourceLabel;
  final bool subtitleEnabled;
  final bool showAudio;
  final bool showSources;
  final bool landscapeLocked;
  final VoidCallback onBack;
  final VoidCallback onTogglePlay;
  final ValueChanged<Duration> onSeekBy;
  final ValueChanged<Duration> onSeekTo;
  final ValueChanged<bool> onScrubChanged;
  final VoidCallback onSubtitles;
  final VoidCallback onAudio;
  final VoidCallback onSources;

  /// Opens the episode panel; null for movies, which hides the button.
  final VoidCallback? onEpisodes;
  final VoidCallback onSettings;

  /// Picture in picture and the rotation lock; null hides the button (TV
  /// has no rotation, and most TVs no picture in picture).
  final VoidCallback? onPip;
  final VoidCallback? onRotate;

  /// Desktop: toggles window fullscreen; null hides the button.
  final VoidCallback? onFullscreen;
  final bool fullscreen;

  /// Set while the next episode is offered; shown as a bottom-row pill.
  final VoidCallback? onNextEpisode;
  final int? nextEpisodeCountdown;

  /// Returns playback to 1x from the speed pill; null opens settings.
  final VoidCallback? onSpeedReset;

  /// True while the pause screen shows its own play button and title; the
  /// center controls and the top-bar title then step aside for it.
  final ValueListenable<bool>? pauseScreen;

  /// Locks the controls against accidental touches; null hides the button.
  final VoidCallback? onLock;

  /// Focus of the center play button, where a remote lands when the
  /// controls appear.
  final FocusNode? playFocusNode;

  /// The player volume (0 is muted) for the bottom bar's volume control;
  /// null hides it. Windows only: phone volume stays with the hardware keys
  /// and the swipe gesture, TV volume with the remote and the TV itself.
  final ValueListenable<double>? volume;
  final void Function(double value, {required bool commit})? onVolumeChanged;
  final VoidCallback? onToggleMute;

  /// In a watch party only: the button for reactions and chat, first among
  /// the top bar's actions. Null (outside a party) shows nothing.
  final Widget? partyAction;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth > constraints.maxHeight;
      return Stack(
        fit: StackFit.expand,
        children: [
          // Edge gradients keep text readable without darkening the middle.
          const IgnorePointer(
            child: Column(
              children: [
                _EdgeGradient(height: 132, top: true),
                Spacer(),
                _EdgeGradient(height: 190, top: false),
              ],
            ),
          ),
          SafeArea(
            minimum: PlayerControlsLayout.minimumInsets(
              tv: DeviceCapabilities.isTv,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  top: 4,
                  left: wide ? 12 : 4,
                  right: wide ? 12 : 4,
                  child: _TopBar(
                    title: title,
                    subtitle: subtitle,
                    subtitleEnabled: subtitleEnabled,
                    pauseScreen: pauseScreen,
                    onBack: onBack,
                    onSubtitles: onSubtitles,
                    onSettings: onSettings,
                    onLock: onLock,
                    partyAction: partyAction,
                  ),
                ),
                Center(
                  child: _HiddenDuringPauseScreen(
                    pauseScreen: pauseScreen,
                    child: _CenterControls(
                      controller: controller,
                      gap: wide ? 56 : 32,
                      playSize: wide ? 76 : 68,
                      onTogglePlay: onTogglePlay,
                      onSeekBy: onSeekBy,
                      playFocusNode: playFocusNode,
                    ),
                  ),
                ),
                Positioned(
                  left: wide ? 20 : 12,
                  right: wide ? 20 : 12,
                  bottom: 6,
                  child: _BottomBar(
                    controller: controller,
                    sourceLabel: sourceLabel,
                    showAudio: showAudio,
                    showSources: showSources,
                    landscapeLocked: landscapeLocked,
                    onSeekTo: onSeekTo,
                    onScrubChanged: onScrubChanged,
                    onAudio: onAudio,
                    onSources: onSources,
                    onEpisodes: onEpisodes,
                    onSettings: onSettings,
                    onPip: onPip,
                    onRotate: onRotate,
                    onFullscreen: onFullscreen,
                    fullscreen: fullscreen,
                    onNextEpisode: onNextEpisode,
                    nextEpisodeCountdown: nextEpisodeCountdown,
                    onSpeedReset: onSpeedReset,
                    volume: volume,
                    onVolumeChanged: onVolumeChanged,
                    onToggleMute: onToggleMute,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// Where the controls' bars sit, shared with the pause screen so its text is
/// placed against the real controls rather than guessed sizes.
abstract final class PlayerControlsLayout {
  /// Room the controls keep from the screen edges, on top of system insets.
  /// TVs often crop the outer edges of the picture (overscan), so there the
  /// bars keep within the safe area of about 5% (48 by 27 on a 960 by 540
  /// TV screen, counting the bars' own offsets: 12 for the top bar, 20 for
  /// the bottom one).
  static EdgeInsets minimumInsets({required bool tv}) => tv
      ? const EdgeInsets.symmetric(horizontal: 36, vertical: 22)
      : const EdgeInsets.symmetric(horizontal: 8);

  /// The bars' left edge in a wide layout, from the safe area's edge: the
  /// minimum inset plus the bars' own offset.
  static double contentEdge({required bool tv}) =>
      minimumInsets(tv: tv).left + 20;

  /// Height kept clear for the top bar (back button, title), and for the
  /// bottom bar (timeline and buttons), from the safe area's edges.
  static double topBarExtent({required bool tv}) =>
      minimumInsets(tv: tv).top + 64;
  static double bottomBarExtent({required bool tv}) =>
      minimumInsets(tv: tv).bottom + 112;
}

/// Fades [child] out, and makes it untappable and unfocusable, while the
/// pause screen shows. Hidden, it runs no animations (a scrolling title would
/// otherwise keep drawing frames for the whole pause).
class _HiddenDuringPauseScreen extends StatelessWidget {
  const _HiddenDuringPauseScreen({
    required this.pauseScreen,
    required this.child,
  });

  final ValueListenable<bool>? pauseScreen;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final listenable = pauseScreen;
    if (listenable == null) return child;
    return ValueListenableBuilder<bool>(
      valueListenable: listenable,
      builder: (context, hidden, child) => IgnorePointer(
        ignoring: hidden,
        // A remote must not land on controls nobody can see.
        child: ExcludeFocus(
          excluding: hidden,
          child: AnimatedOpacity(
            opacity: hidden ? 0 : 1,
            duration: playerFade,
            curve: Curves.easeOutCubic,
            child: TickerMode(enabled: !hidden, child: child!),
          ),
        ),
      ),
      child: child,
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.subtitle,
    required this.subtitleEnabled,
    required this.onBack,
    required this.onSubtitles,
    required this.onSettings,
    this.pauseScreen,
    this.onLock,
    this.partyAction,
  });

  final String title;
  final String subtitle;
  final bool subtitleEnabled;
  final ValueListenable<bool>? pauseScreen;
  final VoidCallback onBack;
  final VoidCallback onSubtitles;
  final VoidCallback onSettings;
  final VoidCallback? onLock;
  final Widget? partyAction;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      PlayerActionCluster(
        children: [
          PlayerIconButton(
            icon: ReelishIcons.back,
            label: 'Back',
            onPressed: onBack,
          ),
        ],
      ),
      const SizedBox(width: 10),
      Expanded(
        child: _HiddenDuringPauseScreen(
          pauseScreen: pauseScreen,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PlayerMarqueeText(
                title,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.2,
                  shadows: [Shadow(color: Colors.black54, blurRadius: 10)],
                ),
              ),
              if (subtitle.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      shadows: [Shadow(color: Colors.black54, blurRadius: 8)],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      const SizedBox(width: 6),
      // The session's actions, as one glass group.
      PlayerActionCluster(
        children: [
          ?partyAction,
          if (onLock != null)
            PlayerIconButton(
              icon: ReelishIcons.lock,
              label: 'Lock controls',
              onPressed: onLock!,
            ),
          PlayerIconButton(
            icon: subtitleEnabled
                ? ReelishIcons.subtitles
                : ReelishIcons.subtitlesOff,
            label: subtitleEnabled ? 'Subtitles on' : 'Subtitles',
            selected: subtitleEnabled,
            onPressed: onSubtitles,
          ),
          PlayerIconButton(
            icon: ReelishIcons.settings,
            label: 'Playback settings',
            onPressed: onSettings,
          ),
        ],
      ),
    ],
  );
}

/// Several player controls as one floating glass surface: the player's
/// translucent fill (no blur, as it sits over playing video) with the
/// painted glass finish. Grouping keeps the glass to a few surfaces instead
/// of a ring around every icon.
class PlayerActionCluster extends StatelessWidget {
  const PlayerActionCluster({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return DecoratedBox(
      decoration: const ShapeDecoration(
        color: _glassFill,
        shape: StadiumBorder(side: BorderSide(color: _glassBorder)),
      ),
      child: GlassFinish(
        light: .7,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }
}

class _CenterControls extends StatelessWidget {
  const _CenterControls({
    required this.controller,
    required this.gap,
    required this.playSize,
    required this.onTogglePlay,
    required this.onSeekBy,
    this.playFocusNode,
  });

  final VideoPlayerController controller;
  final double gap;
  final double playSize;
  final VoidCallback onTogglePlay;
  final ValueChanged<Duration> onSeekBy;
  final FocusNode? playFocusNode;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      _SeekButton(forward: false, onPressed: onSeekBy),
      SizedBox(width: gap),
      // Only playing/buffering/completed changes rebuild the play button.
      PlayerValueSelector<({bool playing, bool buffering, bool completed})>(
        controller: controller,
        selector: (value) => (
          playing: value.isPlaying,
          buffering: value.isBuffering,
          completed: value.isCompleted,
        ),
        builder: (context, state) => _PlayButton(
          size: playSize,
          playing: state.playing,
          buffering: state.buffering && state.playing,
          completed: state.completed && !state.playing,
          onPressed: onTogglePlay,
          focusNode: playFocusNode,
        ),
      ),
      SizedBox(width: gap),
      _SeekButton(forward: true, onPressed: onSeekBy),
    ],
  );
}

class _SeekButton extends StatelessWidget {
  const _SeekButton({required this.forward, required this.onPressed});

  final bool forward;
  final ValueChanged<Duration> onPressed;

  @override
  Widget build(BuildContext context) => PlayerIconButton(
    icon: forward ? ReelishIcons.forward10 : ReelishIcons.replay10,
    label: forward ? 'Forward 10 seconds' : 'Back 10 seconds',
    size: 56,
    iconSize: 32,
    onPressed: () => onPressed(Duration(seconds: forward ? 10 : -10)),
  );
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({
    required this.size,
    required this.playing,
    required this.buffering,
    required this.completed,
    required this.onPressed,
    this.focusNode,
  });

  final double size;
  final bool playing;
  final bool buffering;
  final bool completed;
  final VoidCallback onPressed;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final label = completed ? 'Replay' : (playing ? 'Pause' : 'Play');
    final icon = completed
        ? ReelishIcons.replay
        : (playing ? ReelishIcons.pause : ReelishIcons.play);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: _glassFill,
        shape: const CircleBorder(side: BorderSide(color: _glassBorder)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          focusNode: focusNode,
          focusColor: _focusFill,
          child: GlassFinish(
            child: SizedBox.square(
              dimension: size,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (buffering)
                    SizedBox.square(
                      dimension: size - 10,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: GlassTheme.playerPrimary,
                      ),
                    ),
                  // The icon follows player state; playback never waits on it.
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOutBack,
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: Tween(begin: .6, end: 1.0).animate(animation),
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: Icon(
                      ReelishIcons.filled(icon),
                      key: ValueKey(icon),
                      size: size * .5,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.controller,
    required this.sourceLabel,
    required this.showAudio,
    required this.showSources,
    required this.landscapeLocked,
    required this.onSeekTo,
    required this.onScrubChanged,
    required this.onAudio,
    required this.onSources,
    this.onEpisodes,
    required this.onSettings,
    required this.onPip,
    required this.onRotate,
    this.onFullscreen,
    this.fullscreen = false,
    this.onNextEpisode,
    this.nextEpisodeCountdown,
    this.onSpeedReset,
    this.volume,
    this.onVolumeChanged,
    this.onToggleMute,
  });

  final VideoPlayerController controller;
  final String sourceLabel;
  final bool showAudio;
  final bool showSources;
  final bool landscapeLocked;
  final ValueChanged<Duration> onSeekTo;
  final ValueChanged<bool> onScrubChanged;
  final VoidCallback onAudio;
  final VoidCallback onSources;
  final VoidCallback? onEpisodes;
  final VoidCallback onSettings;
  final VoidCallback? onPip;
  final VoidCallback? onRotate;

  /// Desktop: toggles window fullscreen; null hides the button.
  final VoidCallback? onFullscreen;
  final bool fullscreen;

  /// Set while the next episode is offered; shown as a bottom-row pill.
  final VoidCallback? onNextEpisode;
  final int? nextEpisodeCountdown;

  /// Returns playback to 1x from the speed pill; null opens settings.
  final VoidCallback? onSpeedReset;

  /// See [PlayerControlsOverlay.volume]; all three or nothing is shown.
  final ValueListenable<double>? volume;
  final void Function(double value, {required bool commit})? onVolumeChanged;
  final VoidCallback? onToggleMute;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          _TimeLabel(controller: controller, remaining: false),
          const SizedBox(width: 12),
          Expanded(
            child: PlayerProgressBar(
              controller: controller,
              onSeek: onSeekTo,
              onScrubChanged: onScrubChanged,
            ),
          ),
          const SizedBox(width: 12),
          _TimeLabel(controller: controller, remaining: true),
        ],
      ),
      Row(
        children: [
          // The pills take whatever width the trailing icons leave, so the
          // source label only truncates when space really runs out.
          Expanded(
            child: Row(
              children: [
                if (onEpisodes case final openEpisodes?) ...[
                  _PillButton(
                    icon: ReelishIcons.playlist,
                    label: 'Episodes',
                    semanticLabel: 'Episodes. Choose another episode',
                    onPressed: openEpisodes,
                  ),
                  if (showSources) const SizedBox(width: 6),
                ],
                if (showSources)
                  Flexible(
                    child: _PillButton(
                      icon: ReelishIcons.library,
                      label: sourceLabel.isEmpty ? 'Source' : sourceLabel,
                      semanticLabel: 'Choose source. Current: $sourceLabel',
                      onPressed: onSources,
                    ),
                  ),
                if (showAudio) ...[
                  const SizedBox(width: 6),
                  _PillButton(
                    icon: ReelishIcons.audioWave,
                    label: 'Audio',
                    semanticLabel: 'Choose audio track',
                    onPressed: onAudio,
                  ),
                ],
                PlayerValueSelector<double>(
                  controller: controller,
                  selector: (value) => value.playbackSpeed,
                  builder: (context, speed) => speed == 1
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: _PillButton(
                            icon: ReelishIcons.speed,
                            label: '${_speedLabel(speed)}×',
                            semanticLabel: onSpeedReset == null
                                ? 'Playback speed ${_speedLabel(speed)}'
                                : 'Playback speed ${_speedLabel(speed)}. '
                                      'Reset to normal speed',
                            onPressed: onSpeedReset ?? onSettings,
                            trailingIcon: onSpeedReset == null
                                ? null
                                : ReelishIcons.close,
                            selected: true,
                          ),
                        ),
                ),
              ],
            ),
          ),
          if (onNextEpisode case final onNext?)
            Padding(
              padding: const EdgeInsets.only(left: 6, right: 2),
              child: _PillButton(
                icon: ReelishIcons.skipNext,
                label: nextEpisodeCountdown == null
                    ? 'Next episode'
                    : 'Next episode · $nextEpisodeCountdown',
                semanticLabel: nextEpisodeCountdown == null
                    ? 'Play next episode'
                    : 'Next episode starts in $nextEpisodeCountdown seconds',
                onPressed: onNext,
                selected: true,
              ),
            ),
          const SizedBox(width: 6),
          // The window and screen actions, as one glass group.
          PlayerActionCluster(
            children: [
              if (onPip case final pip?)
                PlayerIconButton(
                  icon: ReelishIcons.pip,
                  label: 'Picture in picture',
                  onPressed: pip,
                ),
              if (onRotate case final rotate?)
                PlayerIconButton(
                  icon: landscapeLocked
                      ? ReelishIcons.rotate
                      : ReelishIcons.landscape,
                  label: landscapeLocked
                      ? 'Allow rotation'
                      : 'Lock to landscape',
                  onPressed: rotate,
                ),
              if ((volume, onVolumeChanged, onToggleMute) case (
                final volume?,
                final onChanged?,
                final onMute?,
              ))
                PlayerVolumeControl(
                  volume: volume,
                  onChanged: onChanged,
                  onToggleMute: onMute,
                ),
              if (onFullscreen case final toggle?)
                PlayerIconButton(
                  icon: fullscreen
                      ? ReelishIcons.fullscreenExit
                      : ReelishIcons.fullscreen,
                  label: fullscreen
                      ? 'Exit full screen (F)'
                      : 'Full screen (F)',
                  onPressed: toggle,
                ),
            ],
          ),
        ],
      ),
    ],
  );

  static String _speedLabel(double speed) =>
      speed == speed.roundToDouble() ? speed.toStringAsFixed(1) : '$speed';
}

class _TimeLabel extends StatefulWidget {
  const _TimeLabel({required this.controller, required this.remaining});

  final VideoPlayerController controller;
  final bool remaining;

  @override
  State<_TimeLabel> createState() => _TimeLabelState();
}

class _TimeLabelState extends State<_TimeLabel> {
  /// The right label can show the total or the time left; tap to switch.
  bool _showRemaining = true;

  @override
  Widget build(BuildContext context) {
    // Rebuilds once per second of position, not on every update.
    final label = PlayerValueSelector<(int, int)>(
      controller: widget.controller,
      selector: (value) => (value.position.inSeconds, value.duration.inSeconds),
      builder: (context, time) {
        final position = Duration(seconds: time.$1);
        final duration = Duration(seconds: time.$2);
        final text = !widget.remaining
            ? formatPlaybackTime(position)
            : duration <= Duration.zero
            ? 'LIVE'
            : _showRemaining
            ? '-${formatPlaybackTime(duration - position)}'
            : formatPlaybackTime(duration);
        return Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: widget.remaining ? Colors.white70 : Colors.white,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
      },
    );
    if (!widget.remaining) return label;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _showRemaining = !_showRemaining),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: label,
      ),
    );
  }
}

/// A round, touch-friendly (48 dp) icon control.
class PlayerIconButton extends StatelessWidget {
  const PlayerIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.selected = false,
    this.size = 48,
    this.iconSize = 24,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool selected;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    child: Semantics(
      button: true,
      label: label,
      selected: selected,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          focusColor: _focusFill,
          // Visible over any video, for a mouse (Windows); touch and the
          // TV remote never hover.
          hoverColor: Colors.white.withValues(alpha: .14),
          child: SizedBox.square(
            dimension: size,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  icon,
                  size: iconSize,
                  color: Colors.white,
                  shadows: const [Shadow(color: Colors.black45, blurRadius: 8)],
                ),
                // Active state: a coral dot under the icon, so selection is
                // shown by shape as well as color.
                if (selected)
                  Positioned(
                    bottom: size / 2 - iconSize / 2 - 7,
                    child: Container(
                      width: 5,
                      height: 5,
                      decoration: BoxDecoration(
                        color: GlassTheme.playerPrimary,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.icon,
    required this.label,
    required this.semanticLabel,
    required this.onPressed,
    this.selected = false,
    this.trailingIcon,
  });

  final IconData icon;
  final String label;
  final String semanticLabel;
  final VoidCallback onPressed;
  final bool selected;
  final IconData? trailingIcon;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: semanticLabel,
    excludeSemantics: true,
    child: Material(
      color: selected
          ? GlassTheme.playerPrimary.withValues(alpha: .16)
          : const Color(0x1FFFFFFF),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        focusColor: _focusFill,
        child: GlassFinish(
          light: selected ? 1.2 : 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 18,
                    color: selected ? GlassTheme.playerPrimary : Colors.white,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: selected
                            ? GlassTheme.playerPrimary
                            : Colors.white,
                      ),
                    ),
                  ),
                  if (trailingIcon case final trailing?) ...[
                    const SizedBox(width: 6),
                    Icon(
                      trailing,
                      size: 15,
                      color: selected
                          ? GlassTheme.playerPrimary
                          : Colors.white70,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _EdgeGradient extends StatelessWidget {
  const _EdgeGradient({required this.height, required this.top});

  final double height;
  final bool top;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    width: double.infinity,
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: top ? Alignment.topCenter : Alignment.bottomCenter,
          end: top ? Alignment.bottomCenter : Alignment.topCenter,
          colors: top
              ? const [Color(0x99000000), Color(0x00000000)]
              : const [Color(0xC7000000), Color(0x00000000)],
        ),
      ),
    ),
  );
}

/// One double-tap seek, shown briefly on the tapped side.
class SeekFlash {
  const SeekFlash({
    required this.forward,
    required this.seconds,
    required this.id,
  });

  final bool forward;
  final int seconds;

  /// Changes on every tap so repeated taps restart the animation.
  final int id;
}

/// Double-tap seek feedback: a soft translucent region on the tapped side
/// with the accumulated seconds. Lightweight: no blur, short fades.
class PlayerSeekFeedback extends StatefulWidget {
  const PlayerSeekFeedback({super.key, required this.flashes});

  final ValueListenable<SeekFlash?> flashes;

  @override
  State<PlayerSeekFeedback> createState() => _PlayerSeekFeedbackState();
}

class _PlayerSeekFeedbackState extends State<PlayerSeekFeedback> {
  SeekFlash? _flash;
  bool _visible = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    widget.flashes.addListener(_changed);
  }

  @override
  void dispose() {
    widget.flashes.removeListener(_changed);
    _hide?.cancel();
    super.dispose();
  }

  void _changed() {
    final flash = widget.flashes.value;
    if (flash == null) return;
    setState(() {
      _flash = flash;
      _visible = true;
    });
    _hide?.cancel();
    _hide = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _visible = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final flash = _flash;
    if (flash == null) return const SizedBox.shrink();
    final forward = flash.forward;
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _visible ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: Align(
          alignment: forward ? Alignment.centerRight : Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: .36,
            heightFactor: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: forward
                      ? const Alignment(.9, 0)
                      : const Alignment(-.9, 0),
                  radius: .9,
                  colors: const [Color(0x2EFFFFFF), Color(0x00FFFFFF)],
                ),
              ),
              child: Center(
                child: TweenAnimationBuilder<double>(
                  key: ValueKey(flash.id),
                  tween: Tween(begin: .7, end: 1),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutBack,
                  builder: (context, scale, child) =>
                      Transform.scale(scale: scale, child: child),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        ReelishIcons.filled(
                          forward
                              ? ReelishIcons.fastForward
                              : ReelishIcons.fastRewind,
                        ),
                        size: 34,
                        color: Colors.white,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${flash.seconds} seconds',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          shadows: [
                            Shadow(color: Colors.black54, blurRadius: 8),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A small ring shown while playback stalls. It waits [delay] before
/// appearing so brief buffering does not flicker, and stays out of the way
/// while the controls (whose play button shows its own ring) are visible.
/// After [slowDelay] it says why, when there is a [slowMessage].
class PlayerBufferingIndicator extends StatefulWidget {
  const PlayerBufferingIndicator({
    super.key,
    required this.controller,
    required this.controlsVisible,
    this.delay = const Duration(milliseconds: 450),
    this.slowMessage,
    this.slowDelay = const Duration(seconds: 8),
  });

  final VideoPlayerController controller;
  final ValueListenable<bool> controlsVisible;
  final Duration delay;
  final String? slowMessage;
  final Duration slowDelay;

  @override
  State<PlayerBufferingIndicator> createState() =>
      _PlayerBufferingIndicatorState();
}

class _PlayerBufferingIndicatorState extends State<PlayerBufferingIndicator> {
  Timer? _delay, _slowDelay;
  bool _show = false, _slow = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _delay?.cancel();
    _slowDelay?.cancel();
    super.dispose();
  }

  void _changed() {
    final value = widget.controller.value;
    final buffering = value.isBuffering;
    // Someone who paused is not waiting for the video.
    if (!buffering || !value.isPlaying) {
      _slowDelay?.cancel();
      _slowDelay = null;
      if (_slow) setState(() => _slow = false);
    } else if (!_slow) {
      _slowDelay ??= Timer(widget.slowDelay, () {
        _slowDelay = null;
        if (mounted) setState(() => _slow = true);
      });
    }
    if (!buffering) {
      _delay?.cancel();
      _delay = null;
      if (_show) setState(() => _show = false);
    } else if (!_show && _delay == null) {
      _delay = Timer(widget.delay, () {
        _delay = null;
        if (mounted && widget.controller.value.isBuffering) {
          setState(() => _show = true);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<bool>(
      valueListenable: widget.controlsVisible,
      builder: (context, controlsVisible, _) => AnimatedOpacity(
        opacity: _show && !controlsVisible ? 1 : 0,
        duration: playerFade,
        child: _BelowCenter(
          center: SizedBox.square(
            dimension: 44,
            child: CircularProgressIndicator(
              strokeWidth: 2.6,
              color: GlassTheme.playerPrimary,
              backgroundColor: const Color(0x26FFFFFF),
            ),
          ),
          below: [
            if (_slow && widget.slowMessage != null)
              // Over the picture, so on a surface of its own.
              DecoratedBox(
                decoration: BoxDecoration(
                  color: GlassTheme.playerSurfaces.background.withValues(
                    alpha: .8,
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      widget.slowMessage!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// [center] in the middle and [below] under it, so [center] stays put when
/// something appears below. Scrolls when large text needs more height.
class _BelowCenter extends StatelessWidget {
  const _BelowCenter({required this.center, required this.below});

  final Widget? center;
  final List<Widget> below;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const Spacer(),
      ?center,
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
          child: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: below),
          ),
        ),
      ),
    ],
  );
}

/// Shown while no video frame is available yet: a back button plus either a
/// quiet progress state or a recoverable error. A source that is slow to
/// open can be swapped from here with [onTryAnother].
class PlayerStatusView extends StatelessWidget {
  const PlayerStatusView({
    super.key,
    required this.onBack,
    this.status,
    this.showSpinner = true,
    this.error,
    this.onTryAnother,
    this.tryAnotherFocusNode,
  });

  final VoidCallback onBack;

  /// Shows Try another source under the progress; null hides it.
  final VoidCallback? onTryAnother;

  /// Focus of that button, where a remote starts once it shows. It never
  /// takes focus by itself.
  final FocusNode? tryAnotherFocusNode;

  /// Progress text such as `Starting playback…`; null hides it.
  final String? status;
  final bool showSpinner;
  final Widget? error;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (error != null)
        Center(child: error)
      else
        _BelowCenter(
          center: showSpinner
              ? SizedBox.square(
                  dimension: 44,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.6,
                    color: GlassTheme.playerPrimary,
                    backgroundColor: const Color(0x1FFFFFFF),
                  ),
                )
              : null,
          below: [
            if (status != null)
              // One live label: the switcher holds two texts while it fades.
              Semantics(
                container: true,
                liveRegion: true,
                label: status,
                child: ExcludeSemantics(
                  child: AnimatedSwitcher(
                    duration: playerFade,
                    child: Text(
                      status!,
                      key: ValueKey(status),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            if (onTryAnother != null) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                focusNode: tryAnotherFocusNode,
                onPressed: onTryAnother,
                icon: const Icon(ReelishIcons.library, size: 18),
                label: const Text('Try another source'),
                style: PlayerErrorPanel._buttonStyle(filled: false),
              ),
            ],
          ],
        ),
      SafeArea(
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: PlayerIconButton(
              icon: ReelishIcons.back,
              label: 'Back',
              onPressed: onBack,
            ),
          ),
        ),
      ),
    ],
  );
}

/// The error state: a plain-language title, a short reason and the recovery
/// actions that make sense. Technical detail stays in development logs.
class PlayerErrorPanel extends StatelessWidget {
  const PlayerErrorPanel({
    super.key,
    required this.canTryAnother,
    required this.message,
    required this.sourceDetails,
    required this.onRetry,
    required this.onTryAnother,
    this.primaryFocusNode,
  });

  final bool canTryAnother;
  final String message;
  final String sourceDetails;
  final VoidCallback onRetry;
  final VoidCallback onTryAnother;

  /// Focus of the first action, where a remote starts on this panel.
  final FocusNode? primaryFocusNode;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 420),
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: GlassTheme.playerPrimary.withValues(alpha: .14),
              shape: BoxShape.circle,
            ),
            child: Icon(
              ReelishIcons.error,
              color: GlassTheme.playerPrimary,
              size: 28,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            canTryAnother
                ? 'Unable to play this source'
                : 'Unable to play this title right now',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          if (message.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white70, height: 1.4),
            ),
          ],
          if (sourceDetails.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              sourceDetails,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              // white54 keeps 12px text above 4.5:1 on the dark overlay.
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ],
          const SizedBox(height: 22),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 10,
            children: [
              if (canTryAnother)
                FilledButton.icon(
                  focusNode: primaryFocusNode,
                  onPressed: onTryAnother,
                  icon: const Icon(ReelishIcons.library, size: 18),
                  label: const Text('Try another source'),
                  style: _buttonStyle(filled: true),
                ),
              canTryAnother
                  ? OutlinedButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(ReelishIcons.refresh, size: 18),
                      label: const Text('Retry'),
                      style: _buttonStyle(filled: false),
                    )
                  : FilledButton.icon(
                      focusNode: primaryFocusNode,
                      onPressed: onRetry,
                      icon: const Icon(ReelishIcons.refresh, size: 18),
                      label: const Text('Retry'),
                      style: _buttonStyle(filled: true),
                    ),
            ],
          ),
        ],
      ),
    ),
  );

  static ButtonStyle _buttonStyle({required bool filled}) =>
      (filled ? FilledButton.styleFrom : OutlinedButton.styleFrom)(
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20),
        shape: const StadiumBorder(),
        foregroundColor: filled ? null : Colors.white,
        // No side of its own: it would replace the theme's focus ring.
        textStyle: const TextStyle(
          fontFamily: GlassTheme.fontFamily,
          fontWeight: FontWeight.w700,
        ),
      );
}

/// Near the end of an episode: offers the next one, with a cancellable
/// countdown when auto-play is enabled.
class NextEpisodeCard extends StatelessWidget {
  const NextEpisodeCard({
    super.key,
    required this.seriesName,
    this.nextLabel,
    required this.countdown,
    required this.onPlay,
    required this.onDismiss,
  });

  final String seriesName;

  /// The next episode, such as `S2 · E4 · The Crossing`, when known.
  final String? nextLabel;

  /// Seconds until auto-play, or null when waiting for the viewer.
  final int? countdown;
  final VoidCallback onPlay;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final details = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          countdown == null ? 'UP NEXT' : 'NEXT EPISODE IN $countdown',
          maxLines: 1,
          style: TextStyle(
            color: GlassTheme.playerPrimary,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: .8,
          ),
        ),
        const SizedBox(height: 4),
        PlayerMarqueeText(
          nextLabel ?? 'Next episode of $seriesName',
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
      ],
    );
    final play = FilledButton.icon(
      onPressed: onPlay,
      icon: const Icon(ReelishIcons.play, size: 20),
      label: Text(countdown == null ? 'Play next' : 'Play now'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        shape: const StadiumBorder(),
        textStyle: const TextStyle(
          fontFamily: GlassTheme.fontFamily,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    final dismiss = PlayerIconButton(
      icon: ReelishIcons.close,
      label: countdown == null ? 'Dismiss' : 'Cancel auto-play',
      onPressed: onDismiss,
    );
    // The theme's own dark surface: the player stays dark in every theme.
    return Material(
      color: GlassTheme.playerSurfaces.surface.withValues(alpha: .9),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: _glassBorder),
      ),
      child: LayoutBuilder(
        // Narrow screens (portrait phones) stack the title above the
        // actions so neither gets squeezed.
        builder: (context, constraints) => constraints.maxWidth < 440
            ? Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 8, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: details,
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(child: play),
                        dismiss,
                      ],
                    ),
                  ],
                ),
              )
            : Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 8, 14),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: details),
                    const SizedBox(width: 14),
                    play,
                    dismiss,
                  ],
                ),
              ),
      ),
    );
  }
}
