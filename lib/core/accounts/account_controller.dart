import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../database/app_database.dart';
import '../services/accessibility_service.dart';
import '../services/maintenance_service.dart';
import '../services/chat_history_store.dart';
import 'backup_crypto.dart';
import 'cloud_api.dart';
import 'history_backup.dart';
import 'profile.dart';

final accounts = AccountController();

class AccountController extends ChangeNotifier {
  final CloudApi api;
  final FlutterSecureStorage storage;
  AccountController(
      {CloudApi? api, this.storage = const FlutterSecureStorage()})
      : api = api ?? CloudApi();
  late final SharedPreferences prefs;
  late final ValueNotifier<AppDatabase> database;
  Session? session;
  CloudInfo? info;
  String? error;
  String? progress;

  /// Shown once after registration or after setting up recovery for an
  /// existing account. Never persisted in plain text.
  String? recoveryCode;
  int generation = 0;
  bool get busy => progress != null;
  bool get recoveryEnabled => info?.recovery ?? false;
  bool get automatic => prefs.getBool(Profile.key('auto_backup')) ?? false;
  int get knownRevision => prefs.getInt(Profile.key('revision')) ?? 0;
  bool get conflict => info != null && info!.rev != knownRevision;

  Future<void> initialize() async {
    prefs = await SharedPreferences.getInstance();
    final id = prefs.getString(Profile.pref) ?? '';
    if (Profile.valid(id)) {
      try {
        final raw = await storage.read(key: 'session_$id');
        if (raw != null) {
          final map = jsonDecode(raw) as Map;
          final saved = Session.from(map, map['key']);
          if (saved.id == id) session = saved;
        }
      } catch (_) {
        error = '登录信息不可用，请重新登录后查看原有记录';
      }
      if (session == null) {
        await prefs.remove(Profile.pref);
        await AccessibilityService.setActiveGoal(null);
      }
    }
    Profile.id = session?.id ?? '';
    database = ValueNotifier(AppDatabase(profileId: Profile.id));
    if (id.isNotEmpty && session == null) await database.value.startInterval();
  }

  Future<bool> _run(String label, Future<void> Function() work) async {
    if (busy) return false;
    progress = label;
    error = null;
    notifyListeners();
    try {
      await work();
      return true;
    } on BackupIssue catch (e) {
      error = e.message;
    } catch (_) {
      error = '操作未完成，请检查本机空间、备份版本及网络后重试';
    } finally {
      progress = null;
      notifyListeners();
    }
    return false;
  }

