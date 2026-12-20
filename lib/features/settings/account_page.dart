import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../../core/accounts/account_controller.dart';
import '../../core/accounts/backup_crypto.dart';
import '../../core/accounts/history_backup.dart';

class AccountTile extends StatelessWidget {
  const AccountTile({super.key});
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
        listenable: accounts,
        builder: (context, _) {
          final user = accounts.session;
          return Card(
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                leading: CircleAvatar(
                    backgroundColor: colors.primaryContainer,
                    foregroundColor: colors.onPrimaryContainer,
                    child: Icon(user == null
                        ? Icons.person_outline
                        : Icons.cloud_done_outlined)),
                title: Text(user?.name ?? '登录或注册',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text(
                    accounts.progress ??
                        accounts.error ??
                        (user == null
                            ? '保留本机模式，也可加密备份历史记录'
                            : accounts.info?.rev == 0
                                ? '尚未备份 · 仅保存在本机'
                                : '账号与云备份'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const AccountPage())),
              ));
        });
  }
}

class AccountPage extends StatefulWidget {
  const AccountPage({super.key});
  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final name = TextEditingController(),
      password = TextEditingController(),
      repeat = TextEditingController(),
      recoveryName = TextEditingController(),
      recoveryCode = TextEditingController(),
      newPassword = TextEditingController(),
      newRepeat = TextEditingController();
  bool register = false,
      copyGuest = false,
      visible = false,
      reauth = false,
      recovering = false,
      canUndo = false;
  String? validation, status;
  @override
  void initState() {
    super.initState();
    final user = accounts.session;
    if (user != null) {
      name.text = user.name;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final undo = await accounts.database.value.hasUndo();
        if (mounted) setState(() => canUndo = undo);
        if (accounts.info == null && mounted) await accounts.refresh();
      });
    }
  }

  @override
  void dispose() {
    name.dispose();
    password.dispose();
    repeat.dispose();
    recoveryName.dispose();
    recoveryCode.dispose();
    newPassword.dispose();
    newRepeat.dispose();
    super.dispose();
  }

  Future<bool> confirm(String title, String body, String verb,
          {bool destructive = false}) async =>
      await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                title: Text(title),
                scrollable: true,
                content: Text(body),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消')),
                  FilledButton(
                      style: destructive
                          ? FilledButton.styleFrom(
                              backgroundColor: Theme.of(ctx).colorScheme.error)
                          : null,
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(verb))
                ],
              )) ??
      false;

  Future<void> submit() async {
    FocusScope.of(context).unfocus();
    final username = name.text.trim().toLowerCase();
    final pw = password.text;
    String? problem;
    if (!validAccountName(username)) {
      problem = '请输入邮箱，或 4 至 32 位字母、数字、下划线组成的用户名';
    } else if (register &&
        !RegExp(r'^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$')
            .hasMatch(username)) {
      problem = '注册请使用有效邮箱地址';
    } else if (pw.trim().length < 10 || pw.length > 128) {
      problem = '密码请使用 10 至 128 个字符';
    } else if (register && pw != repeat.text) {
      problem = '两次密码不一致';
    }
    setState(() {
      validation = problem;
      status = null;
    });
    if (problem != null) return;
    if (register &&
        !await confirm(
            '创建时光锚账号？',
            '邮箱、登录验证信息和加密备份将通过 HTTPS 发送到 mounlab.cn。'
                '\n\n注册成功后会显示一次性恢复码。忘记密码时可用恢复码找回；恢复码丢失后，加密备份也无法恢复。请立即保存。'
                '\n\n${copyGuest ? "会把当前本机历史复制到新账号，原记录仍保留。" : "新账号从空白记录开始。"}登录不会自动上传使用记录。',
            '注册')) return;
    if (!mounted) return;
    final ok = await accounts.signIn(username, pw,
        register: register, copyGuest: copyGuest);
    if (mounted && ok) {
      password.clear();
      repeat.clear();
      setState(() {
        reauth = false;
        status = '已登录';
      });
      final code = accounts.recoveryCode;
      if (code != null && mounted) {
        await _showRecoveryCode(code, firstTime: true);
        accounts.clearRecoveryCode();
      }
    }
  }

  Future<void> recoverSubmit() async {
    FocusScope.of(context).unfocus();
    final username = recoveryName.text.trim().toLowerCase();
    final code = recoveryCode.text;
    final pw = newPassword.text;
    String? problem;
    if (!validAccountName(username)) {
      problem = '请输入注册邮箱或用户名';
    } else if (!BackupKeys.validRecoveryCode(code)) {
      problem = '恢复码应为 24 位字母和数字（可带连字符）';
    } else if (pw.trim().length < 10 || pw.length > 128) {
      problem = '新密码请使用 10 至 128 个字符';
    } else if (pw != newRepeat.text) {
      problem = '两次新密码不一致';
    }
    setState(() {
      validation = problem;
      status = null;
    });
    if (problem != null) return;
    if (!await confirm(
        '使用恢复码重置密码？', '将重置登录密码并在这台手机登录该账号。云端加密备份会保留，并用恢复码解锁；旧密码立即失效。', '重置密码'))
      return;
    if (!mounted) return;
    final ok = await accounts.recover(username, code, pw);
    if (mounted && ok) {
      newPassword.clear();
      newRepeat.clear();
      recoveryCode.clear();
      setState(() {
        recovering = false;
        status = '密码已重置，已登录';
      });
    }
  }

  Future<void> _showRecoveryCode(String code, {bool firstTime = false}) async {
    if (!mounted) return;
    await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) =>
            _RecoveryCodeDialog(code: code, firstTime: firstTime));
  }

  Future<void> upload() async {
    final remote = accounts.info;
    if (remote == null) return;
    if (!await confirm(
        accounts.conflict ? '云端有本机尚未恢复的版本' : '加密备份到云端？',
        '备份含当前账号的目标、备注、复盘、应用名称和包名、使用时间、标签、统计及模板。不含 AI 密钥和聊天记录。'
        '\n\n${remote.rev > 0 ? "只保留最近一份备份。这会替换云端第 ${remote.rev} 版，无法撤销。" : "换机后请用同一账号登录并选择恢复。"}',
        remote.rev > 0 ? '覆盖云端' : '立即备份',
        destructive: accounts.conflict)) return;
    if (!mounted) return;
    final ok = await accounts.backup(expected: remote.rev);
    if (mounted) setState(() => status = ok ? '已完成加密备份' : null);
  }

  Future<void> restore() async {
    final rev = accounts.info!.rev;
    if (await confirm('恢复云端第 $rev 版？',
            '将替换这个账号的本机历史，保留一次撤销机会。恢复后新记录从现在开始采集，原有本机模式不受影响。', '确认恢复') &&
        mounted) {
      await accounts.restore(rev);
    }
  }

  Future<void> remove() async {
    final field = TextEditingController();
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                scrollable: true,
                title: const Text('永久注销账号？'),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text(
                      '将删除此账号、云端备份及本机该账号的记录，所有登录令牌将失效。其他设备的离线副本需在当地清除。此操作不可撤销。'),
                  TextField(
                      controller: field,
                      obscureText: true,
                      enableSuggestions: false,
                      autocorrect: false,
                      decoration: const InputDecoration(labelText: '再次输入登录密码')),
                ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消')),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text('永久注销',
                          style: TextStyle(
                              color: Theme.of(ctx).colorScheme.error))),
                ]));
    final value = field.text;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      field.dispose();
    });
    if (!mounted || confirmed != true) return;
    if (value.isEmpty) {
      setState(() => validation = '请输入密码确认注销');
      return;
    }
    setState(() => validation = null);
    await accounts.signOut(deletePassword: value);
  }

  List<Widget> form(ThemeData theme) {
    final busy = accounts.busy;
    return [
      if (!reauth)
        SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('登录')),
              ButtonSegment(value: true, label: Text('注册')),
            ],
            selected: {
              register
            },
            onSelectionChanged: busy
                ? null
                : (set) => setState(() {
                      register = set.single;
                      validation = null;
                      repeat.clear();
                    })),
      const SizedBox(height: 20),
      TextField(
          controller: name,
          enabled: !busy && !reauth,
          autocorrect: false,
          enableSuggestions: false,
          autofillHints: const [AutofillHints.username],
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
              labelText: register ? '邮箱' : '邮箱或用户名',
              hintText: register ? 'name@example.com' : '邮箱或用户名',
              prefixIcon: const Icon(Icons.alternate_email))),
      const SizedBox(height: 14),
      TextField(
          controller: password,
          obscureText: !visible,
          enabled: !busy,
          enableSuggestions: false,
          autocorrect: false,
          autofillHints: [
            register ? AutofillHints.newPassword : AutofillHints.password
          ],
          onSubmitted: register ? null : (_) => submit(),
          textInputAction:
              register ? TextInputAction.next : TextInputAction.done,
          decoration: InputDecoration(
              labelText: '密码',
              hintText: '至少 10 个字符',
              prefixIcon: const Icon(Icons.lock_outline),
              suffixIcon: IconButton(
                  tooltip: visible ? '隐藏密码' : '显示密码',
                  icon: Icon(visible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined),
                  onPressed: () => setState(() => visible = !visible)))),
      if (register) ...[
        const SizedBox(height: 14),
        TextField(
            controller: repeat,
            enabled: !busy,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(
                labelText: '确认密码', prefixIcon: Icon(Icons.lock_reset))),
        CheckboxListTile(
            value: copyGuest,
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            title: const Text('复制本机模式的历史到新账号'),
            subtitle: const Text('仅在这台手机复制，保留原记录。'),
            onChanged:
                busy ? null : (v) => setState(() => copyGuest = v ?? false)),
      ] else if (!reauth)
        Align(
            alignment: Alignment.centerRight,
            child: TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                          recovering = true;
                          recoveryName.text = name.text.trim().toLowerCase();
                          validation = null;
                          status = null;
                        }),
                child: const Text('忘记密码？'))),
      const SizedBox(height: 20),
      FilledButton(
          onPressed: busy ? null : submit,
          child: Text(register ? '注册并登录' : '登录')),
      if (reauth)
        TextButton(
            onPressed: busy ? null : () => setState(() => reauth = false),
            child: const Text('返回账号')),
      const SizedBox(height: 14),
      Text('仅用于时光锚的独立账号。登录后可选择备份或恢复。忘记密码时可用注册时的恢复码找回；旧账号登录后也能设置恢复码。',
          style: theme.textTheme.bodySmall),
    ];
  }

  List<Widget> recoveryForm(ThemeData theme) {
    final busy = accounts.busy;
    return [
      Text('用恢复码找回密码',
          style: theme.textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      Text('恢复码在你注册账号或设置恢复时生成，只显示一次。它不是登录密码。',
          style: theme.textTheme.bodySmall),
      const SizedBox(height: 18),
      TextField(
          controller: recoveryName,
          enabled: !busy,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
              labelText: '注册邮箱或用户名', prefixIcon: Icon(Icons.alternate_email))),
      const SizedBox(height: 14),
      TextField(
          controller: recoveryCode,
          enabled: !busy,
          autocorrect: false,
          enableSuggestions: false,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
              labelText: '恢复码',
              hintText: 'XXXX-XXXX-XXXX-XXXX-XXXX-XXXX',
              prefixIcon: Icon(Icons.key_outlined))),
      const SizedBox(height: 14),
      TextField(
          controller: newPassword,
          obscureText: !visible,
          enabled: !busy,
          enableSuggestions: false,
          autocorrect: false,
          autofillHints: const [AutofillHints.newPassword],
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
              labelText: '新密码',
              hintText: '至少 10 个字符',
              prefixIcon: const Icon(Icons.lock_outline),
              suffixIcon: IconButton(
                  tooltip: visible ? '隐藏密码' : '显示密码',
                  icon: Icon(visible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined),
                  onPressed: () => setState(() => visible = !visible)))),
      const SizedBox(height: 14),
      TextField(
          controller: newRepeat,
          obscureText: true,
          enabled: !busy,
          enableSuggestions: false,
          autocorrect: false,
          onSubmitted: (_) => recoverSubmit(),
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
              labelText: '确认新密码', prefixIcon: Icon(Icons.lock_reset))),
      const SizedBox(height: 20),
      FilledButton(
          onPressed: busy ? null : recoverSubmit, child: const Text('重置密码并登录')),
      TextButton(
          onPressed: busy
              ? null
              : () => setState(() {
                    recovering = false;
                    validation = null;
                    status = null;
                  }),
          child: const Text('返回登录')),
    ];
  }

  List<Widget> panel(ThemeData theme) {
    final info = accounts.info;
    final busy = accounts.busy;
    final has = (info?.rev ?? 0) > 0;
    return [
      Card(
          child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Expanded(
                          child: Text(
                              has
                                  ? '最近一次备份'
                                  : info == null
                                      ? '查询备份状态'
                                      : '还没有云端备份',
                              style: theme.textTheme.titleMedium)),
                      IconButton(
                          tooltip: '刷新',
                          onPressed: busy ? null : accounts.refresh,
                          icon: const Icon(Icons.refresh)),
                    ]),
                    if (has)
                      Text(
                          '${DateFormat("yyyy-MM-dd HH:mm").format(DateTime.fromMillisecondsSinceEpoch(info!.saved))}   ${(info.bytes / 1024).toStringAsFixed(1)} KB'),
                    const SizedBox(height: 8),
                    Text(
                        accounts.conflict
                            ? '云端有不同版本，请先核对。自动备份不会覆盖它。'
                            : '备份需主动开启，云端只保留最近一份。',
                        style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 14),
                    SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                            onPressed: busy || info == null ? null : upload,
                            icon: const Icon(Icons.cloud_upload_outlined),
                            label: const Text('立即加密备份'))),
                    if (has)
                      SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                              onPressed: busy ? null : restore,
                              icon: const Icon(Icons.cloud_download_outlined),
                              label: const Text('恢复云端记录'))),
                    if (canUndo)
                      TextButton(
                          onPressed: busy
                              ? null
                              : () async {
                                  if (await confirm('撤销上次恢复？',
                                          '恢复后新增的记录也会被替换。自动备份将关闭。', '撤销恢复') &&
                                      mounted) await accounts.undo();
                                },
                          child: const Text('撤销上次恢复')),
                  ]))),
      SwitchListTile(
          title: const Text('每日自动备份'),
          value: accounts.automatic,
          subtitle: const Text('上次备份或恢复满 24 小时后，打开应用且无进行中目标时尝试。'),
          onChanged: busy
              ? null
              : (v) async {
                  if (v &&
                      !await confirm(
                          '开启每日自动备份？',
                          '每次成功上传都会替换上一份云端备份。包含应用包名、使用时间、目标、备注、复盘、标签、模板和统计，不含 AI 密钥与对话。数据在手机上加密后上传。',
                          '开启')) return;
                  if (mounted) await accounts.enableAutomatic(v);
                }),
      ListTile(
          leading: const Icon(Icons.key_outlined),
          title: Text(accounts.recoveryEnabled ? '重新生成恢复码' : '设置恢复码'),
          subtitle: Text(accounts.recoveryEnabled
              ? '忘记密码时可凭恢复码找回，旧恢复码将失效'
              : '当前账号尚未设置找回密码的恢复码'),
          onTap: busy
              ? null
              : () async {
                  if (accounts.recoveryEnabled &&
                      !await confirm(
                          '重新生成恢复码？',
                          '旧恢复码会立即失效。新恢复码只显示一次，请立即抄写或保存在安全的地方。',
                          '重新生成')) return;
                  if (!mounted) return;
                  final ok = await accounts.enableRecovery();
                  if (!mounted) return;
                  if (ok && accounts.recoveryCode != null) {
                    await _showRecoveryCode(accounts.recoveryCode!);
                  }
                  accounts.clearRecoveryCode();
                }),
      const Divider(),
      ListTile(
          leading: const Icon(Icons.lock_reset),
          title: const Text('重新验证登录'),
          onTap: busy
              ? null
              : () => setState(() {
                    reauth = true;
                    register = false;
                    validation = null;
                    status = null;
                  })),
      ListTile(
          leading: const Icon(Icons.logout),
          title: const Text('退出登录'),
          subtitle: const Text('返回本机模式，账号历史单独保留'),
          onTap: busy
              ? null
              : () async {
                  if (await confirm(
                          '退出登录？', '本机账号历史会保留，重新登录后可查看。未备份的记录不会随账号迁移。', '退出') &&
                      mounted) await accounts.signOut();
                }),
      TextButton(
          onPressed: busy ? null : remove,
          child:
              Text('注销账号', style: TextStyle(color: theme.colorScheme.error))),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
        listenable: accounts,
        builder: (context, _) {
          final s = accounts.session;
          final message = validation ?? accounts.error;
          return PopScope(
              canPop: !accounts.busy,
              child: Scaffold(
                appBar: AppBar(title: const Text('账号与云备份')),
                body: SafeArea(
                    child: Center(
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: ListView(
                                padding:
                                    const EdgeInsets.fromLTRB(20, 12, 20, 28),
                                children: [
                                  Icon(
                                      s == null
                                          ? Icons.cloud_outlined
                                          : Icons.verified_user_outlined,
                                      size: 46,
                                      color: theme.colorScheme.primary),
                                  const SizedBox(height: 12),
                                  Text(s?.name ?? '换台手机，接着记录',
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.titleLarge
                                          ?.copyWith(
                                              fontWeight: FontWeight.bold)),
                                  const SizedBox(height: 8),
                                  Text(
                                      s == null
                                          ? '可跳过登录，继续使用本机模式'
                                          : '当前账号与本机模式的历史相互独立',
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.bodyMedium),
                                  const SizedBox(height: 18),
                                  if (accounts.busy) ...[
                                    const LinearProgressIndicator(),
                                    Text(accounts.progress!,
                                        textAlign: TextAlign.center)
                                  ],
                                  if (message != null && !accounts.busy)
                                    Padding(
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 8),
                                        child: Text(message,
                                            style: TextStyle(
                                                color:
                                                    theme.colorScheme.error))),
                                  if (status != null &&
                                      message == null &&
                                      !accounts.busy)
                                    Text(status!, textAlign: TextAlign.center),
                                  if (s == null && recovering)
                                    ...recoveryForm(theme)
                                  else if (s == null || reauth)
                                    ...form(theme)
                                  else
                                    ...panel(theme),
                                ])))),
              ));
        });
  }
}

