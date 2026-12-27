import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart' as zip;
import 'package:drift/drift.dart' show OrderingTerm, Value;
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../db/database.dart';

/// 备份导出/导入：JSON 全量 + WAL checkpoint（NotallyX 教训：不 checkpoint 备份可能是旧的）
class BackupServiceImpl {
  BackupServiceImpl(this._db);

  final AppDatabase _db;

  /// 全量结构化 JSON（不含媒体文件）。手动导出与自动备份共用。
  Future<String> exportAllJsonString() async {
    await _db.checkpoint();
    return _db.transaction(_readSnapshot);
  }

  Future<String> _readSnapshot() async {
    final data = <String, dynamic>{};

    data['schemaVersion'] = _db.schemaVersion;
    data['exportedAt'] = DateTime.now().toIso8601String();
    data['diaries'] =
        (await _db.select(_db.diaries).get()).map((r) => r.toJson()).toList();
    data['diaryNotebooks'] = (await _db.select(_db.diaryNotebooks).get())
        .map((r) => r.toJson())
        .toList();
    data['moods'] =
        (await _db.select(_db.moods).get()).map((r) => r.toJson()).toList();
    data['mediaItems'] = (await _db.select(_db.mediaItems).get())
        .map((r) => r.toJson())
        .toList();
    data['notebooks'] = (await _db.select(_db.notebooks).get())
        .map((r) => r.toJson())
        .toList();
    data['notes'] =
        (await _db.select(_db.notes).get()).map((r) => r.toJson()).toList();
    data['todoItems'] = (await _db.select(_db.todoItems).get())
        .map((r) => r.toJson())
        .toList();
    // v5.0 独立待办表（todos）此前漏导出：换机恢复后待办全丢（v5.0.4 修复）
    data['todos'] =
        (await _db.select(_db.todos).get()).map((r) => r.toJson()).toList();
    data['scheduleTemplates'] = (await _db.select(_db.scheduleTemplates).get())
        .map((r) => r.toJson())
        .toList();
    data['scheduleInstances'] = (await _db.select(_db.scheduleInstances).get())
        .map((r) => r.toJson())
        .toList();
    data['drafts'] =
        (await _db.select(_db.drafts).get()).map((r) => r.toJson()).toList();
    data['settings'] =
        (await _db.select(_db.settings).get()).map((r) => r.toJson()).toList();

    return const JsonEncoder.withIndent('  ').convert(data);
  }

  Future<String> exportAllJson() async {
    final content = await exportAllJsonString();
    final docs = await getApplicationDocumentsDirectory();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final file = File('${docs.path}/trinity-backup-$stamp.json');
    await file.writeAsString(content, flush: true);
    return file.path;
  }

  /// 全部日记导出为单个 Markdown（按月分节，含心情/标签，排除回收站）
  Future<String> exportMarkdown() async {
    final content = await buildMarkdownString();
    final docs = await getApplicationDocumentsDirectory();
    final n = DateTime.now();
    final stamp = '${n.year}'
        '${n.month.toString().padLeft(2, '0')}'
        '${n.day.toString().padLeft(2, '0')}';
    final file = File('${docs.path}/xiaoman-diaries-$stamp.md');
    await file.writeAsString(content, flush: true);
    return file.path;
  }

  /// Markdown 文本构建（纯可测）
  Future<String> buildMarkdownString() async {
    final rows = await (_db.select(_db.diaries)
          ..where((d) => d.deletedAt.isNull())
          ..orderBy([
            (d) => OrderingTerm.asc(d.dateDay),
            (d) => OrderingTerm.asc(d.createdAt),
          ]))
        .get();
    final moodRows = await _db.select(_db.moods).get();
    final moodNames = {for (final m in moodRows) m.id: m.name};

    String dayCn(int weekday) =>
        const ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][weekday - 1];

    final b = StringBuffer();
    b.writeln('# 小满 · 日记导出');
    b.writeln();
    final now = DateTime.now();
    b.writeln(
      '> 导出时间 ${now.year}-${now.month.toString().padLeft(2, '0')}'
      '-${now.day.toString().padLeft(2, '0')} · 共 ${rows.length} 篇',
    );
    b.writeln();