  Future<void> _activate(
      AppDatabase next, Session? target, CloudInfo? remote) async {
    final previous = database.value;
    final id = target?.id ?? '';
    await next.startInterval();
    if (target != null)
      await storage.write(key: 'session_$id', value: target.encode());
    if (!await prefs.setString(Profile.pref, id))
      throw const BackupIssue('本机账号切换失败');
    Profile.id = id;
    session = target;
    info = remote;
    await AccessibilityService.setActiveGoal(null);
    generation++;
    database.value = next;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(previous.close());
      unawaited(MaintenanceService.runIfDue(next));
    });
  }

  Future<bool> signIn(String name, String password,
          {required bool register, required bool copyGuest}) =>
      _run(register ? '正在创建账号' : '正在登录', () async {
        final old = database.value;
        await old.requireIdle();
        final keys = await BackupKeys.derive(name, password);
        late final (Session, CloudInfo) result;
        if (register) {
          final code = BackupKeys.generateRecoveryCode();
          final recoveryKeys = await BackupKeys.deriveRecovery(name, code);
          final keyPw =
              await wrapBackupKey(keys.key, keys.key, name, 'password');
          final keyRec =
              await wrapBackupKey(keys.key, recoveryKeys.key, name, 'recovery');
          result = await api.signIn(name, keys,
              register: true,
              recoveryCredential: recoveryKeys.credential,
              keyPw: keyPw,
              keyRec: keyRec,
              backupKey: keys.key);
          recoveryCode = code;
        } else {
          result = await api.signIn(name, keys, register: false);
        }
        final (target, remote) = result;
        if (session != null) {
          if (session!.id != target.id) throw const BackupIssue('请先退出当前账号');
          await storage.write(
              key: 'session_${target.id}', value: target.encode());
          session = target;
          info = remote;
          return;
        }
        final next = AppDatabase(profileId: target.id);
        try {
          if (register && copyGuest) {
            await next.restoreHistory(await old.snapshotHistory(),
                preserve: false);
          }
          await _activate(next, target, remote);
        } catch (_) {
          await next.close();
          rethrow;
        }
      });

  Future<bool> recover(String name, String recoveryCode, String newPassword) =>
      _run('正在找回密码', () async {
        if (session != null) throw const BackupIssue('请先退出当前账号');
        await database.value.requireIdle();
        final code = BackupKeys.normalizeRecoveryCode(recoveryCode);
        final recoveryKeys = await BackupKeys.deriveRecovery(name, code);
        final keyRec = await api.recoveryKey(name, recoveryKeys.credential);
        final backupKey =
            await unwrapBackupKey(keyRec, recoveryKeys.key, name, 'recovery');
        final keys = await BackupKeys.derive(name, newPassword);
        final keyPw =
            await wrapBackupKey(backupKey, keys.key, name, 'password');
        final (target, remote) = await api.recover(
            name, recoveryKeys.credential, keys.credential, keyPw, backupKey);
        final next = AppDatabase(profileId: target.id);
        try {
          await _activate(next, target, remote);
        } catch (_) {
          await next.close();
          rethrow;
        }
        this.recoveryCode = null;
      });

  Future<bool> enableRecovery() => _run('正在生成恢复码', () async {
        final user = session!;
        final code = BackupKeys.generateRecoveryCode();
        final recoveryKeys = await BackupKeys.deriveRecovery(user.name, code);
        final keyRec = await wrapBackupKey(
            user.key, recoveryKeys.key, user.name, 'recovery');
        await api.setupRecovery(user, recoveryKeys.credential, keyRec);
        recoveryCode = code;
        info = CloudInfo({
          'rev': info?.rev ?? 0,
          'saved': info?.saved ?? 0,
          'bytes': info?.bytes ?? 0,
          'recovery': true,
        });
      });

  void clearRecoveryCode() {
    if (recoveryCode == null) return;
    recoveryCode = null;
    notifyListeners();
  }

  Future<bool> refresh() => _run('正在查询云端', () async {
        info = await api.metadata(session!);
      });
  Future<bool> backup({required int expected}) => _run('正在加密并备份', () async {
        final user = session!;
        final bytes = await database.value.snapshotHistory();
        final encrypted = await encryptHistory(bytes, user.id, user.key);
        info = await api.upload(user, encrypted, expected);
        await _markRevision(info!);
      });
  Future<void> _markRevision(CloudInfo remote) async {
    await prefs.setInt(Profile.key('revision'), remote.rev);
    await prefs.setInt(
        Profile.key('last_transfer'), DateTime.now().millisecondsSinceEpoch);
  }

  Future<bool> restore(int version) => _run('正在校验并恢复', () async {
        final db = database.value;
        await db.requireIdle();
        final s = session!;
        final bytes = await api.download(s, version);
        late Uint8List raw;
        try {
          raw = await decryptHistory(bytes, s.id, s.key);
        } catch (_) {
          throw const BackupIssue('无法解密或备份已损坏，未改动本机数据');
        }
        await db.restoreHistory(raw);
        await _markRevision(info!);
        await _reopen();
      });
  Future<bool> undo() => _run('正在恢复原有记录', () async {
        await database.value.undoRestore();
        await prefs.setBool(Profile.key('auto_backup'), false);
        await _reopen();
      });
  Future<void> _reopen() async {
    final previous = database.value;
    generation++;
    await AccessibilityService.setActiveGoal(null);
    database.value = AppDatabase(profileId: Profile.id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(previous.close());
    });
  }

  Future<void> enableAutomatic(bool enabled) async {
    if (busy) return;
    await prefs.setBool(Profile.key('auto_backup'), enabled);
    notifyListeners();
  }

  Future<void> onForeground() async {
    if (session == null || busy || !automatic) return;
    final last = prefs.getInt(Profile.key('last_transfer')) ?? 0;
    if (DateTime.now().millisecondsSinceEpoch - last < 86400000) return;
    if (await database.value.getActiveGoal() != null ||
        busy ||
        !automatic ||
        session == null) return;
    // Never take the remote head as the automatic overwrite precondition.
    await backup(expected: knownRevision);
  }

  Future<bool> signOut({String? deletePassword}) =>
      _run(deletePassword == null ? '正在退出' : '正在注销', () async {
        final user = session!;
        final db = database.value;
        await db.requireIdle();
        if (deletePassword != null) {
          final keys = await BackupKeys.derive(user.name, deletePassword);
          await api.deleteAccount(user, keys.credential);
          await db.clearAllData();
          await db.forgetUndo();
          await ChatHistoryStore.clear();
          for (final key
              in prefs.getKeys().where((k) => k.startsWith(Profile.key('')))) {
            await prefs.remove(key);
          }
        } else {
          try {
            await api.logout(user).timeout(const Duration(seconds: 5));
          } catch (_) {
            error = '已在本机退出。网络不可用，服务器会话将在到期后失效';
          }
        }
        recoveryCode = null;
        await storage.delete(key: 'session_${user.id}');
        await _activate(AppDatabase(), null, null);
      });
}
