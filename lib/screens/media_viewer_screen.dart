import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../providers/media_provider.dart';
import '../providers/picking_provider.dart';
import '../services/media_service.dart';
import '../theme.dart';
import 'gallery_screen.dart';

/// Full-screen, swipeable viewer for photos (pinch / double-tap zoom,
/// hold to play live photos) and videos (with playback controls).
class MediaViewerScreen extends ConsumerStatefulWidget {
  final int initialIndex;

  const MediaViewerScreen({super.key, required this.initialIndex});

  @override
  ConsumerState<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends ConsumerState<MediaViewerScreen> {
  late final _pageController = PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;
  bool _showUi = true;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _delete(MediaItem item) async {
    if (!await confirmDelete(context)) return;
    await ref.read(mediaProvider.notifier).delete(item);
  }

  Future<void> _save(MediaItem item) async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.download_rounded, color: AppColors.accent),
        title: const Text('Save to gallery?'),
        content: Text(
          'A copy of this ${item.type == MediaType.video ? 'video' : 'photo'} will be saved to your phone\'s '
          'gallery. That copy is not encrypted and anyone with your phone can see it.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    // A permission prompt mustn't count as leaving the app.
    final picking = ref.read(pickingProvider.notifier)..state = true;
    try {
      final saved = await MediaService.saveToGallery(item);
      messenger.showSnackBar(
        SnackBar(content: Text(saved ? 'Saved to gallery' : 'Allow photo access in Settings to save')),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not save: $e')));
    } finally {
      Future.delayed(const Duration(seconds: 1), () => picking.state = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(mediaProvider).value ?? [];
    if (items.isEmpty) {
      // Last item deleted. (On logout this route is already being removed.)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop();
      });
      return const Scaffold(backgroundColor: Colors.black);
    }
    final index = _index.clamp(0, items.length - 1);
    final current = items[index];

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          PageView.builder(
            controller: _pageController,
            physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
            itemCount: items.length,
            onPageChanged: (i) => setState(() {
              _index = i;
              _zoomed = false;
            }),
            itemBuilder: (_, i) {
              final item = items[i];
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _showUi = !_showUi),
                child: item.type == MediaType.image
                    ? _PhotoPage(key: ValueKey(item.id), item: item, onZoomChanged: (z) => setState(() => _zoomed = z))
                    : _VideoPage(key: ValueKey(item.id), item: item, active: i == index, showControls: _showUi),
              );
            },
          ),
          _topBar(current, index, items.length),
        ],
      ),
    );
  }

  Widget _topBar(MediaItem item, int index, int count) {
    return AnimatedOpacity(
      opacity: _showUi ? 1 : 0,
      duration: const Duration(milliseconds: 200),
      child: IgnorePointer(
        ignoring: !_showUi,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black87, Colors.transparent],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 24),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Text(
                    '${index + 1} / $count',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                  if (item.isLive) ...[
                    const SizedBox(width: 10),
                    const MediaBadge(icon: Icons.motion_photos_on_rounded, label: 'LIVE · hold to play'),
                  ],
                  const Spacer(),
                  IconButton(
                    tooltip: 'Save to gallery',
                    icon: const Icon(Icons.download_rounded, color: Colors.white),
                    onPressed: () => _save(item),
                  ),
                  IconButton(
                    tooltip: 'Delete',
                    icon: const Icon(Icons.delete_outline_rounded, color: Colors.white),
                    onPressed: () => _delete(item),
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

class _PhotoPage extends StatefulWidget {
  final MediaItem item;
  final ValueChanged<bool> onZoomChanged;

  const _PhotoPage({super.key, required this.item, required this.onZoomChanged});

  @override
  State<_PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<_PhotoPage> with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final _zoomAnim = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  Animation<Matrix4>? _anim;
  Offset _doubleTapAt = Offset.zero;
  bool _zoomed = false;
  late final Future<Uint8List> _bytes = MediaService.imageBytes(widget.item);
  VideoPlayerController? _motion;
  File? _motionTemp;
  bool _motionLoading = false;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransform);
    _zoomAnim.addListener(() => _transform.value = _anim!.value);
  }

  @override
  void dispose() {
    _transform.dispose();
    _zoomAnim.dispose();
    _motion?.dispose();
    _motionTemp?.delete().ignore();
    super.dispose();
  }

  void _onTransform() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed) {
      _zoomed = zoomed;
      widget.onZoomChanged(zoomed);
    }
  }

  void _onDoubleTap() {
    final end = _zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(-_doubleTapAt.dx * 1.5, -_doubleTapAt.dy * 1.5, 0, 1)
            ..scaleByDouble(2.5, 2.5, 1, 1));
    _anim = Matrix4Tween(
      begin: _transform.value,
      end: end,
    ).animate(CurvedAnimation(parent: _zoomAnim, curve: Curves.easeOut));
    _zoomAnim.forward(from: 0);
  }

  Future<void> _playMotion() async {
    if (!widget.item.isLive || _zoomed) return;
    HapticFeedback.mediumImpact();
    var c = _motion;
    if (c == null) {
      if (_motionLoading) return;
      _motionLoading = true;
      File? temp;
      VideoPlayerController? created;
      try {
        temp = await MediaService.motionFile(widget.item);
        created = VideoPlayerController.file(temp!);
        await created.initialize();
      } catch (_) {
        await created?.dispose();
        temp?.delete().ignore();
        return; // clip can't be played: the photo stays as it is
      } finally {
        _motionLoading = false;
      }
      if (!mounted) {
        // Page left while the clip was loading.
        await created.dispose();
        temp.delete().ignore();
        return;
      }
      _motionTemp = temp;
      c = _motion = created;
    }
    await c.seekTo(Duration.zero);
    await c.play();
    if (mounted) setState(() {});
  }

  Future<void> _stopMotion() async {
    await _motion?.pause();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final motion = _motion;
    final playingMotion = motion != null && motion.value.isInitialized && motion.value.isPlaying;
    return GestureDetector(
      onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
      onDoubleTap: _onDoubleTap,
      onLongPressStart: (_) => _playMotion(),
      onLongPressEnd: (_) => _stopMotion(),
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 1,
        maxScale: 6,
        child: SizedBox.expand(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Decrypted in memory only; full resolution (no cacheWidth) for sharp zooming.
              FutureBuilder(
                future: _bytes,
                builder: (_, snap) => snap.hasError
                    ? const _LoadError("This photo can't be opened")
                    : snap.hasData
                    ? Image.memory(
                        snap.data!,
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.high,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => const _LoadError("This photo format isn't supported"),
                      )
                    : const Center(child: CircularProgressIndicator(color: AppColors.accent)),
              ),
              if (playingMotion)
                Center(
                  child: AspectRatio(aspectRatio: motion.value.aspectRatio, child: VideoPlayer(motion)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VideoPage extends ConsumerStatefulWidget {
  final MediaItem item;
  final bool active;
  final bool showControls;

  const _VideoPage({super.key, required this.item, required this.active, required this.showControls});

  @override
  ConsumerState<_VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends ConsumerState<_VideoPage> {
  VideoPlayerController? _video;
  File? _temp;
  bool _failed = false;
  late final _playing = ref.read(videoPlayingProvider.notifier);

  @override
  void initState() {
    super.initState();
    _open();
  }

  /// Tells the idle auto-lock that a video is playing.
  void _onVideoChanged() {
    final playing = _video?.value.isPlaying ?? false;
    if (_playing.state != playing) _playing.state = playing;
  }

  /// Decrypts to a temp file the player can read; deleted on dispose.
  Future<void> _open() async {
    final File temp;
    try {
      temp = await MediaService.videoFile(widget.item);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted) {
      await temp.delete();
      return;
    }
    _temp = temp;
    final controller = VideoPlayerController.file(temp);
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (!mounted) {
      await controller.dispose();
      return;
    }
    controller.addListener(_onVideoChanged);
    setState(() => _video = controller);
    if (widget.active) controller.play();
  }

  VideoPlayerController get _controller => _video!;

  @override
  void didUpdateWidget(_VideoPage old) {
    super.didUpdateWidget(old);
    final v = _video;
    if (!widget.active && v != null && v.value.isPlaying) v.pause();
  }

  @override
  void dispose() {
    _video
      ?..removeListener(_onVideoChanged)
      ..dispose();
    // Providers can't change while the tree is being torn down: defer.
    final playing = _playing;
    Future.microtask(() => playing.state = false);
    _temp?.delete().ignore();
    super.dispose();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  void _togglePlay() {
    final v = _controller.value;
    if (v.position >= v.duration) _controller.seekTo(Duration.zero);
    v.isPlaying ? _controller.pause() : _controller.play();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const _LoadError("This video can't be played");
    if (_video == null) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: AppColors.accent),
            SizedBox(height: 12),
            Text('Decrypting…', style: TextStyle(color: Colors.white70)),
          ],
        ),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: AspectRatio(aspectRatio: _controller.value.aspectRatio, child: VideoPlayer(_controller)),
        ),
        ValueListenableBuilder(
          valueListenable: _controller,
          builder: (_, value, _) {
            final visible = widget.showControls || !value.isPlaying;
            return AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: IgnorePointer(
                ignoring: !visible,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(
                      child: Material(
                        color: Colors.black45,
                        shape: const CircleBorder(),
                        child: IconButton(
                          iconSize: 56,
                          color: Colors.white,
                          icon: Icon(value.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
                          onPressed: _togglePlay,
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Container(
                        decoration: const BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [Colors.black87, Colors.transparent],
                          ),
                        ),
                        child: SafeArea(
                          top: false,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 32, 16, 12),
                            child: Row(
                              children: [
                                Text(_fmt(value.position), style: const TextStyle(color: Colors.white)),
                                Expanded(
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 3,
                                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                                      activeTrackColor: AppColors.accent,
                                      thumbColor: Colors.white,
                                      inactiveTrackColor: Colors.white24,
                                    ),
                                    child: Slider(
                                      value: value.position.inMilliseconds
                                          .clamp(0, value.duration.inMilliseconds)
                                          .toDouble(),
                                      max: value.duration.inMilliseconds.toDouble().clamp(1, double.infinity),
                                      onChanged: (ms) => _controller.seekTo(Duration(milliseconds: ms.round())),
                                    ),
                                  ),
                                ),
                                Text(_fmt(value.duration), style: const TextStyle(color: Colors.white)),
                              ],
                            ),
                          ),
                        ),
                      ),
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
}

/// Shown when an item can't be decrypted or played.
class _LoadError extends StatelessWidget {
  final String message;

  const _LoadError(this.message);

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.broken_image_outlined, size: 56, color: Colors.white38),
          const SizedBox(height: 12),
          Text(message, style: const TextStyle(color: Colors.white70)),
        ],
      ),
    );
  }
}
