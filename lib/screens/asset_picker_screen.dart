import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_manager/photo_manager.dart';

import '../providers/picking_provider.dart';

import '../services/media_service.dart';
import '../theme.dart';

/// In-app gallery picker for photos (incl. live photos) or videos. Pops
/// with the selected assets as original files, plus live photo clips.
class AssetPickerScreen extends ConsumerStatefulWidget {
  final RequestType type;

  const AssetPickerScreen({super.key, required this.type});

  @override
  ConsumerState<AssetPickerScreen> createState() => _AssetPickerScreenState();
}

class _AssetPickerScreenState extends ConsumerState<AssetPickerScreen> {
  static const _pageSize = 120;

  AssetPathEntity? _album;
  final _assets = <AssetEntity>[];
  final _selected = <AssetEntity>[];
  final _thumbs = <String, Future<Uint8List?>>{};
  PermissionState? _permission;
  int _page = 0;
  bool _hasMore = true;
  bool _loadingPage = false;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final permission = await _systemUi(PhotoManager.requestPermissionExtend);
    if (!mounted) return;
    setState(() => _permission = permission);
    if (!permission.hasAccess) return;

    final albums = await PhotoManager.getAssetPathList(type: widget.type, onlyAll: true, filterOption: _newestFirst);
    if (!mounted) return;
    if (albums.isEmpty) {
      setState(() => _hasMore = false);
      return;
    }
    _album = albums.first;
    await _loadMore();
    PhotoManager.addChangeCallback(_onGalleryChanged);
    PhotoManager.startChangeNotify();
  }

  Future<void> _loadMore() async {
    final album = _album;
    if (album == null || _loadingPage || !_hasMore) return;
    _loadingPage = true;
    try {
      final page = await album.getAssetListPaged(page: _page, size: _pageSize);
      if (!mounted) return;
      setState(() {
        _assets.addAll(page);
        _page++;
        _hasMore = page.length == _pageSize;
      });
    } finally {
      _loadingPage = false;
    }
  }

  /// System permission screens take Pinora to the background: don't lock for them.
  Future<T> _systemUi<T>(Future<T> Function() action) async {
    final picking = ref.read(pickingProvider.notifier)..state = true;
    try {
      return await action();
    } finally {
      Future.delayed(const Duration(seconds: 1), () => picking.state = false);
    }
  }

  /// Most recent first. Android: by the time the photo was taken, falling back
  /// to when it was added (copied/downloaded files have a late "added" date).
  /// iOS's creation date already is the capture date.
  static PMFilter get _newestFirst => CustomFilter.sql(
    where: '',
    orderBy: [
      Platform.isAndroid
          ? const OrderByItem.desc('COALESCE(datetaken, date_added * 1000)')
          : OrderByItem.desc(CustomColumns.base.createDate),
    ],
  );

  /// New photos (e.g. a screenshot taken meanwhile) show up without reopening.
  void _onGalleryChanged(MethodCall _) => _reload();

  Future<void> _reload() async {
    if (_loadingPage || _album == null || _exporting) return;
    // Counts as a page load so scrolling can't append to the list meanwhile.
    _loadingPage = true;
    try {
      final albums = await PhotoManager.getAssetPathList(type: widget.type, onlyAll: true, filterOption: _newestFirst);
      if (!mounted || albums.isEmpty) return;
      final firstPage = await albums.first.getAssetListPaged(page: 0, size: _pageSize);
      if (!mounted) return;
      setState(() {
        _album = albums.first;
        _assets
          ..clear()
          ..addAll(firstPage);
        // Items deleted from the phone's gallery can't be added any more.
        _selected.retainWhere(firstPage.contains);
        _page = 1;
        _hasMore = firstPage.length == _pageSize;
      });
    } catch (_) {
      // Keep showing the current list.
    } finally {
      _loadingPage = false;
    }
  }

  @override
  void dispose() {
    PhotoManager.removeChangeCallback(_onGalleryChanged);
    PhotoManager.stopChangeNotify();
    super.dispose();
  }

  bool get _isVideo => widget.type == RequestType.video;

  Future<Uint8List?> _thumb(AssetEntity a) =>
      _thumbs[a.id] ??= a.thumbnailDataWithSize(const ThumbnailSize.square(300), quality: 85);

  void _toggle(AssetEntity a) => setState(() => _selected.contains(a) ? _selected.remove(a) : _selected.add(a));

  Future<void> _done() async {
    setState(() => _exporting = true);
    final picked = <PickedMedia>[];
    var failed = 0;
    for (final a in [..._selected]) {
      try {
        // Original file: full resolution, no re-compression (HEIC/JPEG/MOV/MP4).
        final file = await a.originFile;
        if (file == null) {
          failed++;
          continue;
        }
        // iOS live photo: the subtype file is its .mov clip. Android motion
        // photos carry the clip inside the JPEG and are extracted on save.
        final motion = a.isLivePhoto ? await a.originFileWithSubtype : null;
        final thumb = await a.thumbnailDataWithSize(const ThumbnailSize(480, 480), quality: 85);
        picked.add(PickedMedia(file.path, motionPath: motion?.path, thumbnail: thumb));
      } catch (_) {
        failed++; // e.g. an iCloud original that couldn't be downloaded
      }
    }
    if (!mounted) return;
    if (picked.isEmpty) {
      setState(() => _exporting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't read the selected items. Try again.")),
      );
      return;
    }
    if (failed > 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$failed item(s) could not be read')));
    }
    Navigator.of(context).pop(picked);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _selected.isEmpty ? (_isVideo ? 'Select videos' : 'Select photos') : '${_selected.length} selected',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        leading: IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.of(context).pop()),
      ),
      floatingActionButton: _selected.isEmpty || _exporting
          ? null
          : FloatingActionButton.extended(
              onPressed: _done,
              backgroundColor: AppColors.accent,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.check_rounded),
              label: Text('Add ${_selected.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
      body: Stack(
        children: [
          _body(),
          if (_exporting)
            const ColoredBox(
              color: Colors.black54,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: AppColors.accent),
                    SizedBox(height: 16),
                    Text('Preparing originals…'),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body() {
    final permission = _permission;
    if (permission == null) return const Center(child: CircularProgressIndicator());
    if (!permission.hasAccess) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.photo_library_outlined, size: 56, color: AppColors.accent),
              const SizedBox(height: 16),
              const Text('Allow access to your photos', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text(
                'Pinora needs photo access to add items to your vault.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 20),
              FilledButton(onPressed: () => _systemUi(PhotoManager.openSetting), child: const Text('Open Settings')),
            ],
          ),
        ),
      );
    }
    if (_assets.isEmpty) {
      return _hasMore
          ? const Center(child: CircularProgressIndicator())
          : Center(
              child: Text(
                _isVideo ? 'No videos found' : 'No photos found',
                style: const TextStyle(color: Colors.white60),
              ),
            );
    }
    return Column(
      children: [
        if (permission == PermissionState.limited)
          ListTile(
            dense: true,
            leading: const Icon(Icons.info_outline_rounded, color: AppColors.accent2),
            title: const Text('You gave access to some photos only'),
            trailing: TextButton(onPressed: () => _systemUi(PhotoManager.presentLimited), child: const Text('Manage')),
          ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n.metrics.extentAfter < 800) _loadMore();
              return false;
            },
            child: GridView.builder(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 96),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                mainAxisSpacing: 3,
                crossAxisSpacing: 3,
              ),
              itemCount: _assets.length,
              itemBuilder: (_, i) => _assetTile(_assets[i]),
            ),
          ),
        ),
      ],
    );
  }

  Widget _assetTile(AssetEntity a) {
    final index = _selected.indexOf(a);
    final selected = index >= 0;
    return GestureDetector(
      onTap: () => _toggle(a),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: FutureBuilder(
              future: _thumb(a),
              builder: (_, snap) => snap.data == null
                  ? const ColoredBox(color: AppColors.surface)
                  : Image.memory(snap.data!, fit: BoxFit.cover, gaplessPlayback: true),
            ),
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: selected ? Colors.black38 : Colors.transparent,
              border: Border.all(color: selected ? AppColors.accent : Colors.transparent, width: 3),
            ),
          ),
          Positioned(
            top: 5,
            right: 5,
            child: Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? AppColors.accent : Colors.black26,
                border: Border.all(color: Colors.white, width: 1.5),
              ),
              child: selected
                  ? Text('${index + 1}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700))
                  : null,
            ),
          ),
          if (a.type == AssetType.video || a.isLivePhoto)
            Positioned(
              left: 5,
              bottom: 5,
              child: Row(
                children: [
                  Icon(
                    a.isLivePhoto ? Icons.motion_photos_on_rounded : Icons.videocam_rounded,
                    size: 14,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    a.isLivePhoto ? 'LIVE' : _fmt(a.videoDuration),
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, shadows: [Shadow(blurRadius: 4)]),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _fmt(Duration d) => '${d.inMinutes}:${d.inSeconds.remainder(60).toString().padLeft(2, '0')}';
}
