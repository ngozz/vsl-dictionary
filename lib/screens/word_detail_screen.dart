import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../l10n/l10n.dart';
import '../main.dart';
import '../models/word.dart';
import '../config.dart' show CdnConfig;
import '../services/download_service.dart' show MediaSource;
import 'home_screen.dart' show FavoriteIcon;

class WordDetailScreen extends StatefulWidget {
  final Word word;
  const WordDetailScreen({super.key, required this.word});

  @override
  State<WordDetailScreen> createState() => _WordDetailScreenState();
}

class _WordDetailScreenState extends State<WordDetailScreen> {
  VideoPlayerController? _controller;
  VideoVariant? _currentVariant;
  Future<void>? _initializeFuture;
  bool _disposed = false;
  bool _failed = false; // could not load or play → error with a Retry

  /// Android: how long to wait for a video's download before streaming it.
  static const _streamAfter = Duration(seconds: 3);

  /// A variant switch is loading behind the video that keeps playing: only
  /// a small corner indicator shows, the swap happens once it is ready.
  bool _switching = false;

  /// The variant list is known: media manifest and catalog have loaded.
  /// Until then an empty list means "not known yet", not "no video".
  bool _resolved = false;

  /// Bumped by every [_selectVariant]: a load whose generation is no longer
  /// current is stale and may only release its own controller.
  int _loadGen = 0;

  /// Every controller created and not yet disposed (current, the one being
  /// replaced, and any stale in-flight loads), so none can leak.
  final Set<VideoPlayerController> _live = {};

  /// New key per created surface; bumped after exiting fullscreen because on
  /// web the recycled platform view can end up with an empty texture.
  Key _surfaceKey = UniqueKey();

