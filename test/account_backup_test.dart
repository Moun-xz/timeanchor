import 'dart:convert';
import 'dart:typed_data';
import 'package:drift/native.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:time_anchor/core/accounts/backup_crypto.dart';
import 'package:time_anchor/core/accounts/cloud_api.dart';
import 'package:time_anchor/core/accounts/history_backup.dart';
import 'package:time_anchor/core/accounts/profile.dart';
import 'package:time_anchor/core/database/app_database.dart';
import 'package:time_anchor/features/settings/account_page.dart';

void main() {
  late AppDatabase a, b;
  setUp(() {
    a = AppDatabase.forTesting(NativeDatabase.memory());
    b = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() async {
    await a.close();
    await b.close();
  });
  Future<void> sample() async {
    final goal = await a.createGoal(title: '写引言', plannedDuration: 45);
    await a.completeGoal(goal, completed: true, userNote: '第一稿');
    await a.createGoalTemplate(title: '模板 A', plannedDuration: 30);
    final label = await a.insertLabel(
        UserLabelsCompanion.insert(name: '研究', emoji: '📚', color: 105));
    await a.pinLabel('app.study', label);
    final day = DateTime(2026, 12, 1);
    for (final target in [null, goal]) {
      final stamp = day.millisecondsSinceEpoch;
      final record = await a.insertRecord(AppUsageRecordsCompanion.insert(
          packageName: 'app.study',
          appName: '资料',
          date: day,
          startTime: stamp,
          endTime: stamp + 30000,
          duration: 30000,
          goalId: Value(target)));
      await a.tagRecords(recordIds: [record], labelId: label);
    }
    await a.refreshDailyStat(day);
  }

  test('all history tables transfer and restore can be undone', () async {
    await sample();
    final before = await b.snapshotHistory();
    final sent = await a.snapshotHistory();
    await b.restoreHistory(sent);
    expect(await b.snapshotHistory(), orderedEquals(sent));
    expect((await b.getAllGoals()).single.userNote, '第一稿');
    expect(await b.hasUndo(), true);
    await b.undoRestore();
    expect(await b.hasUndo(), false);
    expect(await b.snapshotHistory(), orderedEquals(before));
  });
  test('bad reference rolls back every table, no partial restore', () async {
    await sample();
    final before = await b.snapshotHistory();
    final data = jsonDecode(utf8.decode(await a.snapshotHistory()));
    data['pinned_labels'][0][1] = 99999;
    await expectLater(b.restoreHistory(utf8.encode(jsonEncode(data))),
        throwsA(isA<BackupIssue>()));
    expect(await b.snapshotHistory(), orderedEquals(before));
    expect(await b.hasUndo(), false);
  });
  test('active goal cannot be lost on upload or restore', () async {
    await b.createGoal(title: '阅读');
    await expectLater(b.snapshotHistory(), throwsA(isA<BackupIssue>()));
    await expectLater(b.restoreHistory(await a.snapshotHistory()),
        throwsA(isA<BackupIssue>()));
    expect((await b.getActiveGoal())!.title, '阅读');
  });
  test('rebuild newer phone usage leaves earlier imported labels intact',
      () async {
    await sample();
    await b.restoreHistory(await a.snapshotHistory());
    await b.clearUsageStatsRecordsForDate(DateTime(2026, 12, 1),
        since: await b.historyCutoff());
    expect((await b.select(b.recordLabelMappings).get()).length, 2);
    expect((await b.select(b.appUsageRecords).get()).length, 2);
  });
  test('backup round-trip rejects tampering and cross-account substitution',
      () async {
    await sample();
    final data = await a.snapshotHistory(),
        key = base64Encode(List.filled(32, 8));
    final encrypted = await encryptHistory(data, 'account', key);
    expect(await encryptHistory(data, 'account', key),
        isNot(orderedEquals(encrypted)));
    expect(
        await decryptHistory(encrypted, 'account', key), orderedEquals(data));
    await expectLater(
        decryptHistory(encrypted, 'other', key), throwsA(anything));
    encrypted[20] ^= 1;
    await expectLater(
        decryptHistory(encrypted, 'account', key), throwsA(anything));
  });
  test('guest keys remain backward compatible while user keys differ', () {
    addTearDown(() => Profile.id = '');
    expect(Profile.key('chat'), 'chat');
    Profile.id = 'a' * 64;
    final first = Profile.key('chat');
    Profile.id = 'b' * 64;
    expect(Profile.key('chat'), isNot(first));
  });
  test('backup key can be wrapped by password and recovery code', () async {
    final name = 'student@example.com';
    final keys = await BackupKeys.derive(name, 'correct horse battery');
    final code = BackupKeys.generateRecoveryCode();
    expect(BackupKeys.validRecoveryCode(code), isTrue);
    final recovery = await BackupKeys.deriveRecovery(name, code);
    final passwordWrapped =
        await wrapBackupKey(keys.key, keys.key, name, 'password');
    final recoveryWrapped =
        await wrapBackupKey(keys.key, recovery.key, name, 'recovery');
    expect(await unwrapBackupKey(passwordWrapped, keys.key, name, 'password'),
        keys.key);
    expect(
        await unwrapBackupKey(recoveryWrapped, recovery.key, name, 'recovery'),
        keys.key);
    await expectLater(
        unwrapBackupKey(recoveryWrapped, keys.key, name, 'recovery'),
        throwsA(anything));
  });
  test('API rejects stale uploads and never redirects bearer tokens', () async {
    final api = CloudApi(
        client: () => MockClient((request) async {
              expect(request.url.scheme, 'https');
              expect(request.followRedirects, false);
              expect(request.headers['x-revision'], '3');
              return http.Response('{}', 409);
            }));
    await expectLater(
        api.upload(Session('id', 'name', 't', 'k'), Uint8List(99), 3),
        throwsA(isA<BackupIssue>()));
  });
  testWidgets('small display register and login validation', (t) async {
    t.view.physicalSize = const Size(320, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(const MaterialApp(home: AccountPage()));
    await t.tap(find.text('注册'));
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(3));
    await t.drag(find.byType(ListView), const Offset(0, -300));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('注册并登录'));
    await t.pumpAndSettle();
    await t.tap(find.text('注册并登录'));
    await t.pumpAndSettle();
    await t.drag(find.byType(ListView), const Offset(0, 440));
    await t.pumpAndSettle();
    expect(find.textContaining('请输入邮箱'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
