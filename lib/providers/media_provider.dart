import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/media_service.dart';
import 'session_provider.dart';

/// Photos and videos of the unlocked user. Rebuilds when the user changes.
class MediaNotifier extends AsyncNotifier<List<MediaItem>> {
  String? get _userId => ref.read(sessionProvider);

  @override
  Future<List<MediaItem>> build() async {
    final userId = ref.watch(sessionProvider);
    if (userId == null) return [];
    return MediaService.fetchAll(userId);
  }

  Future<void> add(List<PickedMedia> picked) async {
    final userId = _userId;
    if (userId == null || picked.isEmpty) return;
    try {
      for (final m in picked) {
        await MediaService.save(userId, m);
      }
    } finally {
      // Items saved before a failure still show up in the grid.
      if (ref.read(sessionProvider) == userId) state = AsyncData(MediaService.fetchAll(userId));
    }
  }

  Future<void> delete(MediaItem item) async {
    final userId = _userId;
    if (userId == null) return;
    await MediaService.delete(userId, item);
    state = AsyncData([...?state.value]..removeWhere((m) => m.id == item.id));
  }
}

final mediaProvider = AsyncNotifierProvider<MediaNotifier, List<MediaItem>>(MediaNotifier.new);
