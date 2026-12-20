import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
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
      _derive(name, password, 'timeanchor/v1/$name');

  static Future<BackupKeys> deriveRecovery(String name, String code) => _derive(
      name, normalizeRecoveryCode(code), 'timeanchor/recovery/v1/$name');

  static Future<BackupKeys> _derive(String name, String secret, String salt) =>
      Isolate.run(() async {
        final root = await Pbkdf2(
                macAlgorithm: Hmac.sha256(), iterations: 600000, bits: 256)
            .deriveKey(
                secretKey: SecretKey(utf8.encode(secret)),
                nonce: utf8.encode(salt));
        Future<List<int>> sub(String purpose) async => (await Hmac.sha256()
                .calculateMac(utf8.encode(purpose), secretKey: root))
            .bytes;
        final auth = (await sub('login'))
            .map((e) => e.toRadixString(16).padLeft(2, '0'))
            .join();
        return BackupKeys(auth, base64Encode(await sub('backup')));
      });

  static String generateRecoveryCode() {
    final random = Random.secure();
    final raw = List<int>.generate(12, (_) => random.nextInt(256))
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return [for (var i = 0; i < raw.length; i += 4) raw.substring(i, i + 4)]
        .join('-');
  }

  static String normalizeRecoveryCode(String code) =>
      code.replaceAll(RegExp(r'[\s-]'), '').toLowerCase();

  static bool validRecoveryCode(String code) =>
      RegExp(r'^[a-f0-9]{24}$').hasMatch(normalizeRecoveryCode(code));
}

bool validAccountName(String name) =>
    RegExp(r'^[a-z0-9_]{4,32}$').hasMatch(name) ||
    (name.length <= 254 &&
        RegExp(r'^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$').hasMatch(name));

/// Wraps the 32-byte backup key with a key derived from the password or from
/// the recovery code. The server only stores this opaque blob.
Future<String> wrapBackupKey(
        String backupKey, String wrappingKey, String name, String purpose) =>
    Isolate.run(() async {
      if (purpose != 'password' && purpose != 'recovery')
        throw const FormatException();
      final box = await AesGcm.with256bits().encrypt(base64Decode(backupKey),
          secretKey: SecretKey(base64Decode(wrappingKey)),
          aad: utf8.encode('TABK/$purpose/$name'));
      return base64Encode(box.concatenation());
    });

Future<String> unwrapBackupKey(
        String wrapped, String wrappingKey, String name, String purpose) =>
    Isolate.run(() async {
      final raw = base64Decode(wrapped);
      if (raw.length != 60) throw const FormatException();
      final box =
          SecretBox.fromConcatenation(raw, nonceLength: 12, macLength: 16);
      final key = await AesGcm.with256bits().decrypt(box,
          secretKey: SecretKey(base64Decode(wrappingKey)),
          aad: utf8.encode('TABK/$purpose/$name'));
      if (key.length != 32) throw const FormatException();
      return base64Encode(key);
    });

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