class _RecoveryCodeDialog extends StatefulWidget {
  const _RecoveryCodeDialog({required this.code, this.firstTime = false});
  final String code;
  final bool firstTime;
  @override
  State<_RecoveryCodeDialog> createState() => _RecoveryCodeDialogState();
}

class _RecoveryCodeDialogState extends State<_RecoveryCodeDialog> {
  bool copied = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      scrollable: true,
      title: Row(children: [
        Icon(Icons.key_outlined, color: theme.colorScheme.primary),
        const SizedBox(width: 8),
        const Expanded(child: Text('请保存恢复码')),
      ]),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(
            widget.firstTime
                ? '账号已创建。这个恢复码只显示这一次，关闭后不会再次显示。'
                : '恢复码已生成。这个恢复码只显示这一次，关闭后不会再次显示。',
            style: theme.textTheme.bodyMedium),
        const SizedBox(height: 16),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withValues(alpha: .55),
              borderRadius: BorderRadius.circular(14)),
          child: SelectableText(widget.code,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                  fontFamily: 'monospace',
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.bold)),
        ),
        const SizedBox(height: 14),
        Text('忘记密码时，用恢复码重置密码并继续解密云端备份。恢复码丢失后，加密备份无法恢复；请抄写或保存在密码管理器中，不要发给他人。',
            style: theme.textTheme.bodySmall),
      ]),
      actions: [
        TextButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: widget.code));
            if (mounted) setState(() => copied = true);
          },
          icon: Icon(copied ? Icons.check : Icons.copy_outlined),
          label: Text(copied ? '已复制' : '复制'),
        ),
        FilledButton(
            onPressed: () => Navigator.pop(context), child: const Text('我已保存')),
      ],
    );
  }
}
