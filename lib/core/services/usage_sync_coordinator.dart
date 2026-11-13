import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

enum UsageSyncPhase { idle, syncing, success, error }

@immutable
class UsageSyncState {
  const UsageSyncState({
    this.phase = UsageSyncPhase.idle,
    this.lastSuccessAt,
    this.backfilledDays = 0,
    this.message,
  });

  final UsageSyncPhase phase;
  final DateTime? lastSuccessAt;
  final int backfilledDays;
  final String? message;

  bool get isSyncing => phase == UsageSyncPhase.syncing;

  UsageSyncState copyWith({
    UsageSyncPhase? phase,
    DateTime? lastSuccessAt,
    int? backfilledDays,
    String? message,
    bool clearMessage = false,
  }) {
    return UsageSyncState(
      phase: phase ?? this.phase,
      lastSuccessAt: lastSuccessAt ?? this.lastSuccessAt,
      backfilledDays: backfilledDays ?? this.backfilledDays,
      message: clearMessage ? null : (message ?? this.message),
    );
  }
}

/// 当前数据同步进度。时间轴负责真正读写，各页面只负责展示和请求。
final usageSyncStateProvider =
    StateProvider<UsageSyncState>((ref) => const UsageSyncState());

/// 每次自增代表一次“请立即同步”的请求，避免页面之间直接持有 State 引用。
final usageSyncRequestProvider = StateProvider<int>((ref) => 0);

void requestUsageDataSync(WidgetRef ref) {
  ref.read(usageSyncRequestProvider.notifier).update((value) => value + 1);
}

/// 权限从「缺失」变成「齐全」时的同步请求，做一次短窗口去重。
///
/// 五个主页面放在 IndexedStack 里会同时 build，时间轴/统计/小智各有一条
/// 权限提示；如果每条都直接 request，启动瞬间会并发发起 3–4 次「先清后写」
/// 的同步，互相把对方刚写入的数据清掉，表现就是数字忽大忽小、同步时间不对。
DateTime? _lastPermissionSyncAt;

void requestUsageDataSyncAfterPermission(WidgetRef ref) {
  final now = DateTime.now();
  final last = _lastPermissionSyncAt;
  if (last != null && now.difference(last) < const Duration(seconds: 5)) {
    return;
  }
  _lastPermissionSyncAt = now;
  requestUsageDataSync(ref);
}
