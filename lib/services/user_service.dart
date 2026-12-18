import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'crypto_service.dart';
import 'key_vault.dart';
import 'storage.dart';

class UserAlreadyExistsException implements Exception {}

/// The app has exactly one user, created once with a 6-digit PIN.
/// Unlocking derives the data key from the PIN (see [KeyVault]); wrong
/// guesses are rate-limited with lockouts that survive app restarts.
class UserService {
  static const _attemptsPerLockout = 5;
  static const _lockouts = [Duration(seconds: 30), Duration(minutes: 5), Duration(minutes: 30), Duration(hours: 1)];

  static bool _hasUser = false;
  static bool get hasUser => _hasUser;

  static Future<void> init() async {
    if (Storage.freshInstall) {
      // Keychain leftovers from a previous install point at deleted files.
      await KeyVault.reset();
      await _Legacy.remove();
    }
    _hasUser = await KeyVault.exists() || await _Legacy.exists();
    _invisiblePin = await KeyVault.invisiblePin();
  }

  static bool _invisiblePin = false;

  /// When on, typing the PIN shows no dots, ripples or vibration.
  static bool get invisiblePin => _invisiblePin;

  static Future<void> setInvisiblePin(bool on) async {
    _invisiblePin = on;
    await KeyVault.setInvisiblePin(on);
  }

  /// Time left before another PIN may be tried.
  static Future<Duration> lockoutRemaining() async {
    final until = await KeyVault.lockedUntil();
    final left = until?.difference(DateTime.now()) ?? Duration.zero;
    return left.isNegative ? Duration.zero : left;
  }

  /// Unlocks with [pin] and returns the user id, or null if the PIN is wrong.
  /// On a wrong PIN, returns the lockout that now applies via [onLockout].
  static Future<String?> unlock(String pin, {void Function(Duration lockout, int attemptsLeft)? onWrong}) async {
    if (await lockoutRemaining() > Duration.zero) return null;

    var dek = await KeyVault.unwrap(pin);
    String? userId = await KeyVault.userId();
    if (dek == null && !await KeyVault.exists()) {
      // Vault from an older build: verify the old way, then re-protect its key with the PIN.
      final legacy = await _Legacy.unlock(pin);
      if (legacy != null) {
        userId = legacy.userId;
        dek = await KeyVault.create(pin, userId, dek: legacy.key);
        await _Legacy.remove();
      }
    }

    if (dek == null || userId == null) {
      await _recordFailure(onWrong);
      return null;
    }

    await KeyVault.setFailures(0, null);
    CryptoService.setKey(dek);
    await Storage.openMediaBox(userId);
    return userId;
  }

  static Future<void> _recordFailure(void Function(Duration lockout, int attemptsLeft)? onWrong) async {
    final failed = await KeyVault.failedAttempts() + 1;
    Duration lockout = Duration.zero;
    if (failed % _attemptsPerLockout == 0) {
      lockout = _lockouts[(failed ~/ _attemptsPerLockout - 1).clamp(0, _lockouts.length - 1)];
    }
    await KeyVault.setFailures(failed, lockout == Duration.zero ? null : DateTime.now().add(lockout));
    onWrong?.call(lockout, _attemptsPerLockout - failed % _attemptsPerLockout);
  }

  /// Checks the current PIN before it may be changed. Wrong guesses count
  /// towards the same lockout as unlocking.
  static Future<bool> verifyPin(String pin, {void Function(Duration lockout, int attemptsLeft)? onWrong}) async {
    if (await lockoutRemaining() > Duration.zero) return false;
    if (await KeyVault.unwrap(pin) == null) {
      await _recordFailure(onWrong);
      return false;
    }
    await KeyVault.setFailures(0, null);
    return true;
  }

  /// Sets a new PIN for the unlocked vault. Only the data key is re-wrapped;
  /// photos and videos stay as they are.
  static Future<void> changePin(String newPin) => KeyVault.rewrap(newPin, CryptoService.keyBytes);

  /// Creates the one and only user. Throws if a user already exists.
  static Future<String> create(String pin) async {
    if (_hasUser) throw UserAlreadyExistsException();
    final userId = CryptoService.randomId();
    final dek = await KeyVault.create(pin, userId);
    _hasUser = true;
    CryptoService.setKey(dek);
    await Directory(p.join(Storage.docsPath, 'vault', userId)).create(recursive: true);
    await Storage.openMediaBox(userId);
    return userId;
  }

  /// Closes the vault and forgets the data key.
  static Future<void> lock(String userId) async {
    await Storage.closeMediaBox(userId);
    CryptoService.wipeKey();
  }
}

/// Vaults created by the previous build: a master key in secure storage and
/// a salted PIN hash in an encrypted Hive box. Migrated on first unlock.
class _Legacy {
  static const _storage = FlutterSecureStorage();
  static const _keyName = 'lock_master_key_v1';
  static const _boxName = 'vault_account';

  static Future<bool> exists() async => await _storage.read(key: _keyName) != null;

  static Future<({String userId, List<int> key})?> unlock(String pin) async {
    final encoded = await _storage.read(key: _keyName);
    if (encoded == null) return null;
    final key = base64Decode(encoded);
    final box = await Hive.openBox<String>(_boxName, encryptionCipher: HiveAesCipher(key));
    final salt = box.get('salt'), hash = box.get('pinHash'), userId = box.get('userId');
    await box.close();
    if (salt == null || userId == null || sha256.convert(utf8.encode('$salt:$pin')).toString() != hash) return null;
    return (userId: userId, key: key);
  }

  static Future<void> remove() async {
    await Hive.deleteBoxFromDisk(_boxName);
    await _storage.delete(key: _keyName);
  }
}
