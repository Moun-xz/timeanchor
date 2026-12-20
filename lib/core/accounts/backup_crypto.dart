import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'history_backup.dart';

/// The server sees a login credential, never the backup key. Account-specific
/// context also prevents moving a valid ciphertext to a different account.
class BackupKeys {
  final String credential;
  final String key;
  const BackupKeys(this.credential, this.key);

  static Future<BackupKeys> derive(String name, String password) =>
      Isolate.run(() async {
        final root = await Pbkdf2(
                macAlgorithm: Hmac.sha256(), iterations: 600000, bits: 256)
            .deriveKey(
                secretKey: SecretKey(utf8.encode(password)),
                nonce: utf8.encode('timeanchor/v1/$name'));
        Future<List<int>> sub(String purpose) async => (await Hmac.sha256()
                .calculateMac(utf8.encode(purpose), secretKey: root))
            .bytes;
        final auth = (await sub('login'))
            .map((e) => e.toRadixString(16).padLeft(2, '0'))
            .join();
        return BackupKeys(auth, base64Encode(await sub('backup')));
      });
}

const maxPayload = 6 * 1024 * 1024;
const _magic = [84, 65, 66, 49]; // TAB1
Future<Uint8List> encryptHistory(Uint8List data, String id, String key) =>
    Isolate.run(() async {
      final box = await AesGcm.with256bits().encrypt(gzip.encode(data),
          secretKey: SecretKey(base64Decode(key)),
          aad: utf8.encode('TAB1/$id'));
      final bytes = Uint8List.fromList([..._magic, ...box.concatenation()]);
      if (bytes.length > maxPayload)
        throw const BackupIssue('加密备份超过 6 MB，请先导出本机记录');
      return bytes;
    });

class _Limited implements Sink<List<int>> {
  final bytes = BytesBuilder(copy: true);
  @override
  void add(List<int> data) {
    if (bytes.length + data.length > 48 * 1024 * 1024)
      throw const FormatException();
    bytes.add(data);
  }

  @override
  void close() {}
}

Future<Uint8List> decryptHistory(Uint8List data, String id, String key) =>
    Isolate.run(() async {
      if (data.length < 48 ||
          data.length > maxPayload ||
          ascii.decode(data.sublist(0, 4)) != 'TAB1')
        throw const FormatException();
      final box = SecretBox.fromConcatenation(Uint8List.sublistView(data, 4),
          nonceLength: 12, macLength: 16);
      final packed = await AesGcm.with256bits().decrypt(box,
          secretKey: SecretKey(base64Decode(key)),
          aad: utf8.encode('TAB1/$id'));
      final sink = _Limited();
      gzip.decoder.startChunkedConversion(sink)
        ..add(packed)
        ..close();
      return sink.bytes.takeBytes();
    });
