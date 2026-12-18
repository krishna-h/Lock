import 'dart:convert';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'crypto_service.dart';

/// Holds the vault's data key (DEK) so that nothing can decrypt the vault
/// without the user's PIN *and* this device.
///
/// - The DEK is random and never stored in the clear. It is wrapped with
///   AES-256-GCM under a key-encryption key (KEK).
/// - KEK = HKDF(PBKDF2-HMAC-SHA256(PIN, salt, 100k) ‖ device secret).
/// - The device secret lives only in the Keychain / Keystore, marked
///   this-device-only, so copied files or backups are useless elsewhere.
/// - The PIN is not stored at all, not even as a hash: a wrong PIN simply
///   fails to unwrap (GCM authentication fails).
class KeyVault {
  /// PBKDF2 cost for new vaults (~0.5–1 s on a phone). Stored per vault, so
  /// it can be raised later without breaking existing ones.
  static const _iterations = 100000;

  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(accessibility: KeychainAccessibility.unlocked_this_device),
  );

  static const _deviceSecretKey = 'vault_device_secret';
  static const _saltKey = 'vault_salt';
  static const _wrappedKey = 'vault_wrapped_dek';
  static const _userKey = 'vault_user';
  static const _iterationsKey = 'vault_kdf_iterations';
  static const _failedKey = 'vault_failed_attempts';
  static const _lockedUntilKey = 'vault_locked_until';
  static const _invisiblePinKey = 'pref_invisible_pin';

  /// Salt, cost and wrapped DEK in one value, so changing the PIN is a single
  /// (atomic) write. Older vaults keep them in the three separate keys above.
  static const _wrapKey = 'vault_wrap_v2';

  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  static final _aes = AesGcm.with256bits();

  static Future<bool> exists() async =>
      await _storage.read(key: _wrapKey) != null || await _storage.read(key: _wrappedKey) != null;

  static Future<String?> userId() => _storage.read(key: _userKey);

  /// Pure-Dart PBKDF2 in a background isolate: same speed on Android and
  /// iOS, and the UI stays responsive (the plugin's Android path blocks it).
  static Future<List<int>> _stretch(String pin, List<int> salt, int iterations) => Isolate.run(() async {
    final kdf = DartPbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256);
    final key = await kdf.deriveKeyFromPassword(password: pin, nonce: salt);
    return key.extractBytes();
  });

  static Future<SecretKey> _kek(String pin, List<int> salt, List<int> deviceSecret, int iterations) async {
    final pinKey = await _stretch(pin, salt, iterations);
    return _hkdf.deriveKey(
      secretKey: SecretKey([...pinKey, ...deviceSecret]),
      // Must not be empty: Android's native HMAC rejects an empty key.
      nonce: salt,
      info: utf8.encode('lock-vault-kek-v1'),
    );
  }

  /// Creates the vault for [pin] (or adopts an existing [dek]) and returns the DEK.
  static Future<List<int>> create(String pin, String userId, {List<int>? dek}) async {
    dek ??= CryptoService.randomBytes(32);
    await _storage.write(key: _deviceSecretKey, value: base64Encode(CryptoService.randomBytes(32)));
    await _storage.write(key: _userKey, value: userId);
    await rewrap(pin, dek);
    return dek;
  }

  /// Protects [dek] with [pin] (new salt, same device secret). Used to create
  /// the vault and to change the PIN; the files never need re-encrypting.
  static Future<void> rewrap(String pin, List<int> dek) async {
    final secret = await _storage.read(key: _deviceSecretKey);
    if (secret == null) throw StateError('No device secret');
    final salt = CryptoService.randomBytes(16);
    final kek = await _kek(pin, salt, base64Decode(secret), _iterations);
    final wrapped = await _aes.encrypt(dek, secretKey: kek);
    await _storage.write(
      key: _wrapKey,
      value: jsonEncode({
        'salt': base64Encode(salt),
        'iterations': _iterations,
        'wrapped': base64Encode(wrapped.concatenation()),
      }),
    );
    for (final key in [_saltKey, _iterationsKey, _wrappedKey]) {
      await _storage.delete(key: key);
    }
  }

  /// The DEK if [pin] is right, otherwise null.
  static Future<List<int>?> unwrap(String pin) async {
    final values = await _storage.readAll();
    final secret = values[_deviceSecretKey];
    if (secret == null) return null;
    String? wrapped, salt;
    int iterations;
    final v2 = values[_wrapKey];
    if (v2 != null) {
      final m = jsonDecode(v2) as Map<String, dynamic>;
      wrapped = m['wrapped'] as String;
      salt = m['salt'] as String;
      iterations = m['iterations'] as int;
    } else {
      wrapped = values[_wrappedKey];
      salt = values[_saltKey];
      // Vaults made before the cost was stored used 600k iterations.
      iterations = int.tryParse(values[_iterationsKey] ?? '') ?? 600000;
    }
    if (wrapped == null || salt == null) return null;
    final kek = await _kek(pin, base64Decode(salt), base64Decode(secret), iterations);
    try {
      final box = SecretBox.fromConcatenation(base64Decode(wrapped), nonceLength: 12, macLength: 16);
      return await _aes.decrypt(box, secretKey: kek);
    } on SecretBoxAuthenticationError {
      return null; // wrong PIN
    }
  }

  /// Hide PIN dots and key feedback while typing the PIN.
  static Future<bool> invisiblePin() async => await _storage.read(key: _invisiblePinKey) == '1';

  static Future<void> setInvisiblePin(bool on) => _storage.write(key: _invisiblePinKey, value: on ? '1' : '0');

  // --- brute-force protection (kept across app restarts) ---

  static Future<int> failedAttempts() async => int.tryParse(await _storage.read(key: _failedKey) ?? '') ?? 0;

  static Future<DateTime?> lockedUntil() async {
    final ms = int.tryParse(await _storage.read(key: _lockedUntilKey) ?? '');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static Future<void> setFailures(int count, DateTime? lockedUntil) async {
    await _storage.write(key: _failedKey, value: '$count');
    if (lockedUntil == null) {
      await _storage.delete(key: _lockedUntilKey);
    } else {
      await _storage.write(key: _lockedUntilKey, value: '${lockedUntil.millisecondsSinceEpoch}');
    }
  }

  /// Removes every vault secret (fresh install: the Keychain survives
  /// uninstall on iOS, but the encrypted files don't).
  static Future<void> reset() async {
    for (final key in [
      _deviceSecretKey,
      _saltKey,
      _iterationsKey,
      _wrappedKey,
      _wrapKey,
      _userKey,
      _failedKey,
      _lockedUntilKey,
      _invisiblePinKey,
    ]) {
      await _storage.delete(key: key);
    }
  }
}
