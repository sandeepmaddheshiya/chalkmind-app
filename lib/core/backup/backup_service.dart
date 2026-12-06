import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/whiteboard/models/project_model.dart';
import '../backend/api_client.dart';
import '../storage/asset_store.dart';
import '../storage/project_storage_service.dart';

/// A picture or PDF file a board uses, as stored in the backup.
class CloudAsset {
  final String path; // relative to the asset store
  final String sha;
  final int size;
  const CloudAsset(this.path, this.sha, this.size);

  factory CloudAsset.fromJson(Map<String, dynamic> j) => CloudAsset(
    j['path'] as String,
    j['sha'] as String,
    (j['size'] as num?)?.toInt() ?? 0,
  );
  Map<String, dynamic> toJson() => {'path': path, 'sha': sha, 'size': size};
}

/// A board in the cloud backup.
class CloudBoard {
  final String id;
  final String title;
  final int pages;
  final DateTime updatedAt;
  final DateTime uploadedAt;
  final int size;
  final List<CloudAsset> assets;

  const CloudBoard({
    required this.id,
    required this.title,
    required this.pages,
    required this.updatedAt,
    required this.uploadedAt,
    required this.size,
    this.assets = const [],
  });

  int get totalBytes => size + assets.fold(0, (a, b) => a + b.size);

  factory CloudBoard.fromJson(Map<String, dynamic> j) => CloudBoard(
    id: j['id'] as String,
    title: j['title'] as String? ?? 'Untitled',
    pages: (j['pages'] as num?)?.toInt() ?? 1,
    updatedAt: DateTime.parse(j['updatedAt'] as String),
    uploadedAt: DateTime.parse(j['uploadedAt'] as String),
    size: (j['size'] as num?)?.toInt() ?? 0,
    assets: [
      for (final a in (j['assets'] as List?) ?? const [])
        CloudAsset.fromJson(a as Map<String, dynamic>),
    ],
  );
}

class CloudStatus {
  final bool canBackup;
  final int usedBytes;
  final int quotaBytes;
  final int maxFileBytes;
  final List<CloudBoard> boards;

  const CloudStatus({
    required this.canBackup,
    required this.usedBytes,
    required this.quotaBytes,
    required this.maxFileBytes,
    required this.boards,
  });

  factory CloudStatus.fromJson(Map<String, dynamic> j) => CloudStatus(
    canBackup: j['canBackup'] == true,
    usedBytes: (j['usedBytes'] as num?)?.toInt() ?? 0,
    quotaBytes: (j['quotaBytes'] as num?)?.toInt() ?? 0,
    maxFileBytes: (j['maxFileBytes'] as num?)?.toInt() ?? 0,
    boards: [
      for (final b in (j['boards'] as List?) ?? const [])
        CloudBoard.fromJson(b as Map<String, dynamic>),
    ],
  );
}

/// The server's backup endpoints (an interface so tests can fake them).
abstract class BackupApi {
  Future<CloudStatus> status();
  Future<List<String>> missing(List<String> shas);
  Future<void> putAsset(String sha, Uint8List bytes);
  Future<Uint8List> getAsset(String sha);
  Future<void> putBoard(String id, Map<String, dynamic> meta, Uint8List gz);
  Future<Uint8List> getBoard(String id);
  Future<void> deleteBoard(String id);
}

class HttpBackupApi implements BackupApi {
  final ApiClient api;
  HttpBackupApi(this.api);

  @override
  Future<CloudStatus> status() async =>
      CloudStatus.fromJson(await api.get('/v1/backup'));

  @override
  Future<List<String>> missing(List<String> shas) async {
    final j = await api.post('/v1/backup/assets/check', {'shas': shas});
    return [for (final s in (j['missing'] as List?) ?? const []) s as String];
  }

  @override
  Future<void> putAsset(String sha, Uint8List bytes) =>
      api.bytes('PUT', '/v1/backup/assets/$sha', body: bytes);

  @override
  Future<Uint8List> getAsset(String sha) =>
      api.bytes('GET', '/v1/backup/assets/$sha');

  @override
  Future<void> putBoard(String id, Map<String, dynamic> meta, Uint8List gz) =>
      api.bytes(
        'PUT',
        '/v1/backup/boards/$id',
        body: gz,
        headers: {
          'Content-Type': 'application/gzip',
          'X-Board-Meta': base64Url
              .encode(utf8.encode(jsonEncode(meta)))
              .replaceAll('=', ''),
        },
      );

  @override
  Future<Uint8List> getBoard(String id) =>
      api.bytes('GET', '/v1/backup/boards/$id');

  @override
  Future<void> deleteBoard(String id) async {
    await api.delete('/v1/backup/boards/$id');
  }
}

/// What one backup run did.
class BackupReport {
  final int uploaded;
  final int deleted;
  final List<String> failed; // board titles
  final String? error; // why nothing could be backed up
  const BackupReport({
    this.uploaded = 0,
    this.deleted = 0,
    this.failed = const [],
    this.error,
  });
}

// --- Work that runs in a background isolate --------------------------------

Uint8List _gzipJson(Map<String, dynamic> json) =>
    Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(json))));

String _gunzipString(Uint8List gz) => utf8.decode(gzip.decode(gz));

/// [path, sha, size] for each existing file (missing files are skipped).
List<List<Object>> _hashFiles(List<List<String>> relAbs) {
  final out = <List<Object>>[];
  for (final pair in relAbs) {
    final f = File(pair[1]);
    if (!f.existsSync()) continue;
    final bytes = f.readAsBytesSync();
    out.add([pair[0], sha256.convert(bytes).toString(), bytes.length]);
  }
  return out;
}

