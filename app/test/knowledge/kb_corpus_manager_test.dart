import 'dart:convert';
import 'dart:typed_data';

import 'package:workspace_pilot/knowledge/kb_corpus_manager.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('manifest accepts only safe asset names and consistent totals', () {
    final hashA = List.filled(64, 'a').join();
    final hashB = List.filled(64, 'b').join();
    final manifest = KbCorpusManifest.fromJson({
      'format': 'workspace-pilot-corpus-v1',
      'version': '1.0.0',
      'uniqueFiles': 2,
      'totalLogicalFiles': 3,
      'totalRawBytes': 128,
      'totalEncryptedBytes': 40,
      'index': {
        'name': 'corpus-v1.index.bin',
        'bytes': 36,
        'sha256': hashA,
      },
      'parts': [
        {
          'name': 'corpus-v1.part01.bin',
          'bytes': 40,
          'sha256': hashB,
        },
      ],
    });

    expect(manifest.parts.single.name, 'corpus-v1.part01.bin');
    expect(
      () => KbCorpusManifest.fromJson({
        'format': 'workspace-pilot-corpus-v1',
        'version': '1.0.0',
        'uniqueFiles': 1,
        'totalLogicalFiles': 1,
        'totalRawBytes': 1,
        'totalEncryptedBytes': 1,
        'index': {'name': '../outside.bin', 'bytes': 36, 'sha256': hashA},
        'parts': [
          {'name': 'corpus-v1.part01.bin', 'bytes': 1, 'sha256': hashB},
        ],
      }),
      throwsFormatException,
    );
    expect(
      () => KbCorpusManifest.fromJson({
        'format': 'workspace-pilot-corpus-v1',
        'version': '1.0.0',
        'uniqueFiles': 1,
        'totalLogicalFiles': 1,
        'totalRawBytes': 1,
        'totalEncryptedBytes': 2,
        'index': {'name': 'corpus-v1.index.bin', 'bytes': 36, 'sha256': hashA},
        'parts': [
          {'name': 'corpus-v1.part01.bin', 'bytes': 1, 'sha256': hashB},
        ],
      }),
      throwsFormatException,
    );
  });

  test('AES-GCM decryptor reads combined IV, ciphertext, and tag format', () async {
    final keyBytes = List<int>.generate(32, (i) => i);
    final secretKey = SecretKey(keyBytes);
    final nonce = List<int>.generate(12, (i) => i + 1);
    final payload = utf8.encode('verified original-file payload');
    final secretBox = await AesGcm.with256bits().encrypt(
      payload,
      secretKey: secretKey,
      nonce: nonce,
    );
    final combined = Uint8List.fromList([
      ...secretBox.nonce,
      ...secretBox.cipherText,
      ...secretBox.mac.bytes,
    ]);
    final keyHex = keyBytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();

    expect(await decryptCorpusBlobCombined(combined, keyHex: keyHex), Uint8List.fromList(payload));
    combined[12] ^= 1;
    await expectLater(decryptCorpusBlobCombined(combined, keyHex: keyHex), throwsA(anything));
  });
}