  Word get _word => widget.word;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _disposed = true;
    // Also the previous / in-flight controllers a pending load still holds.
    for (final c in _live.toList()) {
      _release(c);
    }
    _restoreUi();
    super.dispose();
  }

  /// Disposes [c] once, whoever gets there first.
  void _release(VideoPlayerController? c) {
    if (c != null && _live.remove(c)) unawaited(c.dispose());
  }

  /// A stale load releases only its own controller — and not while the
  /// screen still shows it (the previous variant stays up while the next one
  /// loads or, on iOS, downloads); the load that replaces it releases it
  /// then.
  void _dropStale(VideoPlayerController c) {
    if (!identical(c, _controller)) _release(c);
  }

  Future<void> _init() async {
    try {
      // Media manifest (file names only) is loaded lazily, on first word
      // opened. The download service may still be starting (home does not
      // wait for it): the lite variant list comes from its catalog
      // (canStream / hasVideo), and playback from its verified copies. Its
      // download queue, which can take much longer to start, is not needed.
      await Future.wait([App.media.load(), App.downloads.ready]);
      if (_disposed) return;
      _resolved = true; // the next setState (select or fail) shows it
      final v = App.media.bestVariant(
          _word.id, App.settings.defaultRegion.variant);
      if (v == null) {
        _markFailed(); // no video at all: empty state, not a spinner
        return;
      }
      _selectVariant(v);
    } catch (_) {
      _resolved = true;
      if (!_disposed) _markFailed();
    }
  }

  /// Nothing to play: release the controllers and show the error (or, for a
  /// word without videos, the empty state) instead of a spinner. Only called
  /// for the current load, so nothing alive is worth keeping.
  void _markFailed() {
    _controller = null;
    _initializeFuture = null;
    _failed = true;
    _switching = false;
    if (mounted) setState(() {});
    for (final c in _live.toList()) {
      _release(c);
    }
  }

  void _retry() {
    final v = _currentVariant;
    if (v != null) {
      _selectVariant(v);
    } else {
      setState(() => _failed = false);
      _init();
    }
  }

  /// Loads and plays [v]. Android and iOS fetch the whole (tiny) video first
  /// and play the local file (see [_downloadThenPlay]); [stream] skips that.
  void _selectVariant(VideoVariant v, {bool stream = false}) {
    if (_disposed) return;
    final gen = ++_loadGen; // every earlier load is stale from here on
    final asset = App.media.videoAsset(_word.id, v);
    final src = App.media.videoSource(_word.id, v);
    if (src == MediaSource.asset && asset == null) {
      _markFailed();
      return;
    }
    // Gapless switch: a video that is already up keeps playing until the
    // next one is initialised, then the two swap in one frame. The first
    // load (and a load after a failure) shows the spinner as before.
    final keep = !_failed && _controller?.value.isInitialized == true;
    // Carry the playback speed across variant switches so the 0.5× pill
    // stays in sync (it reads speed from the controller).
    final startSpeed = _controller?.value.playbackSpeed ?? 1.0;
    setState(() {
      _currentVariant = v;
      _failed = false;
      _switching = keep;
      if (!keep) _surfaceKey = UniqueKey();
    });
    // mixWithOthers: videos are silent; never steal audio focus from other
    // apps (e.g. interrupt Spotify) when the player initializes on iOS.
    final VideoPlayerController controller;
    switch (src) {
      case MediaSource.localFile:
        controller = VideoPlayerController.file(
            App.downloads.fileFor(App.media.videoName(_word.id, v)),
            videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
      case MediaSource.network:
        if (!kIsWeb && !stream && (Platform.isAndroid || Platform.isIOS)) {
          // The previous variant keeps playing while the download runs.
          final download = _downloadThenPlay(v, gen);
          if (!keep) {
            // Nothing worth keeping on screen: the spinner waits for the
            // download (an unfinished first load is stale from here on).
            _controller = null;
            _initializeFuture = download;
          }
          return;
        }
        controller = VideoPlayerController.networkUrl(
            Uri.parse(
                '${CdnConfig.baseUrl}/videos/${App.media.videoName(_word.id, v)}.mp4'),
            videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
      default: // bundled asset (full flavor)
        controller = VideoPlayerController.asset(asset!,
            videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
    }
    _live.add(controller);
    // A kept video stays the shown controller until the swap below.
    if (!keep) _controller = controller;
    final init = controller.initialize().then((_) async {
      // The screen may have been popped mid-initialization (State.dispose
      // released every live controller).
      if (_disposed) return;
      // Another variant was picked meanwhile: that load owns the screen.
      if (gen != _loadGen) return _dropStale(controller);
      // The kept video's speed now (the pill may have been used meanwhile).
      final speed =
          keep ? _controller?.value.playbackSpeed ?? startSpeed : startSpeed;
      await controller.setLooping(true);
      await controller.play();
      if (speed != 1.0) {
        await controller.setPlaybackSpeed(speed);
        // iOS: AVPlayer resets the rate on play() (Apple's own TV app
        // shares this quirk) — re-assert once playback is actually running.
        var applied = false;
        late final VoidCallback l;
        l = () {
          if (applied) {
            controller.removeListener(l);
            return;
          }
          final v = controller.value;
          if (v.isPlaying && !v.isBuffering && v.position > Duration.zero) {
            applied = true;
            controller.removeListener(l);
            // Unless the user picked another speed in the meantime.
            if (v.playbackSpeed == speed) controller.setPlaybackSpeed(speed);
          }
        };
        controller.addListener(l);
      }
      if (_disposed) return;
      if (gen != _loadGen) return _dropStale(controller);
      // Current: swap it in, then release the controller it replaced and
      // any stale load still pending — after the frame that stops showing
      // them, so no surface ever paints a disposed controller.
      final replaced = [
        for (final c in _live)
          if (c != controller) c,
      ];
      if (mounted) {
        setState(() {
          _controller = controller;
          _switching = false;
          if (keep) _surfaceKey = UniqueKey(); // fresh surface, new texture
        });
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final c in replaced) {
          if (c != _controller) _release(c);
        }
      });
    }).catchError((Object e) {
      if (_disposed) return; // State.dispose already released everything
      // A stale load only cleans up after itself.
      if (gen != _loadGen) return _dropStale(controller);
      // Drop the failed controller so the surface shows the error instead
      // of an eternal spinner, and release its platform resources.
      _markFailed();
    });
    // The surface's FutureBuilder follows the first load; a kept video
    // needs no spinner.
    if (!keep) _initializeFuture = init;
  }

  /// Android and iOS: fetch the whole (tiny) video, then play the local file.
  /// AVPlayer can't play the CDN's streams (it answers range requests with
  /// 200), and ExoPlayer requests a streamed video again for every loop.
  /// Android still streams when the fetch fails or is slow; a slow one goes
  /// on, for the next time.
  ///
  /// On a first load the surface shows its spinner while this runs (the
  /// controller stays null); on a switch the previous variant keeps playing.
  Future<void> _downloadThenPlay(VideoVariant v, int gen) async {
    var fetch =
        App.downloads.ensureDownloaded(App.media.videoName(_word.id, v));
    final canStream = Platform.isAndroid;
    if (canStream) fetch = fetch.timeout(_streamAfter, onTimeout: () => false);
    await fetch;
    // Stale: another variant was picked meanwhile and owns the screen; this
    // path holds no controller of its own.
    if (_disposed || gen != _loadGen) return;
    if (App.media.videoSource(_word.id, v) == MediaSource.localFile) {
      _selectVariant(v);
    } else if (canStream) {
      _selectVariant(v, stream: true);
    } else {
      _markFailed();
    }
  }

  Future<void> _toggleSlow() async {
    final c = _controller;
    if (c == null) return;
    await c.setPlaybackSpeed(c.value.playbackSpeed < 1.0 ? 1.0 : 0.5);
    if (!mounted || _controller != c) return;
    if (!c.value.isPlaying) await c.play();
  }

  void _enterFullscreen() {
    final c = _controller;
    // Not mid-switch: the swap would release the controller fullscreen shows.
    if (c == null || !c.value.isInitialized || _switching) return;
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    Navigator.of(context).push(
      PageRouteBuilder(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (_, _, _) =>
            _FullscreenVideo(controller: c, onSlow: _toggleSlow),
        transitionsBuilder: (_, anim, _, child) =>
            FadeTransition(opacity: anim, child: child),
      ),
    ).then((_) {
      _restoreUi();
      // Force a fresh video surface; fixes the empty-frame bug on web.
      if (!mounted) return;
      final resume = c.value.isPlaying; // respect a pause made in fullscreen
      setState(() => _surfaceKey = UniqueKey());
      if (resume) c.play();
    });
  }

  void _restoreUi() {
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final english = App.settings.showsEnglish; // headword language
    final bilingual = App.settings.isMixed; // + Vietnamese companion
    // Hoisted so variant switches / play-state rebuilds don't re-scan the
    // asset manifest several times per build.
    final images = App.media.imageAssets(_word);
    final variants = VideoVariant.values
        .where((v) => App.media.hasVideo(_word.id, v))
        .toList();
    // Staying vertical in landscape too (no horizontal split): everything
    // centers and gets a width cap so the video never becomes a giant strip.
    final maxW = MediaQuery.of(context).size.width > 750 ? 980.0 : 720.0;
    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxW),
            child: CustomScrollView(
              slivers: [
                SliverAppBar(
                  pinned: true,
                  toolbarHeight: english && bilingual && _word.hasEnglishWord()
                      ? 72
                      : kToolbarHeight,
                  backgroundColor: theme.scaffoldBackgroundColor,
                  surfaceTintColor: Colors.transparent,
                  // English modes: English gloss as the title. Mixed keeps
                  // the Vietnamese word beneath; pure English drops it.
                  // Vietnamese mode: the original single-line title only.
                  title: english && _word.hasEnglishWord()
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _word.wordEn,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (bilingual)
                              Text(
                                _word.word,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                          ],
                        )
                      : Text(
                          _word.word,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                  actions: [
                    FavoriteIcon(
                        word: _word, padding: const EdgeInsets.only(right: 12)),
                  ],
                ),
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      _regionSelector(variants),
                      const SizedBox(height: 12),
                      _buildVideoBlock(variants),
                      const SizedBox(height: 16),
                      if (_word.hasDescription() ||
                          (english && _word.hasEnglishDescription())) ...[
                        _buildDescription(
                            english: english, bilingual: bilingual),
                        const SizedBox(height: 12),
                      ],
                      if (images.isNotEmpty) ...[
                        _buildImages(images),
                        const SizedBox(height: 24),
                      ],
                    ]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---- Video block: FIXED 16:9 canvas; load state renders inside it ----
  Widget _buildVideoBlock(List<VideoVariant> variants) {
    Widget inner;
    if (variants.isEmpty && !_resolved) {
      inner = const Center(child: CircularProgressIndicator());
    } else if (variants.isEmpty) {
      inner = _VideoMessage(
          icon: Icons.videocam_off_outlined, text: context.l10n.videoMissing);
    } else {
      inner = VideoSurface(
        key: _surfaceKey,
        controller: _controller,
        initializeFuture: _initializeFuture,
        failed: _failed,
        onRetry: _retry,
        onSlow: _toggleSlow,
        onFullscreen: _enterFullscreen,
      );
    }
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Container(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: Stack(
            fit: StackFit.expand,
            children: [
              inner,
              // Next variant loading behind the playing one.
              if (_switching)
                const Positioned(
                  top: 10,
                  right: 10,
                  child: IgnorePointer(child: _CornerProgress()),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _regionSelector(List<VideoVariant> variants) {
    if (variants.length <= 1) return const SizedBox.shrink();
    final l = context.l10n;
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<VideoVariant>(
        segments: [
          for (final v in variants)
            ButtonSegment(
              value: v,
              label: Text(switch (v) {
                VideoVariant.main => l.variantMain,
                VideoVariant.north => l.variantNorth,
                VideoVariant.central => l.variantCentral,
                VideoVariant.south => l.variantSouth,
              }),
            ),
        ],
        selected: {_currentVariant ?? variants.first},
        // After a failure, tapping the selected region (which then empties
        // the selection) tries again.
        emptySelectionAllowed: _failed,
        onSelectionChanged: (sel) =>
            sel.isEmpty ? _retry() : _selectVariant(sel.first),
        showSelectedIcon: false,
      ),
    );
  }

  Widget _buildDescription(
      {required bool english, required bool bilingual}) {
    final theme = Theme.of(context);
    final vi = _word.description.trim();
    // Vietnamese mode shows the original Vietnamese-only card; pure English
    // shows the English definition with the Vietnamese text only as fallback
    // when a translation is missing.
    final en = english ? _word.descriptionEn.trim() : '';
    final hasEn = en.isNotEmpty;
    final viUnder = hasEn && bilingual; // Mixed: Vietnamese underneath
    // Vietnamese text is shown when it is all there is (any language) or as
    // the Mixed companion line — never in pure English when a translation
    // exists.
    final showVi = vi.isNotEmpty && (!hasEn || viUnder);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: theme.colorScheme.surfaceContainerHighest),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.l10n.meaning,
              style: theme.textTheme.labelLarge
                  ?.copyWith(color: theme.colorScheme.primary)),
          const SizedBox(height: 6),
          if (hasEn)
            Text(en, style: theme.textTheme.bodyMedium),
          if (viUnder && showVi) const SizedBox(height: 6),
          if (showVi)
            Text(
              vi,
              style: viUnder
                  ? theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    )
                  : theme.textTheme.bodyMedium,
            ),
        ],
      ),
    );
  }

  Widget _buildImages(List<String> images) =>
      _ImageCarousel(key: ValueKey(_word.id), images: images);
}

