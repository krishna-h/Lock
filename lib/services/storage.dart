import 'dart:io';

import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'crypto_service.dart';

/// Hive setup. The user's media box is encrypted with the data key and is
/// only open while the vault is unlocked.
class Storage {
  /// App documents folder; encrypted media lives under `vault/{userId}/`.
  static late final String docsPath;

  static Future<void> init() async {
    await CryptoService.init();
    await Hive.initFlutter();
    docsPath = (await getApplicationDocumentsDirectory()).path;

    final marker = File(p.join(docsPath, '.lock_installed'));
    freshInstall = !await marker.exists();
    if (freshInstall) await marker.create();
  }

  /// True on the first launch after (re)installing. The iOS Keychain outlives
  /// an uninstall but the vault files don't, so stale secrets must be dropped.
  static bool freshInstall = false;

  static String _mediaBoxName(String userId) => 'vault_media_$userId';

  /// mediaId -> {file, ext, type, createdAt, thumb?, motion?, motionExt?}
  static Future<Box<Map>> openMediaBox(String userId) =>
      Hive.openBox<Map>(_mediaBoxName(userId), encryptionCipher: HiveAesCipher(CryptoService.keyBytes));

  static Box<Map> mediaBox(String userId) => Hive.box<Map>(_mediaBoxName(userId));

  static Future<void> closeMediaBox(String userId) async {
    if (Hive.isBoxOpen(_mediaBoxName(userId))) await Hive.box<Map>(_mediaBoxName(userId)).close();
  }
}
