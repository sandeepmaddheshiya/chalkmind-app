// Cloud backup: what gets uploaded, pictures stored once, deletions while
// offline, and restoring onto a new device.
import 'dart:convert';
import 'dart:io';

import 'package:boardflow/core/backend/api_client.dart';
import 'package:boardflow/core/backup/backup_service.dart';
import 'package:boardflow/core/storage/asset_store.dart';
import 'package:boardflow/core/storage/project_storage_service.dart';
import 'package:boardflow/features/whiteboard/models/image_model.dart';
import 'package:boardflow/features/whiteboard/models/page_model.dart';
import 'package:boardflow/features/whiteboard/models/pdf_page_attachment.dart';
import 'package:boardflow/features/whiteboard/models/project_model.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// In-memory boards instead of files.
class MemoryStorage extends ProjectStorageService {
  final Map<String, ProjectModel> boards = {};
  @override
  Future<void> saveProject(ProjectModel project) async =>
      boards[project.id] = project;
  @override
  Future<ProjectModel?> loadProject(String projectId) async =>
      boards[projectId];
  @override
  Future<List<ProjectModel>> listProjects() async => [
    for (final b in boards.values) b.summary(),
  ];
}

/// Behaves like the server: Plus check, missing-asset check, millisecond
/// timestamps.
class FakeServer implements BackupApi {
  bool plus = true;
  bool offline = false;
  final Map<String, Uint8List> assets = {};
  final Map<String, Uint8List> boards = {};
  final Map<String, Map<String, dynamic>> metas = {};
  final List<String> uploads = [];
  final List<String> deletes = [];

  void _net() {
    if (offline) throw const ApiException(0, 'network', 'offline');
  }

  @override
  Future<CloudStatus> status() async {
    _net();
    return CloudStatus(
      canBackup: plus,
      usedBytes: 0,
      quotaBytes: 1 << 30,
      maxFileBytes: 50 << 20,
      boards: [
        for (final e in metas.entries)
          CloudBoard(
            id: e.key,
            title: e.value['title'] as String,
            pages: e.value['pages'] as int,
            // Mongo keeps milliseconds.
            updatedAt: DateTime.fromMillisecondsSinceEpoch(
              DateTime.parse(
                e.value['updatedAt'] as String,
              ).millisecondsSinceEpoch,
              isUtc: true,
            ),
            uploadedAt: DateTime.now(),
            size: boards[e.key]!.length,
            assets: [
              for (final a in e.value['assets'] as List)
                CloudAsset.fromJson(a as Map<String, dynamic>),
            ],
          ),
      ],
    );
  }

  @override
  Future<List<String>> missing(List<String> shas) async => [
    for (final s in shas)
      if (!assets.containsKey(s)) s,
  ];

  @override
  Future<void> putAsset(String sha, Uint8List bytes) async {
    _net();
    uploads.add('asset:$sha');
    assets[sha] = bytes;
  }

  @override
  Future<Uint8List> getAsset(String sha) async => assets[sha]!;

  @override
  Future<void> putBoard(
    String id,
    Map<String, dynamic> meta,
    Uint8List gz,
  ) async {
    _net();
    if (!plus) throw const ApiException(403, 'plus_required', 'Plus');
    for (final a in meta['assets'] as List) {
      if (!assets.containsKey((a as Map)['sha'])) {
        throw const ApiException(409, 'missing_assets', 'missing');
      }
    }
    uploads.add('board:$id');
    boards[id] = gz;
    metas[id] = meta;
  }

  @override
  Future<Uint8List> getBoard(String id) async => boards[id]!;

  @override
  Future<void> deleteBoard(String id) async {
    _net();
    deletes.add(id);
    boards.remove(id);
    metas.remove(id);
  }
}

ProjectModel board(
  String title, {
  List<ImageObject> images = const [],
  PdfPageAttachment? pdf,
}) {
  final p = ProjectModel.createEmpty(title: title);
  return p.copyWith(
    updatedAt: DateTime.now().toUtc(),
    pages: [
      PageModel(id: p.pages.first.id, pageNumber: 1, images: images, pdf: pdf),
    ],
  );
}