    int? lastMonth;
    for (final r in rows) {
      final month = r.dateDay ~/ 100;
      if (month != lastMonth) {
        lastMonth = month;
        b.writeln('## ${month ~/ 100} 年 ${month % 100} 月');
        b.writeln();
      }
      final d = DateTime(
        r.dateDay ~/ 10000, (r.dateDay ~/ 100) % 100, r.dateDay % 100,
      );
      final meta = <String>[
        '${d.month}月${d.day}日',
        dayCn(d.weekday),
        if (r.moodId != null && moodNames[r.moodId] != null)
          '心情：${moodNames[r.moodId!]}',
        if (r.tags.isNotEmpty) '标签：${r.tags}',
      ].join(' · ');
      b.writeln('### $meta');
      b.writeln();
      if (r.title.isNotEmpty) {
        b.writeln('**${r.title}**');
        b.writeln();
      }
      if (r.content.isNotEmpty) {
        b.writeln(r.content);
        b.writeln();
      }
      b.writeln('---');
      b.writeln();
    }
    return b.toString();
  }

  Future<void> shareBackup() async {
    final path = await exportAllJson();
    await Share.shareXFiles([XFile(path)], text: '小满备份');
  }

  Future<void> shareMarkdown() async {
    final path = await exportMarkdown();
    await Share.shareXFiles(
      [XFile(path, mimeType: 'text/markdown')],
      text: '小满日记导出（Markdown）',
    );
  }

  // ---- 完整备份 v5.8：JSON + 媒体文件 zip ----
  // 纯 JSON 备份不含媒体（CHANGELOG v5.3.0 起的已知限制），换机图片全丢。
  // zip 结构：backup.json + <docs 相对路径>（media/{owner}/{id}/{stamp}-{name}）。
  // 导入时按「当前 docs 路径」重写 media_items 行，跨机/同机都成立。

  /// 收集库内引用的全部媒体文件（去重、过滤已不存在的孤儿引用）
  Future<Set<String>> _collectMediaPaths() async {
    final rows = await _db.select(_db.mediaItems).get();
    final paths = <String>{};
    for (final r in rows) {
      for (final path in [r.coverPath, r.videoPath, r.thumbPath]) {
        if (path == null || path.isEmpty) continue;
        if (File(path).existsSync()) paths.add(path);
      }
    }
    return paths;
  }

  /// zip 内条目名：相对 docs 的 posix 路径（media/diary/42/173…-a.jpg）
  @visibleForTesting
  static String zipEntryNameFor(String filePath, String docsPath) {
    final rel = p.relative(filePath, from: docsPath).replaceAll('\\', '/');
    return rel;
  }

  /// 从（任意前缀的）媒体绝对路径提取 media/ 起始的尾段
  @visibleForTesting
  static String? mediaTailOf(String? path) {
    if (path == null || path.isEmpty) return null;
    final norm = path.replaceAll('\\', '/');
    final i = norm.indexOf('/media/');
    if (i == -1) return null;
    return norm.substring(i + 1); // media/...
  }

  /// 导出完整备份（JSON + 全部媒体）到指定 zip 路径，返回路径。
  /// level 0 = STORE 直存（archive 未导出 STORE 常量）：jpg/mp4 本身已压缩，
  /// deflate 白耗 CPU 且峰值内存更高。
  Future<String> exportFullBackupTo(String zipPath) async {
    await _db.checkpoint();
    final docs = await getApplicationDocumentsDirectory();
    final json = await exportAllJsonString();

    final encoder = zip.ZipFileEncoder();
    encoder.create(zipPath, level: 0);
    encoder.addArchiveFile(zip.ArchiveFile.string('backup.json', json));
    try {
      for (final path in await _collectMediaPaths()) {
        final entry = zipEntryNameFor(path, docs.path);
        await encoder.addFile(File(path), entry);
      }
    } finally {
      await encoder.close();
    }
    return zipPath;
  }

  /// 导出完整备份到 docs（默认命名），返回文件路径
  Future<String> exportFullBackup() async {
    final docs = await getApplicationDocumentsDirectory();
    final n = DateTime.now();
    final stamp = '${n.year}'
        '${n.month.toString().padLeft(2, '0')}'
        '${n.day.toString().padLeft(2, '0')}-${n.hour}'
        '${n.minute.toString().padLeft(2, '0')}-${n.microsecondsSinceEpoch}';
    return exportFullBackupTo('${docs.path}/xiaoman-full-$stamp.zip');
  }

  /// 分享已导出的完整备份 zip（配置了用户目录时先同步再分享，避免重复打包）
  Future<void> shareFullBackupAt(String path) async {
    await Share.shareXFiles(
      [XFile(path, mimeType: 'application/zip')],
      text: '小满完整备份（含媒体）',
    );
  }

  static const _channel = MethodChannel('trinity/backup');

  /// 读取一次，确认时看到的内容与最终写入的内容保持一致。
  Future<BackupPlan?> pickBackup({required bool full}) async {
    final uri = await _channel.invokeMethod<String>(
      full ? 'pickBackupFile' : 'pickJsonFile',
    );
    if (uri == null) return null;
    final bytes = await _channel.invokeMethod<Uint8List>('readFile', {'uri': uri});
    if (bytes == null) throw const FormatException('无法读取备份文件');
    return full ? prepareZip(bytes) : prepareJson(utf8.decode(bytes));
  }

  BackupPlan prepareZip(Uint8List bytes) {
    final archive = zip.ZipDecoder().decodeBytes(bytes, verify: true);
    final entry = archive.findFile('backup.json');
    if (entry == null || !entry.isFile) {
      throw const FormatException('完整备份中缺少 backup.json');
    }
    return BackupPlan._(
      utf8.decode(entry.content as List<int>), _db.schemaVersion, archive,
    );
  }

  BackupPlan prepareJson(String json) => BackupPlan._(json, _db.schemaVersion);

  Future<({int diaries, int notes, int schedules})> importFromJsonString(
    String json,
  ) async {
    final plan = prepareJson(json);
    await restore(plan);
    return (diaries: plan.diaries.length, notes: plan.notes.length,
        schedules: plan.scheduleInstances.length);
  }

  Future<({int diaries, int notes, int schedules, int media})>
      importFullBackupFromBytes(Uint8List bytes) async {
    final plan = prepareZip(bytes);
    final media = await restore(plan);
    return (diaries: plan.diaries.length, notes: plan.notes.length,
        schedules: plan.scheduleInstances.length, media: media);
  }

  /// 先验证所有表和行。媒体仅写入新文件，事务失败时只回收本次创建的文件。
  Future<int> restore(BackupPlan plan) async {
    final created = <File>[];
    var media = plan.mediaItems;
    final archive = plan.archive;
    var count = 0;
    try {
      if (archive != null) {
        final docs = await getApplicationDocumentsDirectory();
        final paths = <String, String>{};
        for (final entry in archive) {
          if (!entry.isFile || !entry.name.startsWith('media/')) continue;
          final parts = entry.name.split('/');
          if (parts.any((s) => s.isEmpty || s == '.' || s == '..' ||
              s.contains('\\') || s.contains(':'))) {
            throw const FormatException('备份中的媒体路径无效');
          }
          var target = File(p.joinAll([docs.path, ...parts]));
          final bytes = entry.content as List<int>;
          if (await target.exists() && !listEquals(await target.readAsBytes(), bytes)) {
            // 同名但内容不同的文件要保留，以便旧快照仍可恢复。
            final dir = await target.parent.createTemp('restored-');
            target = File(p.join(dir.path, parts.last));
          }
          if (!await target.exists()) {
            await target.parent.create(recursive: true);
            await target.create(exclusive: true);
            created.add(target);
            await target.writeAsBytes(bytes, flush: true);
          }
          paths[entry.name] = target.path;
        }
        count = paths.length;
        media = [
          for (final row in plan.mediaItems)
            row.copyWith(
              coverPath: Value(paths[mediaTailOf(row.coverPath)]),
              videoPath: Value(paths[mediaTailOf(row.videoPath)]),
              thumbPath: Value(paths[mediaTailOf(row.thumbPath)]),
            ),
        ];
      }
      await _db.checkpoint();
      await _db.transaction(() async {
        await _db.batch((batch) {
          for (final table in _db.allTables) {
            batch.deleteAll(table);
          }
          batch.insertAll(_db.moods, plan.moods);
          batch.insertAll(_db.diaryNotebooks, plan.diaryNotebooks);
          batch.insertAll(_db.diaries, plan.diaries);
          batch.insertAll(_db.mediaItems, media);
          batch.insertAll(_db.notebooks, plan.notebooks);
          batch.insertAll(_db.notes, plan.notes);
          batch.insertAll(_db.todoItems, plan.todoItems);
          batch.insertAll(_db.todos, plan.todos);
          batch.insertAll(_db.scheduleTemplates, plan.scheduleTemplates);
          batch.insertAll(_db.scheduleInstances, plan.scheduleInstances);
          batch.insertAll(_db.drafts, plan.drafts);
          batch.insertAll(_db.settings, plan.settings);
        });
        await _db.customStatement(
          "INSERT INTO diaries_fts(diaries_fts) VALUES('rebuild')",
        );
        await _db.customStatement(
          "INSERT INTO notes_fts(notes_fts) VALUES('rebuild')",
        );
        await _db.seedMoodsIfEmpty();
      });
      return count;
    } catch (_) {
      for (final file in created) {
        try {
          await file.delete();
        } on FileSystemException {
          // 不掩盖原始错误。
        }
      }
      rethrow;
    }
  }
}