/// Icon and text in place of the video, with a Retry button when there is
/// something to retry.
class _VideoMessage extends StatelessWidget {
  final IconData icon;
  final String text;
  final VoidCallback? onRetry;
  const _VideoMessage({required this.icon, required this.text, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: theme.colorScheme.outline),
            const SizedBox(height: 8),
            Text(
              text,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(context.l10n.retry),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Small spinner in a dark disc, readable on any video frame.
class _CornerProgress extends StatelessWidget {
  const _CornerProgress();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 28,
      height: 28,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .45),
        shape: BoxShape.circle,
      ),
      child: const CircularProgressIndicator(
        strokeWidth: 2,
        color: Colors.white,
      ),
    );
  }
}

/// Swipeable illustrations (pinch to zoom). Dots in theme colors show the
/// page and still jump to an image when tapped. A zoomed image pans instead
/// of swiping; it resets when the page changes.
class _ImageCarousel extends StatefulWidget {
  final List<String> images;
  const _ImageCarousel({super.key, required this.images});

  @override
  State<_ImageCarousel> createState() => _ImageCarouselState();
}

class _ImageCarouselState extends State<_ImageCarousel> {
  final PageController _pages = PageController();
  late List<TransformationController> _zoom = _zoomControllers();
  int _index = 0;
  bool _zoomed = false;

