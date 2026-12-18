import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:photo_manager/photo_manager.dart';

import 'crypto_service.dart';
import 'storage.dart';

enum MediaType { image, video }

/// A stored item. All files are encrypted; use the decrypt helpers to view.
class MediaItem {
  final String id;
  final MediaType type;
  final DateTime createdAt;
  final File file;
  final String ext;
  final File? thumbFile;

  /// Encrypted clip of a live / motion photo, if the photo had one.
  final File? motionFile;
  final String? motionExt;

  MediaItem({
    required this.id,
    required this.type,
    required this.createdAt,
    required this.file,
    required this.ext,
    this.thumbFile,
    this.motionFile,
    this.motionExt,
  });

  bool get isLive => motionFile != null;
}

/// A file chosen by the user. [motionPath] is the clip of an iOS live photo,
/// [thumbnail] a ready-made preview (from the gallery picker).
class PickedMedia {
  final String path;
  final String? motionPath;
  final Uint8List? thumbnail;

  const PickedMedia(this.path, {this.motionPath, this.thumbnail});
}

/// Encrypted files live in `docs/vault/{userId}/`; their records are kept in
/// the user's encrypted Hive box, keyed by media id.
class MediaService {
  static const _videoExts = {'.mp4', '.mov', '.m4v', '.3gp', '.mkv', '.webm', '.avi'};
  static const _thumbWidth = 360;

  static final _thumbCache = <String, Future<Uint8List?>>{};

  static MediaType typeOf(String path) =>
      _videoExts.contains(p.extension(path).toLowerCase()) ? MediaType.video : MediaType.image;

  static File _abs(String relative) => File(p.join(Storage.docsPath, relative));

  static MediaItem _fromRecord(String id, Map r) => MediaItem(
    id: id,
    type: MediaType.values.byName(r['type'] as String),
    createdAt: DateTime.fromMillisecondsSinceEpoch(r['createdAt'] as int),
    // Stored relative to docs, since the absolute app path can change on iOS.
    file: _abs(r['file'] as String),
    ext: r['ext'] as String,
    thumbFile: r['thumb'] == null ? null : _abs(r['thumb'] as String),
    motionFile: r['motion'] == null ? null : _abs(r['motion'] as String),
    motionExt: r['motionExt'] as String?,
  );

  static const _mp4Brands = {'mp41', 'mp42', 'isom', 'iso2', 'iso4', 'iso5', 'avc1', 'qt  ', 'M4V '};

  /// Live / motion photos (Google, Samsung, ...) are a JPEG/HEIC with an MP4
  /// appended. Returns the offset of that MP4, or null for a plain photo.
  static int? _findEmbeddedVideo(Uint8List bytes) {
    // 'ftyp' box: [size:4]['ftyp'][brand:4]; skip the photo's own header area.
    for (var i = bytes.length - 12; i >= 16; i--) {
      if (bytes[i] != 0x66 || bytes[i + 1] != 0x74 || bytes[i + 2] != 0x79 || bytes[i + 3] != 0x70) continue;
      final size = ByteData.sublistView(bytes, i - 4, i).getUint32(0);
      final brand = String.fromCharCodes(bytes.sublist(i + 4, i + 8));
      if (size >= 16 && size <= 256 && _mp4Brands.contains(brand)) return i - 4;
    }
    return null;
  }

  static Future<Uint8List?> _makeThumbnail(Uint8List imageBytes) async {
    try {
      final codec = await ui.instantiateImageCodec(imageBytes, targetWidth: _thumbWidth);
      final frame = await codec.getNextFrame();
      final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      return png?.buffer.asUint8List();
    } catch (_) {
      return null; // format the platform can't decode: grid shows a placeholder
    }
  }

  /// Encrypts a picked file (byte-for-byte original, no re-compression) into
  /// the user's vault, then removes the plain temporary copy.
  static Future<MediaItem> save(String userId, PickedMedia picked) async {
    final id = CryptoService.randomId();
    final dir = p.join('vault', userId);
    await Directory(p.join(Storage.docsPath, dir)).create(recursive: true);

    final source = File(picked.path);
    final ext = p.extension(picked.path).toLowerCase();
    final type = typeOf(picked.path);
    final record = <String, dynamic>{
      'file': p.join(dir, '$id.bin'),
      'ext': ext,
      'type': type.name,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
    };
    try {
      return await _encryptAll(userId, id, dir, source, type, picked, record);
    } catch (_) {
      // Don't leave half-written encrypted files behind.
      for (final key in const ['file', 'motion', 'thumb']) {
        final rel = record[key];
        final f = rel is String ? _abs(rel) : null;
        if (f != null && await f.exists()) await f.delete();
      }
      rethrow;
    }
  }

