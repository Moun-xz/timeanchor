import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'backup_crypto.dart';
import 'history_backup.dart';

class Session {
  final String id, name, token, key;
  Session(this.id, this.name, this.token, this.key);
  String encode() =>
      jsonEncode({'id': id, 'name': name, 'token': token, 'key': key});
  factory Session.from(Map m, String key) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(m['id'] as String) ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(m['token'] as String) ||
        !RegExp(r'^[a-z0-9_]{4,32}$').hasMatch(m['name'] as String) ||
        base64Decode(key).length != 32) throw const FormatException();
    return Session(m['id'], m['name'], m['token'], key);
  }
}

class CloudInfo {
  final int rev, saved, bytes;
  CloudInfo(Map m)
      : rev = m['rev'] as int,
        saved = m['saved'] as int,
        bytes = m['bytes'] as int;
}

class CloudApi {
  static const endpoint = 'https://mounlab.cn/timeanchor/v1/';
  final http.Client Function() _factory;
  CloudApi({http.Client Function()? client})
      : _factory = client ?? http.Client.new;

  Future<http.Response> _send(String action,
      {String method = 'GET',
      Session? session,
      Map? json,
      Uint8List? data,
      int? version}) async {
    final client = _factory();
    final req = http.Request(method, Uri.parse(endpoint + action))
      ..followRedirects = false;
    if (session != null)
      req.headers['Authorization'] = 'Bearer ${session.token}';
    if (version != null) req.headers['X-Revision'] = version.toString();
    if (data != null) {
      req.headers['Content-Type'] = 'application/octet-stream';
      req.bodyBytes = data;
    } else if (json != null) {
      req.headers['Content-Type'] = 'application/json';
      req.bodyBytes = utf8.encode(jsonEncode(json));
    }
    try {
      Future<http.Response> go() async {
        final r = await client.send(req);
        final code = r.statusCode;
        if (code != 200) {
          throw BackupIssue(switch (code) {
            401 => action == 'login' ? '用户名或密码不正确' : '登录已过期，请重新登录，本机记录仍保留',
            403 => '密码不正确',
            409 =>
              action == 'register' ? '用户名已被注册，请更换或直接登录' : '云端已更新，请刷新后再决定是否覆盖',
            413 => '超过单份备份大小上限',
            429 => '请求较多，稍后再试',
            507 => '服务器存储空间不足，本机数据仍保留',
            _ => '暂时无法连接账号服务（$code），请稍后重试',
          });
        }
        final binary = action == 'backup' && method == 'GET';
        if (r.headers['content-type']?.split(';').first !=
            (binary ? 'application/octet-stream' : 'application/json')) {
          throw const BackupIssue('账号服务暂不可用，本机数据未受影响');
        }
        if (binary && r.headers['x-revision'] != version.toString())
          throw const BackupIssue('备份版本已更新，请刷新后再恢复');
        final bytes = BytesBuilder(copy: false);
        await for (final part in r.stream) {
          if (bytes.length + part.length > (binary ? maxPayload : 8192))
            throw const FormatException();
          bytes.add(part);
        }
        return http.Response.bytes(bytes.takeBytes(), 200);
      }

      return await go().timeout(const Duration(seconds: 55));
    } on BackupIssue {
      rethrow;
    } catch (_) {
      throw const BackupIssue('连接失败，请检查网络后刷新。已保留本机数据');
    } finally {
      client.close();
    }
  }

  Map _map(http.Response r) => jsonDecode(utf8.decode(r.bodyBytes)) as Map;
  Future<(Session, CloudInfo)> signIn(String name, BackupKeys keys,
      {required bool register}) async {
    final result = _map(await _send(register ? 'register' : 'login',
        method: 'POST', json: {'name': name, 'credential': keys.credential}));
    final s = Session.from(result, keys.key);
    if (s.name != name) throw const FormatException();
    return (s, CloudInfo(result));
  }

  Future<CloudInfo> metadata(Session s) async {
    final result = _map(await _send('me', session: s));
    if (result['id'] != s.id) throw const FormatException();
    return CloudInfo(result);
  }

  Future<CloudInfo> upload(Session s, Uint8List data, int version) async =>
      CloudInfo(_map(await _send('backup',
          method: 'PUT', session: s, data: data, version: version)));
  Future<Uint8List> download(Session s, int version) async =>
      (await _send('backup', session: s, version: version)).bodyBytes;
  Future<void> logout(Session s) async {
    await _send('logout', method: 'POST', session: s);
  }

  Future<void> deleteAccount(Session s, String credential) async {
    await _send('account',
        method: 'DELETE', session: s, json: {'credential': credential});
  }
}
