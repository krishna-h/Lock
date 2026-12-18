import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:photo_manager/photo_manager.dart';

import '../providers/media_provider.dart';
import '../providers/picking_provider.dart';
import '../services/media_service.dart';
import '../theme.dart';
import 'asset_picker_screen.dart';
import 'lock_screen.dart';
import '../services/user_service.dart';
import 'media_viewer_screen.dart';

class GalleryScreen extends ConsumerWidget {
  final VoidCallback onLogout;

  const GalleryScreen({super.key, required this.onLogout});

  static final _picker = ImagePicker();

  /// [externalUi]: the picker is another app (camera), so leaving Pinora for
  /// it mustn't lock. The in-app gallery picker is ours: Home there locks.
  Future<void> _pick(
    BuildContext context,
    WidgetRef ref,
    Future<List<PickedMedia>> Function() picker, {
    bool externalUi = true,
  }) async {
    final picking = ref.read(pickingProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    if (externalUi) picking.state = true;
    try {
      final files = await picker();
      if (files.isEmpty) return;
      // Encrypting: don't lock halfway through.
      picking.state = true;
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(minutes: 5),
          content: Row(
            children: [
              const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 14),
              Text('Adding ${files.length} item(s)…'),
            ],
          ),
        ),
      );
      await ref.read(mediaProvider.notifier).add(files);
      // Drop plain copies the gallery picker exported (iOS) now that they're encrypted.
      await PhotoManager.clearFileCache();
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('${files.length} item(s) added to your vault')));
    } catch (e) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text('Upload failed: $e')));
    } finally {
      // Lifecycle events from the picker can arrive slightly after it returns.
      Future.delayed(const Duration(seconds: 1), () => picking.state = false);
    }
  }

  Future<List<PickedMedia>> _single(Future<XFile?> f) async {
    final x = await f;
    return x == null ? [] : [PickedMedia(x.path)];
  }

  Future<List<PickedMedia>> _fromGallery(BuildContext context, RequestType type) async =>
      await Navigator.of(
        context,
      ).push<List<PickedMedia>>(MaterialPageRoute(builder: (_) => AssetPickerScreen(type: type))) ??
      [];

  Future<void> _toggleInvisiblePin(BuildContext context) async {
    final on = !UserService.invisiblePin;
    await UserService.setInvisiblePin(on);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(on ? 'Invisible PIN on: no dots or key effects while typing' : 'Invisible PIN off')),
    );
  }

  Future<void> _changePin(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final changed = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LockScreen(changePin: true)));
    if (changed == true) messenger.showSnackBar(const SnackBar(content: Text('PIN changed')));
  }

  // No maxWidth/maxHeight/imageQuality: the picker returns the original file,
  // so photos keep the camera's full resolution with no re-compression.
  void _showUploadOptions(BuildContext context, WidgetRef ref) {
    void choose(BuildContext ctx, Future<List<PickedMedia>> Function() picker, {bool externalUi = true}) {
      Navigator.pop(ctx);
      _pick(context, ref, picker, externalUi: externalUi);
    }

    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              const SizedBox(height: 20),
              Text('Add to vault', style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 20),
              Row(
                children: [
                  _UploadOption(
                    icon: Icons.photo_camera_rounded,
                    label: 'Camera',
                    colors: const [Color(0xFF7C6CFF), Color(0xFFB06CFF)],
                    onTap: () => choose(
                      ctx,
                      () => _single(
                        _picker.pickImage(source: ImageSource.camera, preferredCameraDevice: CameraDevice.rear),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  _UploadOption(
                    icon: Icons.photo_library_rounded,
                    label: 'Photos',
                    colors: const [Color(0xFF4FC3F7), Color(0xFF4F8BF7)],
                    onTap: () => choose(ctx, () => _fromGallery(context, RequestType.image), externalUi: false),
                  ),
                  const SizedBox(width: 12),
                  _UploadOption(
                    icon: Icons.video_library_rounded,
                    label: 'Videos',
                    colors: const [Color(0xFFFF6B81), Color(0xFFFF9A6B)],
                    onTap: () => choose(ctx, () => _fromGallery(context, RequestType.video), externalUi: false),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.logout_rounded, color: AppColors.accent),
        title: const Text('Logout?'),
        content: const Text('You will need your PIN to open the vault again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Logout')),
        ],
      ),
    );
    if (ok == true) onLogout();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final media = ref.watch(mediaProvider);
    final items = media.value ?? [];
    final photos = items.where((m) => m.type == MediaType.image).length;
    final videos = items.length - photos;

    return Scaffold(
      floatingActionButton: _GradientFab(onPressed: () => _showUploadOptions(context, ref)),
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(
            pinned: true,
            backgroundColor: AppColors.background,
            surfaceTintColor: Colors.transparent,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('My Vault', style: TextStyle(fontWeight: FontWeight.w800)),
                Text(
                  '$photos photos · $videos videos',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white54),
                ),
              ],
            ),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: PopupMenuButton<String>(
                  tooltip: 'Menu',
                  icon: const Icon(Icons.menu_rounded),
                  color: AppColors.surface,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  onSelected: (v) => switch (v) {
                    'pin' => _changePin(context),
                    'invisible' => _toggleInvisiblePin(context),
                    _ => _confirmLogout(context),
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'pin',
                      child: ListTile(leading: Icon(Icons.password_rounded), title: Text('Change PIN')),
                    ),
                    PopupMenuItem(
                      value: 'invisible',
                      child: ListTile(
                        leading: const Icon(Icons.visibility_off_rounded),
                        title: const Text('Invisible PIN'),
                        trailing: Builder(
                          // Tapping the switch itself acts like tapping the row.
                          builder: (menu) => Switch(
                            value: UserService.invisiblePin,
                            activeTrackColor: AppColors.accent,
                            onChanged: (_) => Navigator.pop(menu, 'invisible'),
                          ),
                        ),
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'logout',
                      child: ListTile(leading: Icon(Icons.logout_rounded), title: Text('Logout')),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (media.isLoading && items.isEmpty)
            const SliverFillRemaining(child: Center(child: CircularProgressIndicator()))
          else if (items.isEmpty)
            SliverFillRemaining(hasScrollBody: false, child: _EmptyState(onAdd: () => _showUploadOptions(context, ref)))
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 100),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                ),
                itemCount: items.length,
                itemBuilder: (_, i) => _Tile(
                  item: items[i],
                  onTap: () => Navigator.of(context).push(
                    PageRouteBuilder(
                      pageBuilder: (_, _, _) => MediaViewerScreen(initialIndex: i),
                      transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
                    ),
                  ),
                  onLongPress: () async {
                    if (await confirmDelete(context)) {
                      await ref.read(mediaProvider.notifier).delete(items[i]);
                    }
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  final MediaItem item;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _Tile({required this.item, required this.onTap, required this.onLongPress});

  @override
  Widget build(BuildContext context) {
    final isVideo = item.type == MediaType.video;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: ColoredBox(
        color: AppColors.surface,
        child: Stack(
          fit: StackFit.expand,
          children: [
            FutureBuilder(
              future: MediaService.thumbnail(item),
              builder: (_, snap) {
                final bytes = snap.data;
                if (bytes != null) return Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true);
                return Container(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF2A1F5C), Color(0xFF0F2A44)],
                    ),
                  ),
                  child: Icon(isVideo ? Icons.videocam_rounded : Icons.photo_rounded, size: 32, color: Colors.white38),
                );
              },
            ),
            if (isVideo) const Center(child: Icon(Icons.play_circle_fill_rounded, size: 40, color: Colors.white)),
            Positioned.fill(
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(onTap: onTap, onLongPress: onLongPress),
              ),
            ),
            if (isVideo || item.isLive)
              Positioned(
                left: 6,
                bottom: 6,
                child: MediaBadge(
                  icon: isVideo ? Icons.videocam_rounded : Icons.motion_photos_on_rounded,
                  label: isVideo ? 'VIDEO' : 'LIVE',
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class MediaBadge extends StatelessWidget {
  final IconData icon;
  final String label;

  const MediaBadge({super.key, required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: Colors.white),
          const SizedBox(width: 3),
          Text(
            label,
            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Colors.white),
          ),
        ],
      ),
    );
  }
}