/// Backs boards up to the Chalkmind server and restores them.
///
/// Boards are uploaded when they changed since their last backup. Pictures
/// and PDFs are uploaded once (by content hash). Boards deleted on the device
/// are deleted from the backup too (remembered if offline).
class BackupService {
  final BackupApi api;
  final ProjectStorageService storage;
  static const _pendingDeletesKey = 'backup.pendingDeletes';

  BackupService(this.api, this.storage);

  /// Asset-store files a board needs, relative paths. PDF pages keep their
  /// source PDF (pages re-render from it) or, for old imports, the rendered
  /// page and word boxes.
  static List<String> assetPathsOf(ProjectModel p) {
    final out = <String>{};
    for (final page in p.pages) {
      final pdf = page.pdf;
      if (pdf != null) {
        if (pdf.pdfPath != null) {
          out.add(pdf.pdfPath!);
        } else {
          out.add(pdf.imagePath);
          if (pdf.wordsPath != null) out.add(pdf.wordsPath!);
        }
      }
      for (final img in page.images) {
        out.add(img.path);
      }
    }
    return out.toList();
  }

  /// A relative asset path from the server is only used if it stays inside
  /// the asset store.
  static bool safeRelativePath(String p) =>
      p.isNotEmpty &&
      !p.startsWith('/') &&
      !p.contains('\\') &&
      !p.split('/').any((s) => s == '..' || s.isEmpty);

  Future<List<String>> _pendingDeletes() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_pendingDeletesKey) ?? [];
  }

  Future<void> _setPendingDeletes(List<String> ids) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_pendingDeletesKey, ids);
  }

  /// Removes a board deleted on the device from the backup (now, or on the
  /// next backup if offline).
  Future<void> boardDeleted(String id) async {
    try {
      await api.deleteBoard(id);
    } on ApiException catch (e) {
      if (e.status == 404) return;
      final pending = await _pendingDeletes();
      if (!pending.contains(id)) {
        await _setPendingDeletes([...pending, id]);
      }
    }
  }

  /// Uploads every board that changed since its last backup.
  Future<BackupReport> backupAll({CloudStatus? status}) async {
    final st = status ?? await api.status();
    if (!st.canBackup) {
      return const BackupReport(error: 'Cloud backup is part of Plus.');
    }

    var deleted = 0;
    final pending = await _pendingDeletes();
    final still = <String>[];
    for (final id in pending) {
      try {
        await api.deleteBoard(id);
        deleted++;
      } on ApiException catch (e) {
        if (e.status != 404) still.add(id);
      }
    }
    if (pending.isNotEmpty) await _setPendingDeletes(still);

    final remote = {for (final b in st.boards) b.id: b};
    final local = await storage.listProjects();
    var uploaded = 0;
    final failed = <String>[];
    for (final summary in local) {
      final r = remote[summary.id];
      // The server keeps milliseconds; ignore finer differences.
      if (r != null &&
          summary.updatedAt.difference(r.updatedAt).inMilliseconds <= 0) {
        continue;
      }
      if (still.contains(summary.id)) continue;
      try {
        await _upload(summary.id);
        uploaded++;
      } on ApiException catch (e) {
        if (e.code == 'backup_full' || e.code == 'plus_required') {
          return BackupReport(
            uploaded: uploaded,
            deleted: deleted,
            failed: [...failed, summary.title],
            error: e.message,
          );
        }
        if (e.isNetwork) {
          return BackupReport(
            uploaded: uploaded,
            deleted: deleted,
            error: e.userMessage,
          );
        }
        failed.add(summary.title);
      }
    }
    return BackupReport(uploaded: uploaded, deleted: deleted, failed: failed);
  }

  Future<void> _upload(String id) async {
    final project = await storage.loadProject(id);
    if (project == null) return;
    final root = AssetStore.root;
    final rel = assetPathsOf(project);
    final hashed = root == null
        ? <List<Object>>[]
        : await compute(_hashFiles, [
            for (final r in rel) [r, '$root/$r'],
          ]);
    final assets = [
      for (final h in hashed)
        CloudAsset(h[0] as String, h[1] as String, h[2] as int),
    ];
    if (assets.isNotEmpty) {
      final missing = (await api.missing([
        for (final a in assets) a.sha,
      ])).toSet();
      for (final a in assets) {
        if (!missing.remove(a.sha)) continue;
        await api.putAsset(a.sha, await File('$root/${a.path}').readAsBytes());
      }
    }
    final gz = await compute(_gzipJson, project.toJson());
    await api.putBoard(id, {
      'title': project.title,
      'pages': project.pages.length,
      'updatedAt': project.updatedAt.toUtc().toIso8601String(),
      'assets': [for (final a in assets) a.toJson()],
    }, gz);
  }

  /// Downloads a board and its pictures/PDFs onto this device.
  Future<ProjectModel> restore(CloudBoard board) async {
    final gz = await api.getBoard(board.id);
    final project = await compute(
      decodeProjectJson,
      await compute(_gunzipString, gz),
    );
    final root = AssetStore.root;
    if (root != null) {
      for (final a in board.assets) {
        if (!safeRelativePath(a.path)) continue;
        final f = File('$root/${a.path}');
        if (f.existsSync()) continue;
        final bytes = await api.getAsset(a.sha);
        await f.parent.create(recursive: true);
        await f.writeAsBytes(bytes, flush: true);
      }
    }
    await storage.saveProject(project);
    return project;
  }
}
