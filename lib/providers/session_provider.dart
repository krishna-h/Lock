import 'package:flutter/painting.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/media_service.dart';
import '../services/user_service.dart';

/// Currently unlocked user id, or null when locked.
class SessionNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Opens the vault for [pin]. Returns false if the PIN is wrong or locked out.
  Future<bool> unlock(String pin, {void Function(Duration lockout, int attemptsLeft)? onWrong}) async {
    final userId = await UserService.unlock(pin, onWrong: onWrong);
    if (userId == null) return false;
    state = userId;
    return true;
  }

  /// Creates the one and only user for [pin] and opens it.
  Future<void> createUser(String pin) async {
    state = await UserService.create(pin);
  }

  /// Locks the vault: closes the encrypted box, wipes the data key and drops
  /// every decrypted byte (thumbnails, image cache, temp video files).
  Future<void> logout() async {
    final userId = state;
    state = null;
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await MediaService.forgetDecrypted();
    if (userId != null) await UserService.lock(userId);
  }
}

final sessionProvider = NotifierProvider<SessionNotifier, String?>(SessionNotifier.new);