class _UploadOption extends StatelessWidget {
  final IconData icon;
  final String label;
  final List<Color> colors;
  final VoidCallback onTap;

  const _UploadOption({required this.icon, required this.label, required this.colors, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Material(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Column(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(colors: colors),
                    boxShadow: [BoxShadow(color: colors.first.withValues(alpha: 0.4), blurRadius: 16)],
                  ),
                  child: Icon(icon, color: Colors.white, size: 28),
                ),
                const SizedBox(height: 10),
                Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GradientFab extends StatelessWidget {
  final VoidCallback onPressed;

  const _GradientFab({required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: AppColors.accentGradient,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(color: AppColors.accent.withValues(alpha: 0.5), blurRadius: 20, offset: const Offset(0, 6)),
        ],
      ),
      child: FloatingActionButton.extended(
        onPressed: onPressed,
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        highlightElevation: 0,
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add', style: TextStyle(fontWeight: FontWeight.w700)),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback onAdd;

  const _EmptyState({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(shape: BoxShape.circle, color: AppColors.accent.withValues(alpha: 0.12)),
            child: const Icon(Icons.photo_library_outlined, size: 54, color: AppColors.accent),
          ),
          const SizedBox(height: 24),
          Text(
            'Your vault is empty',
            style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          const Text(
            'Photos and videos you add here stay private on this device.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white60),
          ),
          const SizedBox(height: 24),
          OutlinedButton.icon(
            onPressed: onAdd,
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add photos & videos'),
          ),
        ],
      ),
    );
  }
}

Future<bool> confirmDelete(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.delete_outline_rounded, color: AppColors.error),
      title: const Text('Delete this item?'),
      content: const Text('It will be removed from your vault permanently.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  return ok == true;
}
