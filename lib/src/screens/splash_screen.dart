import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../platform/splash_art.dart';
import '../theme/glass_theme.dart';
import '../widgets/brand_logo.dart';

/// Visual constants shared with the native launch screen in
/// `android/app/src/main/res`; change them together so the hand-off from
/// the system splash to Flutter has no jump.
abstract final class SplashSpec {
  // Fixed, not the theme: the native launch screen cannot follow it. The
  // page colour of Classic, the default look (ThemeSurfaces.classic).
  static const background = Color(0xFF0B0B0F);

  /// Matches the 160dp logo in `launch_background.xml` and `splash_icon.xml`.
  /// The primary logo sits inside transparent margins, so its artwork is
  /// about 100dp of this.
  static const logoSize = 160.0;
  static const logoAsset = BrandAssets.primaryLogo;

  /// The Founder's launch screen: the Sovereign Crest on the same 846 px
  /// canvas as [logoAsset], shown at [logoSize] like it
  /// (`splash_icon_sovereign_crest.xml`;
  /// tool/branding/generate_sovereign_crest.mjs).
  static const crestAsset = 'assets/icons/sovereign_crest_splash.png';

  static String assetFor(SplashArt art) => switch (art) {
    SplashArt.reelish => logoAsset,
    SplashArt.sovereignCrest => crestAsset,
  };

  /// The light that blooms behind [art]: terracotta for the logo, champagne
  /// over midnight violet for the crest (the Sovereign Edition's colours).
  static List<Color> glowFor(SplashArt art) => switch (art) {
    SplashArt.reelish => const [
      Color(0x47BA725A),
      Color(0x14BA725A),
      Color(0x00BA725A),
    ],
    SplashArt.sovereignCrest => const [
      Color(0x38D6B779),
      Color(0x1AA78BFA),
      Color(0x00A78BFA),
    ],
  };
}

/// The startup screen shown while [SplashGate] restores what the first
/// screen needs.
///
/// On Android the system splash has already shown the logo at this size and
/// position, so the logo is drawn fully visible from the first frame and
/// only a soft terracotta glow blooms in behind it: fading the logo out and back
/// in would read as a flicker. Platforms without a native splash get a
/// fade and gentle 0.94 → 1 scale reveal instead.
///
/// [art] is the Reelish logo or, for the Founder, the Sovereign Crest
/// ([SplashArtStore]). Where the native splash showed other artwork
/// ([nativeArt]: Android before 13 cannot show the crest), the first frame
/// draws what it showed and cross-fades to [art].
class SplashView extends StatefulWidget {
  const SplashView({
    super.key,
    this.showProgress = false,
    this.error,
    this.onRetry,
    this.revealLogo,
    this.art = SplashArt.reelish,
    this.nativeArt = SplashArt.reelish,
  });

  final SplashArt art;
  final SplashArt nativeArt;

  /// Shows a slim loading bar, only once startup is taking a noticeable time.
  final bool showProgress;

  /// When set, startup stopped and needs the user to retry.
  final String? error;
  final VoidCallback? onRetry;

  /// Fade and scale the logo in. Defaults to true except on Android, where
  /// the native splash already shows it.
  final bool? revealLogo;

  @override
  State<SplashView> createState() => _SplashViewState();
}