  static Future<MediaItem> _encryptAll(
    String userId,
    String id,
    String dir,
    File source,
    MediaType type,
    PickedMedia picked,
    Map<String, dynamic> record,
  ) async {
    await CryptoService.encryptFile(source, _abs(record['file']));

    Uint8List? thumb = picked.thumbnail;
    if (type == MediaType.image) {
      final bytes = await source.readAsBytes();
      thumb ??= await _makeThumbnail(bytes);
      if (picked.motionPath != null) {
        record['motion'] = p.join(dir, '$id.motion.bin');
        record['motionExt'] = p.extension(picked.motionPath!).toLowerCase();
        await CryptoService.encryptFile(File(picked.motionPath!), _abs(record['motion']));
      } else {
        final offset = await Isolate.run(() => _findEmbeddedVideo(bytes));
        if (offset != null) {
          record['motion'] = p.join(dir, '$id.motion.bin');
          record['motionExt'] = '.mp4';
          await CryptoService.encryptBytes(bytes.sublist(offset), _abs(record['motion']));
        }
      }
    }
    if (thumb != null) {
      record['thumb'] = p.join(dir, '$id.thumb.bin');
      await CryptoService.encryptBytes(thumb, _abs(record['thumb']));
    }

    await Storage.mediaBox(userId).put(id, record);
    await _deleteTempCopies([picked.path, ?picked.motionPath]);
    return _fromRecord(id, record);
  }

  /// Picker/camera results are plain copies in the temp folder: remove them so
  /// nothing unencrypted is left behind. Files elsewhere (the user's own
  /// gallery) are never touched.
  static Future<void> _deleteTempCopies(List<String> paths) async {
    final tmp = (await getTemporaryDirectory()).path;
    final cache = (await getApplicationCacheDirectory()).path;
    for (final path in paths) {
      if (!p.isWithin(tmp, path) && !p.isWithin(cache, path)) continue;
      final f = File(path);
      if (await f.exists()) await f.delete();
    }
  }

  /// All media of the user, newest first.
  static List<MediaItem> fetchAll(String userId) {
    final box = Storage.mediaBox(userId);
    return [for (final id in box.keys.cast<String>()) _fromRecord(id, box.get(id)!)]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  /// Decrypted preview for the grid (cached in memory while unlocked).
  static Future<Uint8List?> thumbnail(MediaItem item) {
    final file = item.thumbFile;
    if (file == null) return Future.value();
    return _thumbCache[item.id] ??= CryptoService.decryptBytes(file);
  }

  /// Full-resolution photo bytes, decrypted in memory only.
  static Future<Uint8List> imageBytes(MediaItem item) => CryptoService.decryptBytes(item.file);

  /// Decrypted temp copy for the video player; delete it after use.
  static Future<File> videoFile(MediaItem item) => CryptoService.decryptToTemp(item.file, item.ext);

  static Future<File?> motionFile(MediaItem item) async {
    final f = item.motionFile;
    return f == null ? null : CryptoService.decryptToTemp(f, item.motionExt ?? '.mp4');
  }

  /// Exports a decrypted copy to the phone's gallery (Pictures/Pinora or
  /// Movies/Pinora on Android). That copy is NOT encrypted. Live / motion
  /// photos keep their clip. Returns false if gallery access was denied.
  static Future<bool> saveToGallery(MediaItem item) async {
    if (!(await PhotoManager.requestPermissionExtend()).hasAccess) return false;
    final title = 'Pinora_${DateTime.now().millisecondsSinceEpoch}';
    final temps = <File>[];
    try {
      if (item.type == MediaType.video) {
        final video = await videoFile(item);
        temps.add(video);
        await PhotoManager.editor.saveVideo(
          video,
          title: '$title${item.ext}',
          relativePath: Platform.isAndroid ? 'Movies/Pinora' : null,
        );
      } else if (Platform.isIOS && item.isLive) {
        final image = await CryptoService.decryptToTemp(item.file, item.ext);
        final clip = (await motionFile(item))!;
        temps.addAll([image, clip]);
        await PhotoManager.editor.darwin.saveLivePhoto(imageFile: image, videoFile: clip, title: title);
      } else {
        // Original bytes: Android motion photos carry their clip inside.
        await PhotoManager.editor.saveImage(
          await imageBytes(item),
          filename: '$title${item.ext}',
          relativePath: Platform.isAndroid ? 'Pictures/Pinora' : null,
        );
      }
      return true;
    } finally {
      for (final f in temps) {
        f.delete().ignore();
      }
    }
  }

  /// Drops decrypted data from memory and disk (on logout).
  static Future<void> forgetDecrypted() async {
    _thumbCache.clear();
    await CryptoService.clearTemp();
  }

  static Future<void> delete(String userId, MediaItem item) async {
    for (final f in [item.file, ?item.thumbFile, ?item.motionFile]) {
      if (await f.exists()) await f.delete();
    }
    _thumbCache.remove(item.id);
    await Storage.mediaBox(userId).delete(item.id);
  }
}
