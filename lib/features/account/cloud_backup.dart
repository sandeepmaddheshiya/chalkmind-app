import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend/account.dart';
import '../../core/backup/backup_controller.dart';
import '../../core/backup/backup_service.dart';
import 'account_sheets.dart';
import 'account_style.dart';

String formatBytes(int b) {
  if (b < 1024 * 1024) return '${(b / 1024).ceil()} KB';
  if (b < 1024 * 1024 * 1024) {
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}

/// Account screen card: backup status, automatic backup switch, back up now,
/// restore. Free users see what Plus adds.
class CloudBackupCard extends ConsumerStatefulWidget {
  const CloudBackupCard({super.key});

  @override
  ConsumerState<CloudBackupCard> createState() => _CloudBackupCardState();
}

class _CloudBackupCardState extends ConsumerState<CloudBackupCard> {
  @override
  void initState() {
    super.initState();
    Future.microtask(
      () => ref.read(backupControllerProvider.notifier).refreshStatus(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final b = ref.watch(backupControllerProvider);
    final isPlus = ref.watch(
      accountProvider.select((s) => s.me?.plan.isPlus ?? false),
    );
    final st = b.status;
    final n = ref.read(backupControllerProvider.notifier);

    Widget body;
    if (!isPlus) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Keep every board safe in your Chalkmind account, and get them '
            'back on a new phone or tablet. Part of Plus.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.icon(
                onPressed: () => showPaywall(context),
                icon: const Icon(Icons.workspace_premium_rounded, size: 18),
                label: const Text('Get Plus'),
              ),
              if (b.notOnDevice.isNotEmpty) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () => showRestoreSheet(context),
                  child: Text('Restore ${b.notOnDevice.length}'),
                ),
              ],
            ],
          ),
        ],
      );
    } else {
      final used = st?.usedBytes ?? 0, quota = st?.quotaBytes ?? 0;
      final ratio = quota == 0 ? 0.0 : (used / quota).clamp(0.0, 1.0);
      final count = st?.boards.length ?? 0;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            b.running
                ? 'Backing up…'
                : b.lastError != null
                ? b.lastError!
                : b.lastBackupAt == null
                ? 'Not backed up yet'
                : 'Last backup ${_ago(b.lastBackupAt!)}',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: b.lastError != null && !b.running
                  ? theme.colorScheme.error
                  : null,
            ),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: b.running && st == null ? null : ratio,
              minHeight: 6,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            st == null
                ? ' '
                : '$count board${count == 1 ? '' : 's'} · '
                      '${formatBytes(used)} of ${formatBytes(quota)}',
            style: theme.textTheme.bodySmall,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Back up automatically'),
            subtitle: const Text('After you edit a board'),
            value: b.auto,
            onChanged: n.setAuto,
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: b.running ? null : () => _backupNow(context),
                icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                label: const Text('Back up now'),
              ),
              OutlinedButton.icon(
                onPressed: b.running || count == 0
                    ? null
                    : () => showRestoreSheet(context),
                icon: const Icon(Icons.cloud_download_outlined, size: 18),
                label: Text(
                  b.notOnDevice.isEmpty
                      ? 'Restore'
                      : 'Restore (${b.notOnDevice.length} new)',
                ),
              ),
            ],
          ),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AccountColors.panel(isDark),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AccountColors.border(isDark)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.cloud_done_outlined,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Text(
                'Cloud backup',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (b.running) ...[
                const Spacer(),
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          body,
        ],
      ),
    );
  }

  Future<void> _backupNow(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final r = await ref.read(backupControllerProvider.notifier).backupNow();
    if (r == null) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          r.error ??
              (r.failed.isNotEmpty
                  ? 'Some boards could not be backed up.'
                  : r.uploaded == 0
                  ? 'Everything is already backed up.'
                  : 'Backed up ${r.uploaded} board${r.uploaded == 1 ? '' : 's'}.'),
        ),
      ),
    );
  }
}

/// Lets the user pick backed-up boards to download onto this device.
Future<int?> showRestoreSheet(BuildContext context) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (_) => const _RestoreSheet(),
  );
}

class _RestoreSheet extends ConsumerStatefulWidget {
  const _RestoreSheet();

  @override
  ConsumerState<_RestoreSheet> createState() => _RestoreSheetState();
}

class _RestoreSheetState extends ConsumerState<_RestoreSheet> {
  late Set<String> _chosen;

  @override
  void initState() {
    super.initState();
    _chosen = {
      for (final b in ref.read(backupControllerProvider).notOnDevice) b.id,
    };
  }

  @override
  Widget build(BuildContext context) {
    final b = ref.watch(backupControllerProvider);
    final boards = b.status?.boards ?? const <CloudBoard>[];
    final missing = {for (final x in b.notOnDevice) x.id};
    final theme = Theme.of(context);
    final chosen = boards.where((x) => _chosen.contains(x.id)).toList();

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
              child: Text(
                'Restore from cloud backup',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                'Boards on this device are replaced by their backed-up copy.',
                style: theme.textTheme.bodySmall,
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final x in boards)
                    CheckboxListTile(
                      value: _chosen.contains(x.id),
                      onChanged: b.running
                          ? null
                          : (v) => setState(
                              () => v == true
                                  ? _chosen.add(x.id)
                                  : _chosen.remove(x.id),
                            ),
                      title: Text(
                        x.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${x.pages} page${x.pages == 1 ? '' : 's'} · '
                        '${formatBytes(x.totalBytes)} · '
                        '${missing.contains(x.id) ? 'not on this device' : 'on this device'}',
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: FilledButton.icon(
                onPressed: chosen.isEmpty || b.running
                    ? null
                    : () async {
                        final nav = Navigator.of(context);
                        final n = await ref
                            .read(backupControllerProvider.notifier)
                            .restore(chosen);
                        nav.pop(n);
                      },
                icon: b.running
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_download_outlined),
                label: Text(
                  b.running
                      ? 'Restoring…'
                      : 'Restore ${chosen.length} board${chosen.length == 1 ? '' : 's'}',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Home-screen banner when the backup has boards this device doesn't.
class CloudRestoreBanner extends ConsumerWidget {
  final VoidCallback onRestored;
  const CloudRestoreBanner({super.key, required this.onRestored});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final missing = ref.watch(
      backupControllerProvider.select((s) => s.notOnDevice.length),
    );
    if (missing == 0) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_download_outlined, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              '$missing board${missing == 1 ? '' : 's'} in your cloud backup '
              '${missing == 1 ? "isn't" : "aren't"} on this device.',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ),
          TextButton(
            onPressed: () async {
              final n = await showRestoreSheet(context);
              if (n != null && n > 0) onRestored();
            },
            child: const Text('Restore'),
          ),
        ],
      ),
    );
  }
}
