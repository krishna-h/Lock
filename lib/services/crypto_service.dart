import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// AES-256-GCM encryption for everything Lock stores (native AES via
/// cryptography_flutter, which registers itself).
///
/// The data key is only in memory while the vault is unlocked (see
/// [KeyVault]) and is wiped on lock. Files are encrypted in 1 MiB chunks so
/// large videos never have to fit in memory. Each chunk is stored as
/// `[nonce 12][ciphertext][mac 16]` with its index as associated data, so
/// chunks can't be reordered.
class CryptoService {
  static const _chunkSize = 1024 * 1024;
  static const _nonceLength = 12;
  static const _macLength = 16;

  static final _aes = AesGcm.with256bits();
  static List<int>? _keyBytes;
  static SecretKey? _key;
  static late final Directory _tempDir;

  static bool get isUnlocked => _key != null;

  /// Raw data key for Hive's AES cipher. Only valid while unlocked.
  static List<int> get keyBytes => _keyBytes ?? (throw StateError('Vault is locked'));

  static SecretKey get _secretKey => _key ?? (throw StateError('Vault is locked'));

  static Future<void> init() async {
    _tempDir = Directory(p.join((await getTemporaryDirectory()).path, 'lock_decrypted'));
    await clearTemp();
  }

  static void setKey(List<int> bytes) {
    _keyBytes = bytes;
    _key = SecretKey(bytes);
  }

  /// Forgets the data key (best effort: the bytes are zeroed too).
  static void wipeKey() {
    _keyBytes?.fillRange(0, _keyBytes!.length, 0);
    _keyBytes = null;
    _key = null;
  }

  static List<int> randomBytes(int length) {
    final random = Random.secure();
    return List<int>.generate(length, (_) => random.nextInt(256));
  }

  /// Random hex id for file and record names (reveals nothing, unlike a timestamp).
  static String randomId() => randomBytes(12).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static List<int> _aad(int index) => (ByteData(8)..setUint64(0, index)).buffer.asUint8List();

  static Future<List<int>> _seal(List<int> chunk, int index) async {
    final box = await _aes.encrypt(chunk, secretKey: _secretKey, aad: _aad(index));
    return box.concatenation();
  }

  static Future<List<int>> _open(List<int> chunk, int index) {
    final box = SecretBox.fromConcatenation(chunk, nonceLength: _nonceLength, macLength: _macLength);
    return _aes.decrypt(box, secretKey: _secretKey, aad: _aad(index));
  }

  static Future<void> encryptFile(File source, File target) async {
    final input = await source.open();
    final output = target.openWrite();
    try {
      for (var i = 0; ; i++) {
        final chunk = await input.read(_chunkSize);
        if (chunk.isEmpty) break;
        output.add(await _seal(chunk, i));
      }
    } finally {
      await input.close();
      await output.close();
    }
  }

  static Future<void> encryptBytes(List<int> data, File target) async {
    final output = target.openWrite();
    try {
      for (var i = 0, start = 0; start < data.length; i++, start += _chunkSize) {
        output.add(await _seal(data.sublist(start, min(start + _chunkSize, data.length)), i));
      }
    } finally {
      await output.close();
    }
  }

  static Stream<List<int>> _decryptChunks(File source) async* {
    final input = await source.open();
    try {
      for (var i = 0; ; i++) {
        final chunk = await input.read(_nonceLength + _chunkSize + _macLength);
        if (chunk.isEmpty) break;
        yield await _open(chunk, i);
      }
    } finally {
      await input.close();
    }
  }

  static Future<Uint8List> decryptBytes(File source) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in _decryptChunks(source)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Decrypts to a temporary file (for the video player). Delete it when done.
  static Future<File> decryptToTemp(File source, String extension) async {
    await _tempDir.create(recursive: true);
    final target = File(p.join(_tempDir.path, '${randomId()}$extension'));
    final output = target.openWrite();
    try {
      await for (final chunk in _decryptChunks(source)) {
        output.add(chunk);
      }
    } finally {
      await output.close();
    }
    return target;
  }

  /// Removes every decrypted temp file (app start and logout).
  static Future<void> clearTemp() async {
    if (await _tempDir.exists()) await _tempDir.delete(recursive: true);
  }
}