  List<TransformationController> _zoomControllers() => [
        for (var i = 0; i < widget.images.length; i++)
          TransformationController(),
      ];

  @override
  void didUpdateWidget(_ImageCarousel old) {
    super.didUpdateWidget(old);
    if (old.images.length != widget.images.length) {
      for (final z in _zoom) {
        z.dispose();
      }
      _zoom = _zoomControllers();
      _index = _index.clamp(0, widget.images.length - 1);
      _zoomed = false;
    }
  }

  @override
  void dispose() {
    _pages.dispose();
    for (final z in _zoom) {
      z.dispose();
    }
    super.dispose();
  }

  void _onPageChanged(int i) {
    // Leave the previous image as it was found.
    _zoom[_index].value = Matrix4.identity();
    setState(() {
      _index = i;
      _zoomed = false;
    });
  }

  void _onZoomEnd(int i) {
    final zoomed = _zoom[i].value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
  }

  @override
  Widget build(BuildContext context) {
    final images = widget.images;
    final cs = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          children: [
            Positioned.fill(
              child: PageView.builder(
                controller: _pages,
                itemCount: images.length,
                // A zoomed image owns horizontal drags (panning).
                physics: _zoomed
                    ? const NeverScrollableScrollPhysics()
                    : const PageScrollPhysics(),
                onPageChanged: _onPageChanged,
                itemBuilder: (_, i) => InteractiveViewer(
                  transformationController: _zoom[i],
                  maxScale: 5,
                  onInteractionEnd: (_) => _onZoomEnd(i),
                  child: Image.asset(images[i], fit: BoxFit.contain),
                ),
              ),
            ),
            if (images.length > 1)
              Positioned(
                right: 8,
                top: 8,
                child: Row(
                  children: [
                    for (var i = 0; i < images.length; i++)
                      IconButton(
                        tooltip: '${i + 1}/${images.length}',
                        icon: Icon(
                          i == _index ? Icons.circle : Icons.circle_outlined,
                          size: 14,
                          color: i == _index ? cs.primary : cs.outline,
                        ),
                        onPressed: () => _pages.animateToPage(
                          i,
                          duration: const Duration(milliseconds: 250),
                          curve: Curves.easeOut,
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

/// Renders inside the fixed 16:9 canvas. Shows spinner while initializing and
/// never changes the canvas geometry. [initializeFuture] only triggers the
/// rebuild: an initialised controller shows at once, so a fresh surface for
/// an already-playing controller (variant swap) never flashes the spinner.
class VideoSurface extends StatelessWidget {
  final VideoPlayerController? controller;
  final Future<void>? initializeFuture;
  final bool failed;
  final VoidCallback onRetry;
  final VoidCallback onSlow;
  final VoidCallback onFullscreen;

  const VideoSurface({
    super.key,
    required this.controller,
    required this.initializeFuture,
    required this.failed,
    required this.onRetry,
    required this.onSlow,
    required this.onFullscreen,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: initializeFuture,
      builder: (context, snap) {
        if (failed) {
          return _VideoMessage(
              icon: Icons.error_outline,
              text: context.l10n.videoError,
              onRetry: onRetry);
        }
        final ready = controller?.value.isInitialized == true;
        if (!ready) return const Center(child: CircularProgressIndicator());
        final ctl = controller!;
        return Stack(
          fit: StackFit.expand,
          children: [
            _VideoFrame(controller: ctl),
            VideoControls(
              controller: ctl,
              onSlow: onSlow,
              isFullscreen: false,
              onFullscreen: onFullscreen,
            ),
          ],
        );
      },
    );
  }
}

class _VideoFrame extends StatelessWidget {
  final VideoPlayerController controller;
  const _VideoFrame({required this.controller});

  @override
  Widget build(BuildContext context) {
    final size = controller.value.size;
    return FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: size.width <= 0 ? 1920.0 : size.width,
        height: size.height <= 0 ? 1080.0 : size.height,
        child: VideoPlayer(controller),
      ),
    );
  }
}

/// Compact control bar: [play] [——seek——] [0:01 / 0:03] [0.5×] [fullscreen]
/// Tap the video to show/hide. Auto-hides while playing.
class VideoControls extends StatefulWidget {
  final VideoPlayerController controller;
  final VoidCallback onSlow;
  final VoidCallback onFullscreen; // enter, or exit when isFullscreen
  final bool isFullscreen;

  const VideoControls({
    super.key,
    required this.controller,
    required this.onSlow,
    required this.onFullscreen,
    required this.isFullscreen,
  });

  @override
  State<VideoControls> createState() => _VideoControlsState();
}

class _VideoControlsState extends State<VideoControls> {
  static const _hideAfter = Duration(seconds: 3);
  Timer? _hideTimer;
  bool _visible = true;
  double? _dragMs; // non-null while scrubbing

  @override
  void initState() {
    super.initState();
    _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(_hideAfter, () {
      if (mounted && widget.controller.value.isPlaying && _dragMs == null) {
        setState(() => _visible = false);
      }
    });
  }

  void _poke() {
    if (!_visible) setState(() => _visible = true);
    _scheduleHide();
  }

  Future<void> _togglePlay(VideoPlayerValue v, bool ended) async {
    final c = widget.controller;
    if (ended) {
      await c.seekTo(Duration.zero);
      await c.play();
    } else if (v.isPlaying) {
      await c.pause();
    } else {
      await c.play();
    }
    if (!mounted) return;
    _poke();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: widget.controller,
      builder: (context, value, _) {
        final l = context.l10n;
        final durMs = value.duration.inMilliseconds;
        final maxMs = durMs > 0 ? durMs.toDouble() : 1.0;
        final posMs = (_dragMs ?? value.position.inMilliseconds.toDouble())
            .clamp(0.0, maxMs);
        final ended = durMs > 0 &&
            !value.isPlaying &&
            value.position.inMilliseconds >= durMs - 50;
        final show = _visible || !value.isPlaying || _dragMs != null;
        final slow = value.playbackSpeed < 1.0;

        Widget bar = Padding(
          padding: EdgeInsets.fromLTRB(4, 0, 4, widget.isFullscreen ? 8 : 2),
          child: Row(
            children: [
              _BarButton(
                icon: ended
                    ? Icons.replay
                    : value.isPlaying
                        ? Icons.pause
                        : Icons.play_arrow,
                tooltip: ended
                    ? l.replay
                    : value.isPlaying
                        ? l.pause
                        : l.play,
                onPressed: () => _togglePlay(value, ended),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    activeTrackColor: Colors.white,
                    inactiveTrackColor: Colors.white30,
                    thumbColor: Colors.white,
                    overlayColor: Colors.white24,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 5,
                      elevation: 0,
                      pressedElevation: 0,
                    ),
                    overlayShape:
                        const RoundSliderOverlayShape(overlayRadius: 12),
                  ),
                  child: Slider(
                    min: 0,
                    max: maxMs,
                    value: posMs,
                    onChangeStart: (v) => setState(() => _dragMs = v),
                    onChanged: (v) {
                      setState(() => _dragMs = v);
                      widget.controller
                          .seekTo(Duration(milliseconds: v.round()));
                    },
                    onChangeEnd: (_) {
                      setState(() => _dragMs = null);
                      _scheduleHide();
                    },
                  ),
                ),
              ),
              Text(
                '${_fmt(Duration(milliseconds: posMs.round()))} / ${_fmt(value.duration)}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              _SpeedPill(
                active: slow,
                onTap: () {
                  widget.onSlow();
                  _poke();
                },
              ),
              _BarButton(
                icon: widget.isFullscreen
                    ? Icons.fullscreen_exit
                    : Icons.fullscreen,
                tooltip: widget.isFullscreen ? l.exitFullscreen : l.fullscreen,
                onPressed: widget.onFullscreen,
              ),
            ],
          ),
        );
        if (widget.isFullscreen) bar = SafeArea(top: false, child: bar);

        return Stack(
          fit: StackFit.expand,
          children: [
            // Tap target for the video itself (sibling of the bar, so taps on
            // the bar never reach it).
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  setState(() => _visible = !_visible);
                  if (_visible) _scheduleHide();
                },
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                ignoring: !show,
                child: AnimatedOpacity(
                  opacity: show ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.transparent,
                          Colors.black.withValues(alpha: .7),
                        ],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 14), // gradient room
                      child: bar,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

class _BarButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  const _BarButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon),
      iconSize: 22,
      color: Colors.white,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      visualDensity: VisualDensity.compact,
    );
  }
}

class _SpeedPill extends StatelessWidget {
  final bool active;
  final VoidCallback onTap;
  const _SpeedPill({required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final fg = active ? Colors.black87 : Colors.white;
    return Semantics(
      button: true,
      label: context.l10n.slowMotion,
      child: Material(
        color: active ? Colors.white : Colors.white24,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.slow_motion_video, size: 14, color: fg),
                const SizedBox(width: 3),
                Text('0.5×',
                    style: TextStyle(
                        color: fg, fontSize: 11, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FullscreenVideo extends StatelessWidget {
  final VideoPlayerController controller;
  final VoidCallback onSlow;

  const _FullscreenVideo({required this.controller, required this.onSlow});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _VideoFrame(controller: controller),
          VideoControls(
            controller: controller,
            onSlow: onSlow,
            isFullscreen: true,
            onFullscreen: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}