class _SplashViewState extends State<SplashView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _logoOpacity;
  late final Animation<double> _logoScale;
  late final Animation<double> _glow;
  late final bool _reveal;

  /// The native splash showed other artwork, which the first frame keeps
  /// and then cross-fades from.
  late final bool _handOff;

  /// What the first frame draws.
  SplashArt get _firstArt => _handOff ? widget.nativeArt : widget.art;

  @override
  void initState() {
    super.initState();
    _reveal =
        widget.revealLogo ?? defaultTargetPlatform != TargetPlatform.android;
    _handOff = !_reveal && widget.nativeArt != widget.art;
    // One controller drives the whole entrance, then stops: nothing runs
    // continuously while the splash waits.
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    );
    _logoOpacity = _reveal || _handOff
        ? CurvedAnimation(
            parent: _controller,
            curve: const Interval(0, .7, curve: Curves.easeOut),
          )
        : kAlwaysCompleteAnimation;
    _logoScale = _reveal
        ? Tween<double>(begin: .94, end: 1).animate(
            CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic),
          )
        : kAlwaysCompleteAnimation;
    _glow = CurvedAnimation(
      parent: _controller,
      curve: const Interval(.25, 1, curve: Curves.easeOutCubic),
    );
  }

  /// Whether this launch's first frame has been held for the logo already.
  static bool _heldFirstFrame = false;

  /// Where the native splash shows the logo, Flutter's first frame must
  /// too: an asset decodes asynchronously, so without this the logo was
  /// missing for a few frames between the two. The first frame waits for
  /// the decode (milliseconds; at most [_logoWait]) while the native splash
  /// stays up.
  void _holdFirstFrameForLogo() {
    if (_reveal || _heldFirstFrame) return;
    _heldFirstFrame = true;
    final binding = WidgetsBinding.instance;
    binding.deferFirstFrame();
    unawaited(
      Future.any<void>([
        precacheImage(_logoImage(context, _firstArt), context),
        Future<void>.delayed(_logoWait),
      ]).whenComplete(binding.allowFirstFrame),
    );
  }

  /// Longest the first frame waits for the logo.
  static const _logoWait = Duration(milliseconds: 400);

  /// [art] as drawn: decoded once, at display size.
  ImageProvider _logoImage(BuildContext context, SplashArt art) => ResizeImage(
    AssetImage(SplashSpec.assetFor(art)),
    width: (SplashSpec.logoSize * MediaQuery.devicePixelRatioOf(context))
        .round(),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _holdFirstFrameForLogo();
    // The artwork the cross-fade ends on starts decoding at once.
    if (_handOff) {
      unawaited(precacheImage(_logoImage(context, widget.art), context));
    }
    if (_controller.isAnimating || _controller.isCompleted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    // A plain colored box, not a Scaffold: the logo centers on the whole
    // window, as the native splash does, regardless of system bar insets.
    return ColoredBox(
      color: SplashSpec.background,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: SizedBox.square(
              dimension: SplashSpec.logoSize,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  // Ambient terracotta light: a painted radial gradient, no blur.
                  Positioned(
                    left: -SplashSpec.logoSize,
                    right: -SplashSpec.logoSize,
                    top: -SplashSpec.logoSize,
                    bottom: -SplashSpec.logoSize,
                    child: FadeTransition(
                      opacity: _glow,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: RadialGradient(
                            colors: SplashSpec.glowFor(widget.art),
                            stops: const [0, .45, 1],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // What the native splash showed, fading out under [art].
                  if (_handOff)
                    FadeTransition(
                      opacity: ReverseAnimation(_logoOpacity),
                      child: _artwork(context, widget.nativeArt),
                    ),
                  FadeTransition(
                    opacity: _logoOpacity,
                    child: ScaleTransition(
                      scale: _logoScale,
                      child: _artwork(context, widget.art),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 32,
            right: 32,
            bottom: bottomInset + 56,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: widget.error != null
                  ? _StartupError(
                      key: const ValueKey('error'),
                      message: widget.error!,
                      onRetry: widget.onRetry,
                    )
                  : widget.showProgress
                  ? const _StartupProgress(key: ValueKey('progress'))
                  : const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }
}

Widget _artwork(BuildContext context, SplashArt art) => Image.asset(
  SplashSpec.assetFor(art),
  width: SplashSpec.logoSize,
  height: SplashSpec.logoSize,
  // Decoded once, at display size.
  cacheWidth: (SplashSpec.logoSize * MediaQuery.devicePixelRatioOf(context))
      .round(),
  filterQuality: FilterQuality.medium,
  // The crest is the Reelish logo too, crowned.
  semanticLabel: 'Reelish',
  gaplessPlayback: true,
);

class _StartupProgress extends StatelessWidget {
  const _StartupProgress({super.key});

  @override
  Widget build(BuildContext context) => Center(
    child: SizedBox(
      width: 72,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
          minHeight: 2.5,
          color: GlassTheme.primary,
          backgroundColor: Colors.white.withValues(alpha: .08),
          semanticsLabel: 'Starting Reelish',
        ),
      ),
    ),
  );
}

class _StartupError extends StatelessWidget {
  const _StartupError({super.key, required this.message, this.onRetry});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyle(color: GlassTheme.muted, fontSize: 13, height: 1.45),
      ),
      if (onRetry != null) ...[
        const SizedBox(height: 12),
        FilledButton.tonal(onPressed: onRetry, child: const Text('Try again')),
      ],
    ],
  );
}

/// Restores what the first screen needs, shows [SplashView] meanwhile, and
/// fades to the screen [builder] returns as soon as that work finishes.
///
/// There is no minimum display time. [initialize] should contain only
/// critical, local work; anything optional belongs after the first screen.
/// The progress bar appears only if startup passes [progressDelay], and a
/// startup that passes [timeout] shows a retry instead of an endless splash.
class SplashGate<T> extends StatefulWidget {
  const SplashGate({
    super.key,
    required this.initialize,
    required this.builder,
    this.progressDelay = const Duration(milliseconds: 1200),
    this.timeout = const Duration(seconds: 10),
    this.revealLogo,
    this.art = SplashArt.reelish,
    this.nativeArt = SplashArt.reelish,
  });

  final Future<T> Function() initialize;
  final Widget Function(BuildContext context, T result) builder;
  final Duration progressDelay;
  final Duration timeout;
  final bool? revealLogo;

  /// Passed to [SplashView].
  final SplashArt art;
  final SplashArt nativeArt;

  @override
  State<SplashGate<T>> createState() => _SplashGateState<T>();
}

class _SplashGateState<T> extends State<SplashGate<T>> {
  /// Boxed so a null [T] still counts as finished.
  ({T value})? _result;
  String? _error;
  bool _showProgress = false;
  Timer? _progressTimer;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final attempt = ++_attempt;
    _progressTimer?.cancel();
    _progressTimer = Timer(widget.progressDelay, () {
      if (mounted && attempt == _attempt && _result == null) {
        setState(() => _showProgress = true);
      }
    });
    try {
      final value = await widget.initialize().timeout(widget.timeout);
      // A retry or disposal since this attempt started wins.
      if (!mounted || attempt != _attempt || _result != null) return;
      _progressTimer?.cancel();
      setState(() => _result = (value: value));
    } catch (_) {
      if (!mounted || attempt != _attempt || _result != null) return;
      _progressTimer?.cancel();
      setState(() {
        _showProgress = false;
        _error = 'Reelish could not finish starting.';
      });
    }
  }

  void _retry() {
    setState(() => _error = null);
    _run();
  }

  @override
  void dispose() {
    _progressTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: Duration(milliseconds: reduceMotion ? 0 : 260),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      // The splash fades out with a slight forward drift while the first
      // screen fades in over the same dark background.
      transitionBuilder: (child, animation) {
        final isSplash = child.key == const ValueKey('splash');
        return FadeTransition(
          opacity: animation,
          child: isSplash && !reduceMotion
              ? ScaleTransition(
                  scale: Tween<double>(begin: 1.04, end: 1).animate(animation),
                  child: child,
                )
              : child,
        );
      },
      child: result == null
          ? SplashView(
              key: const ValueKey('splash'),
              showProgress: _showProgress,
              error: _error,
              onRetry: _retry,
              revealLogo: widget.revealLogo,
              art: widget.art,
              nativeArt: widget.nativeArt,
            )
          : KeyedSubtree(
              key: const ValueKey('app'),
              child: widget.builder(context, result.value),
            ),
    );
  }
}
