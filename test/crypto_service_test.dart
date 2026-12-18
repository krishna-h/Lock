import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lock/services/crypto_service.dart';
import 'package:lock/services/media_service.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pinora_test');
    CryptoService.setKey(CryptoService.randomBytes(32));
  });

  tearDown(() async {
    CryptoService.wipeKey();
    await dir.delete(recursive: true);
  });

  test('encrypt / decrypt round-trip across several chunks', () async {
    final data = CryptoService.randomBytes(2 * 1024 * 1024 + 123);
    final file = File('${dir.path}/a.bin');
    await CryptoService.encryptBytes(data, file);

    expect(await file.readAsBytes(), isNot(equals(data)));
    expect(await CryptoService.decryptBytes(file), equals(data));
  });

  test('tampered file is rejected', () async {
    final file = File('${dir.path}/b.bin');
    await CryptoService.encryptBytes(CryptoService.randomBytes(1000), file);
    final bytes = await file.readAsBytes();
    bytes[20] ^= 0xff;
    await file.writeAsBytes(bytes);

    expect(CryptoService.decryptBytes(file), throwsA(anything));
  });

  test('wrong key cannot decrypt', () async {
    final file = File('${dir.path}/c.bin');
    await CryptoService.encryptBytes([1, 2, 3], file);
    CryptoService.setKey(CryptoService.randomBytes(32));

    expect(CryptoService.decryptBytes(file), throwsA(anything));
  });

  test('locked vault has no key', () {
    CryptoService.wipeKey();
    expect(CryptoService.isUnlocked, isFalse);
    expect(() => CryptoService.keyBytes, throwsStateError);
  });

  test('media type from extension', () {
    expect(MediaService.typeOf('/x/clip.MOV'), MediaType.video);
    expect(MediaService.typeOf('/x/photo.heic'), MediaType.image);
  });
}
