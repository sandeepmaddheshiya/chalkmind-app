import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/whiteboard/state/whiteboard_notifier.dart';
import '../backend/account.dart';
import '../backend/api_client.dart';
import 'backup_service.dart';

@immutable
class BackupState {
  /// Back up automatically (Plus).
  final bool auto;
  final bool running;
  final DateTime? lastBackupAt;
  final String? lastError;
  final CloudStatus? status;

  /// Cloud boards that are not on this device.
  final List<CloudBoard> notOnDevice;

  const BackupState({
    this.auto = true,
    this.running = false,
    this.lastBackupAt,
    this.lastError,
    this.status,
    this.notOnDevice = const [],
  });

  BackupState copyWith({
    bool? auto,
    bool? running,
    DateTime? Function()? lastBackupAt,
    String? Function()? lastError,
    CloudStatus? Function()? status,
    List<CloudBoard>? notOnDevice,
  }) => BackupState(
    auto: auto ?? this.auto,
    running: running ?? this.running,
    lastBackupAt: lastBackupAt != null ? lastBackupAt() : this.lastBackupAt,
    lastError: lastError != null ? lastError() : this.lastError,
    status: status != null ? status() : this.status,
    notOnDevice: notOnDevice ?? this.notOnDevice,
  );
}

final backupServiceProvider = Provider<BackupService>(
  (ref) => BackupService(
    HttpBackupApi(ref.read(accountProvider.notifier).api),
    ref.read(projectStorageProvider),
  ),
);

/// Runs cloud backups: automatically for Plus (at most every few minutes,
/// when the home screen shows and when the app goes to the background), or
/// on request.
class BackupController extends Notifier<BackupState> {
  static const _autoKey = 'backup.auto';
  static const _lastKey = 'backup.lastAt';

  /// Minimum time between automatic backups.
  static Duration autoInterval = const Duration(minutes: 3);

  DateTime _lastAttempt = DateTime.fromMillisecondsSinceEpoch(0);
  AppLifecycleListener? _lifecycle;

  BackupService get _service => ref.read(backupServiceProvider);

  @override
  BackupState build() {
    _lifecycle = AppLifecycleListener(
      onPause: () => unawaited(maybeAutoBackup()),
    );
    ref.onDispose(() => _lifecycle?.dispose());
    ref.listen(accountProvider.select((s) => s.me?.userId), (prev, next) {
      if (next != null && next != prev) unawaited(refreshStatus());
      if (next == null) {
        state = BackupState(auto: state.auto, lastBackupAt: state.lastBackupAt);
      }
    });
    unawaited(_loadPrefs());
    return const BackupState();
  }

  bool get _signedIn => ref.read(accountProvider).signedIn;
  bool get _isPlus => ref.read(accountProvider).me?.plan.isPlus ?? false;

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final last = prefs.getString(_lastKey);
    if (!ref.mounted) return;
    state = state.copyWith(
      auto: prefs.getBool(_autoKey) ?? true,
      lastBackupAt: () => last == null ? null : DateTime.tryParse(last),
    );
  }

  Future<void> setAuto(bool on) async {
    state = state.copyWith(auto: on);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoKey, on);
    if (on) unawaited(backupNow());
  }

  /// Reloads usage and the list of backed-up boards.
  Future<void> refreshStatus() async {
    if (!_signedIn) return;
    try {
      final st = await _service.api.status();
      await _applyStatus(st);
    } on ApiException catch (e) {
      debugPrint('Backup: status failed: $e');
    }
  }

  Future<void> _applyStatus(CloudStatus st) async {
    final local = {
      for (final p in await ref.read(projectStorageProvider).listProjects())
        p.id,
    };
    if (!ref.mounted) return;
    state = state.copyWith(
      status: () => st,
      notOnDevice: [
        for (final b in st.boards)
          if (!local.contains(b.id)) b,
      ],
    );
  }

  /// Backs up now if automatic backup is on and it's been a while.
  Future<void> maybeAutoBackup() async {
    if (!state.auto || !_signedIn || !_isPlus) return;
    if (DateTime.now().difference(_lastAttempt) < autoInterval) return;
    await backupNow();
  }

  /// Uploads changed boards. Returns the report (null if already running or
  /// signed out).
  Future<BackupReport?> backupNow() async {
    if (state.running || !_signedIn) return null;
    _lastAttempt = DateTime.now();
    state = state.copyWith(running: true);
    try {
      final st = await _service.api.status();
      final report = await _service.backupAll(status: st);
      if (!ref.mounted) return report;
      if (report.error == null && report.failed.isEmpty) {
        final now = DateTime.now();
        state = state.copyWith(lastBackupAt: () => now, lastError: () => null);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_lastKey, now.toIso8601String());
      } else {
        state = state.copyWith(
          lastError: () =>
              report.error ??
              'Could not back up: ${report.failed.take(3).join(', ')}',
        );
      }
      await _applyStatus(await _service.api.status());
      return report;
    } on ApiException catch (e) {
      if (ref.mounted) state = state.copyWith(lastError: () => e.userMessage);
      return BackupReport(error: e.userMessage);
    } finally {
      if (ref.mounted) state = state.copyWith(running: false);
    }
  }

  /// Downloads [boards] onto this device. Returns how many were restored.
  Future<int> restore(List<CloudBoard> boards) async {
    var n = 0;
    state = state.copyWith(running: true);
    try {
      for (final b in boards) {
        try {
          await _service.restore(b);
          n++;
        } catch (e) {
          debugPrint('Backup: restore ${b.id} failed: $e');
          if (ref.mounted) {
            state = state.copyWith(
              lastError: () => 'Could not restore "${b.title}".',
            );
          }
        }
      }
      await refreshStatus();
    } finally {
      if (ref.mounted) state = state.copyWith(running: false);
    }
    return n;
  }

  /// Call when a board is deleted on the device.
  Future<void> boardDeleted(String id) async {
    if (!_signedIn) return;
    final inCloud = state.status?.boards.any((b) => b.id == id) ?? true;
    if (!inCloud) return;
    await _service.boardDeleted(id);
    unawaited(refreshStatus());
  }
}

final backupControllerProvider =
    NotifierProvider<BackupController, BackupState>(BackupController.new);