void main() {
  late Directory root;
  late MemoryStorage storage;
  late FakeServer server;
  late BackupService backup;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('cm_assets');
    AssetStore.rootForTesting = root.path;
    storage = MemoryStorage();
    server = FakeServer();
    backup = BackupService(server, storage);
  });
  tearDown(() {
    AssetStore.rootForTesting = null;
    root.deleteSync(recursive: true);
  });

  void writeAsset(String rel, String content) {
    final f = File('${root.path}/$rel')..parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  }

  test(
    'uploads new and changed boards only; a picture is stored once',
    () async {
      writeAsset('img_1/image.jpg', 'photo');
      const img = ImageObject(
        id: 'i',
        path: 'img_1/image.jpg',
        rect: Rect.fromLTWH(0, 0, 10, 10),
      );
      final a = board('Algebra', images: [img]);
      final b = board('Geometry', images: [img.copyWith(id: 'j')]); // same file
      storage.boards[a.id] = a;
      storage.boards[b.id] = b;

      final r1 = await backup.backupAll();
      expect(r1.uploaded, 2);
      expect(server.uploads.where((u) => u.startsWith('asset:')), hasLength(1));
      expect(
        jsonDecode(utf8.decode(gzip.decode(server.boards[a.id]!)))['title'],
        'Algebra',
      );

      // Nothing changed: nothing uploaded (despite millisecond rounding).
      server.uploads.clear();
      expect((await backup.backupAll()).uploaded, 0);
      expect(server.uploads, isEmpty);

      // Edit one board: only it goes up again.
      storage.boards[a.id] = a.copyWith(
        title: 'Algebra 2',
        updatedAt: DateTime.now().toUtc().add(const Duration(seconds: 1)),
      );
      expect((await backup.backupAll()).uploaded, 1);
      expect(server.uploads, ['board:${a.id}']);
    },
  );

  test('without Plus nothing is uploaded', () async {
    server.plus = false;
    storage.boards['x'] = board('x');
    final r = await backup.backupAll();
    expect(r.error, isNotNull);
    expect(server.uploads, isEmpty);
  });

  test(
    'a board deleted while offline is removed from the backup later',
    () async {
      final a = board('Gone');
      storage.boards[a.id] = a;
      await backup.backupAll();
      storage.boards.remove(a.id);

      server.offline = true;
      await backup.boardDeleted(a.id);
      expect(server.metas, contains(a.id));

      server.offline = false;
      final r = await backup.backupAll();
      expect(r.deleted, 1);
      expect(server.metas, isNot(contains(a.id)));
    },
  );

  test('restoring brings back the board and its pictures and PDFs', () async {
    writeAsset('img_1/image.jpg', 'photo');
    writeAsset('pdf_1/source.pdf', '%PDF');
    const img = ImageObject(
      id: 'i',
      path: 'img_1/image.jpg',
      rect: Rect.fromLTWH(0, 0, 10, 10),
    );
    const pdf = PdfPageAttachment(
      docId: 'pdf_1',
      pageIndex: 0,
      pageCount: 1,
      sourceName: 'w.pdf',
      imagePath: 'pdf_1/p0.png',
      wordsPath: null,
      aspectRatio: 0.7,
      pdfPath: 'pdf_1/source.pdf',
    );
    final a = board('Worksheet', images: [img], pdf: pdf);
    storage.boards[a.id] = a;
    await backup.backupAll();

    // A new device: no boards, no files.
    root.deleteSync(recursive: true);
    root.createSync();
    final fresh = MemoryStorage();
    final restored = BackupService(server, fresh);
    final cloud = (await server.status()).boards.single;
    await restored.restore(cloud);

    expect(fresh.boards[a.id]!.title, 'Worksheet');
    expect(fresh.boards[a.id]!.pages.single.images.single.path, img.path);
    expect(File('${root.path}/img_1/image.jpg').readAsStringSync(), 'photo');
    expect(File('${root.path}/pdf_1/source.pdf').readAsStringSync(), '%PDF');
  });

  test('asset paths from the server cannot escape the asset folder', () {
    expect(BackupService.safeRelativePath('img_1/image.jpg'), isTrue);
    expect(BackupService.safeRelativePath('../etc/passwd'), isFalse);
    expect(BackupService.safeRelativePath('/abs/path'), isFalse);
    expect(BackupService.safeRelativePath('a//b'), isFalse);
  });
}
