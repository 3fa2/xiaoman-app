import 'dart:typed_data';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:xiaoman/data/db/database.dart';
import 'package:xiaoman/data/repositories/diary_repository.dart';
import 'package:xiaoman/data/repositories/note_repository.dart';
import 'package:xiaoman/data/repositories/settings_repository.dart';
import 'package:xiaoman/data/services/auto_backup_service.dart';
import 'package:xiaoman/data/services/backup_service.dart';
import 'package:xiaoman/domain/models/media.dart';

class _Documents extends PathProviderPlatform {
  _Documents(this.directory);
  final Directory directory;

  @override
  Future<String> getApplicationDocumentsPath() async => directory.path;
}

void main() {
  late AppDatabase db;
  late Directory docs;
  late DiaryRepositoryImpl diaries;
  late BackupServiceImpl backup;
  late PathProviderPlatform original;

  setUp(() async {
    docs = await Directory.systemTemp.createTemp('xiaoman-test-');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(docs);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    diaries = DiaryRepositoryImpl(db);
    backup = BackupServiceImpl(db);
  });

  tearDown(() async {
    PathProviderPlatform.instance = original;
    await db.close();
    await docs.delete(recursive: true);
  });

  Future<void> checkIn(
          {int day = 20261227, int mood = 1, bool toggle = true}) =>
      diaries.checkInMood(dateDay: day, moodId: mood, toggle: toggle);

  Future<void> addPhoto(int id, String path) async {
    await db.into(db.mediaItems).insert(MediaItemsCompanion.insert(
          ownerType: MediaOwner.diary.index,
          ownerId: id,
          kind: MediaKind.image.index,
          coverPath: Value(path),
          sortOrder: 0,
          createdAt: DateTime.now(),
        ));
  }

  test('同一分钟两份快照可独立恢复，连续创建后保留最近七份', () async {
    final auto = AutoBackupService(db, SettingsRepositoryImpl(db));
    final id =
        await diaries.save(id: null, title: '', content: 'A', extra: null);
    final a = await auto.runNow();
    await diaries.save(id: id, title: '', content: 'B', extra: null);
    final b = await auto.runNow();
    expect(a, isNot(b));
    await auto.restoreFrom(a);
    expect((await diaries.getById(id))!.content, 'A');
    await auto.restoreFrom(b);
    expect((await diaries.getById(id))!.content, 'B');
    final more = await Future.wait(List.generate(8, (_) => auto.runNow()));
    expect(more.toSet(), hasLength(8));
    expect(await auto.listBackups(), hasLength(AutoBackupService.keep));
  });

  test('ZIP 恢复不会覆盖同路径的其他照片，旧快照仍可读取', () async {
    final id =
        await diaries.save(id: null, title: '相册', content: '', extra: null);
    final photo = File(p.join(docs.path, 'media', 'diary', '$id', 'test.jpg'));
    await photo.create(recursive: true);
    await photo.writeAsBytes([1, 2, 3]);
    await addPhoto(id, photo.path);
    final zip = File(await backup.exportFullBackup());
    await photo.writeAsBytes([4, 5, 6]);
    final snapshot = await backup.exportAllJsonString();
    final result =
        await backup.importFullBackupFromBytes(await zip.readAsBytes());
    expect(result.media, 1);
    final restored = await db.select(db.mediaItems).getSingle();
    expect(await File(restored.coverPath!).readAsBytes(), [1, 2, 3]);
    await backup.importFromJsonString(snapshot);
    final original = await db.select(db.mediaItems).getSingle();
    expect(await File(original.coverPath!).readAsBytes(), [4, 5, 6]);
  });

  test('ZIP 中的无效 JSON 在写入任何媒体前被拒绝', () async {
    final archive = Archive()
      ..addFile(ArchiveFile.string('media/diary/test.jpg', 'test'))
      ..addFile(ArchiveFile.string('backup.json', '{}'));
    final bytes = Uint8List.fromList(ZipEncoder().encode(archive)!);
    await expectLater(
        backup.importFullBackupFromBytes(bytes), throwsFormatException);
    expect(await docs.list().toList(), isEmpty);
  });

  test('并发桌面打卡幂等，切换后取消只清掉当日占位', () async {
    await checkIn(day: 20261226);
    await Future.wait([checkIn(toggle: false), checkIn(toggle: false)]);
    await checkIn(mood: 2);
    final json = await backup.exportAllJsonString();
    await backup.importFromJsonString(json);
    expect(await db.select(db.diaries).get(), hasLength(2));
    await checkIn(mood: 2);
    expect((await db.select(db.diaries).getSingle()).dateDay, 20261226);
  });

  test('撤销打卡保留正文、附件、草稿、标签、收藏、归本和手动记录', () async {
    for (var i = 0; i < 7; i++) {
      final day = 20261201 + i;
      if (i == 6) {
        await diaries.save(
            id: null, title: '', content: '', extra: 1, dateDay: day);
      } else {
        await checkIn(day: day);
      }
      final id = (await diaries.watchByDate(day).first).single.id;
      switch (i) {
        case 0:
          await diaries.save(id: id, title: '', content: '正文', extra: 1);
        case 1:
          await addPhoto(id, 'photo.jpg');
        case 2:
          await diaries.saveDraft(
              ownerType: MediaOwner.diary, ownerId: id, payload: 'draft');
        case 3:
          await diaries.setTags(diaryId: id, tags: ['标签']);
        case 4:
          await diaries.setFavorite(diaryId: id, favorite: true);
        case 5:
          await diaries.setNotebook(diaryId: id, notebookId: 3);
      }
      await checkIn(day: day);
      final saved = await diaries.getById(id);
      expect(saved, isNotNull, reason: 'day=$day');
      expect(saved!.moodId, isNull);
      expect(saved.deletedAt, isNull);
    }
    expect(await db.select(db.diaries).get(), hasLength(7));
  });

  test('日记和备忘中文子串、独立词同时命中，通配符按字面搜', () async {
    final notes = NoteRepositoryImpl(db);
    for (final text in ['今天去西湖边散步', '西湖边', '100%_完成']) {
      await diaries.save(id: null, title: '', content: text, extra: null);
      await notes.saveNote(
          id: null,
          notebookId: 1,
          title: '',
          content: text,
          tags: [],
          pinned: false);
    }
    for (final (query, count) in [('西湖边', 2), ('%', 1), ('_', 1)]) {
      expect(await diaries.search(query), hasLength(count));
      expect(await notes.searchNotes(query), hasLength(count));
    }
  });

  test('v9 文件升级后保留旧收藏、正文、搜索和原有心情', () async {
    final file = File(p.join(docs.path, 'legacy.db'));
    await db.close();
    db = AppDatabase.forTesting(NativeDatabase(file));
    final old = DiaryRepositoryImpl(db);
    final id =
        await old.save(id: null, title: '历史', content: 'legacy', extra: 1);
    await old.setFavorite(diaryId: id, favorite: true);
    await db.customStatement('ALTER TABLE diaries DROP COLUMN mood_checkin');
    await db.customStatement('PRAGMA user_version = 9');
    await db.close();
    db = AppDatabase.forTesting(NativeDatabase(file));
    final saved = (await db.searchDiaries('legacy')).single;
    expect(saved.id, id);
    expect(saved.favorite, isTrue);
    expect(saved.moodId, 1);
    expect(saved.moodCheckin, isFalse);
  });
}