/// 在清表或解压媒体之前完成版本、表结构和每行数据的校验。
class BackupPlan {
  final zip.Archive? archive;
  late final DateTime? exportedAt;
  late final List<DiariesRow> diaries;
  late final List<DiaryNotebookRow> diaryNotebooks;
  late final List<MoodsRow> moods;
  late final List<MediaItemRow> mediaItems;
  late final List<NotebookRow> notebooks;
  late final List<NoteRow> notes;
  late final List<TodoItemRow> todoItems;
  late final List<TodoRow> todos;
  late final List<ScheduleTemplateRow> scheduleTemplates;
  late final List<ScheduleInstanceRow> scheduleInstances;
  late final List<DraftRow> drafts;
  late final List<SettingRow> settings;

  BackupPlan._(String json, int currentVersion, [this.archive]) {
    final data = jsonDecode(json);
    if (data is! Map<String, dynamic> || data['schemaVersion'] is! int) {
      throw const FormatException('请选择小满导出的备份文件');
    }
    final version = data['schemaVersion'] as int;
    if (version < 1 || version > currentVersion) {
      throw FormatException('暂不支持此备份版本（$version），请检查小满版本');
    }
    final timestamp = data['exportedAt'];
    exportedAt = timestamp is String ? DateTime.tryParse(timestamp)?.toLocal() : null;

    List<T> rows<T>(String key, T Function(Map<String, dynamic>) parse,
        {bool optional = false}) {
      if (optional && !data.containsKey(key)) return [];
      final values = data[key];
      if (values is! List) throw FormatException('备份不完整，缺少有效的 $key 数据');
      final ids = <Object>{};
      final result = <T>[];
      for (final value in values) {
        if (value is! Map<String, dynamic>) {
          throw FormatException('备份中的 $key 数据格式不正确');
        }
        final id = value[key == 'settings' ? 'key' : 'id'];
        if (id == null || !ids.add(id)) {
          throw FormatException('备份中的 $key 记录缺少编号或重复');
        }
        try {
          result.add(parse(value));
        } on Object {
          throw FormatException('备份中的 $key 第 ${result.length + 1} 条记录无效');
        }
      }
      return result;
    }

    diaries = rows('diaries', (row) {
      if (version < 2) row['tags'] ??= '';
      if (version < 9) row['favorite'] ??= false;
      if (version < 10) row['moodCheckin'] ??= false;
      return DiariesRow.fromJson(row);
    });
    // v4 早期缺少日记本、草稿和设置，v5.0.0–5.0.3 曾漏导出独立待办。
    diaryNotebooks = rows('diaryNotebooks', DiaryNotebookRow.fromJson, optional: version <= 3);
    drafts = rows('drafts', DraftRow.fromJson, optional: version <= 3);
    settings = rows('settings', SettingRow.fromJson, optional: version <= 3);
    moods = rows('moods', MoodsRow.fromJson, optional: version < 4);
    mediaItems = rows('mediaItems', MediaItemRow.fromJson);
    notebooks = rows('notebooks', NotebookRow.fromJson);
    notes = rows('notes', NoteRow.fromJson);
    todoItems = rows('todoItems', TodoItemRow.fromJson);
    todos = rows('todos', TodoRow.fromJson, optional: version <= 6);
    scheduleTemplates = rows('scheduleTemplates', ScheduleTemplateRow.fromJson);
    scheduleInstances = rows('scheduleInstances', ScheduleInstanceRow.fromJson);
  }
}
