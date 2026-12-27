import '../models/diary.dart';
import '../models/media.dart';
import '../models/note.dart';
import '../models/schedule.dart';
import '../models/todo.dart';

/// 仓库接口（domain 层，纯 Dart）。
/// 实现在 data/repositories/；features 只允许 import 本文件与 di/providers。

/// 自动保存控制器使用的最小编辑接口（日记 / 备忘共用）
abstract interface class EditorRepository {
  Future<int> save({
    required int? id,
    required String title,
    required String content,
    required int? extra, // diary: moodId / note: notebookId 变更另走专用方法
    int? dateDay, // diary 专用：创建时指定日期（补记），更新时非空则移动日期；note 忽略
  });

  Future<void> saveDraft({
    required MediaOwner ownerType,
    required int ownerId,
    required String payload,
  });

  Future<void> clearDraft({
    required MediaOwner ownerType,
    required int ownerId,
  });

  Future<Draft?> findDraft({
    required MediaOwner ownerType,
    required int ownerId,
  });
}

abstract interface class DiaryRepository implements EditorRepository {
  Stream<List<Diary>> watchByDate(int dateDay);
  Stream<List<Diary>> watchAll();
  Stream<List<Diary>> watchByMonth(int yearMonth); // yyyymm

  /// 按日记本过滤（notebookId null = 全部，-1 = 未归本）
  Stream<List<Diary>> watchByMonthIn(
    int yearMonth,
    int? notebookId,
  );
  Stream<List<Diary>> watchByDateIn(int dateDay, int? notebookId);
  Future<Diary?> getById(int id);
  Future<void> setMood({required int diaryId, required int? moodId});
  /// 首页可点按取消，桌面重复投递同一心情时保持选中。
  Future<void> checkInMood({required int dateDay, required int moodId, required bool toggle});
  Future<void> setTags({required int diaryId, required List<String> tags});
  Future<void> setNotebook({required int diaryId, required int? notebookId});
  Future<void> setFavorite({required int diaryId, required bool favorite}); // v9 收藏星标
  Future<void> delete(int id); // 软删除 → 回收站（30 天后启动时自动清理）
  Future<void> restoreDiary(int id); // 从回收站恢复
  Future<void> purgeDiary(int id); // 彻底删除（回收站用，媒体文件由调用方清理）
  Stream<List<Diary>> watchDeleted(); // 回收站列表
  Future<List<int>> deletedBefore(DateTime cutoff); // 过期待清理的 id
  Future<List<Diary>> search(String query); // FTS5，<3 字回退 LIKE
  Stream<List<Mood>> watchMoods();
  Future<int> addMood(String name, double hue);
  Future<void> deleteMood(int id); // 仅自定义心情（isPreset=false），引用先置空
  Future<List<(Diary, Mood?)>> watchWithMoodRange(int fromDay, int toDay);

  // ---- 日记本（v4.3 自建分类）----
  Stream<List<(DiaryNotebook, int)>> watchDiaryNotebooks(); // 含篇数
  Future<int> saveDiaryNotebook({
    required int? id,
    required String name,
    required int colorIndex,
  });
  Future<void> deleteDiaryNotebook(int id); // 里面的日记保留（未归本）
}

abstract interface class NoteRepository implements EditorRepository {
  Stream<List<Notebook>> watchNotebooks();
  Stream<int> watchNoteCount(int notebookId);
  Future<void> saveNotebook({required int? id, required String name, required int colorIndex});
  Future<void> deleteNotebook(int id);
  Stream<List<Note>> watchNotes(int notebookId);
  Stream<List<Note>> watchPinned();
  Future<Note?> getNoteById(int id);
  Future<int> saveNote({
    required int? id,
    required int notebookId,
    required String title,
    required String content,
    required List<String> tags,
    required bool pinned,
  });
  Future<void> setPinned({required int noteId, required bool pinned});
  Future<void> setTags({required int noteId, required List<String> tags});
  Future<void> deleteNote(int id); // 软删除 → 回收站（30 天后启动时自动清理）
  Future<void> restoreNote(int id); // 从回收站恢复（原笔记本已删则归到第一个本）
  Future<void> purgeNote(int id); // 彻底删除（回收站用，清单子项一并清）
  Stream<List<Note>> watchDeletedNotes(); // 回收站列表
  Future<List<int>> deletedNotesBefore(DateTime cutoff); // 过期待清理的 id
  Future<List<Note>> searchNotes(String query);
  Stream<List<TodoItem>> watchTodos(int noteId);
  Future<void> addTodo({required int noteId, required String text});
  Future<void> toggleTodo({required int todoId, required bool done});
  Future<void> deleteTodo(int todoId);
}

/// 独立待办（v5.0：待办 tab + 桌面小组件数据源）
abstract interface class TodoRepository {
  Stream<List<Todo>> watchAll(); // 未完成在前，按 sortOrder/createdAt
  Future<int> add({
    required String title,
    int? dueDay,
    int? remindBefore,
    String? repeat, // daily/weekly/monthly（null=不重复）
    bool done = false, // 撤销滑动删除时按原状态恢复
  });
  Future<void> update({
    required int id,
    required String title,
    int? dueDay,
    int? remindBefore,
    String? repeat,
  });
  Future<void> toggle({required int id, required bool done});
  Future<int> clearDone(); // 清空全部已完成，返回删除条数
  Future<void> delete(int id);
}

abstract interface class ScheduleRepository {
  Stream<List<ScheduleInstance>> watchDay(int dateDay);
  Stream<List<ScheduleInstance>> watchRange(int fromDay, int toDay);
  Future<ScheduleInstance?> getInstance(int id);
  Future<int> saveInstance({
    required int? id,
    required int? templateId,
    required int dateDay,
    required int startMinutes,
    required int durationMinutes,
    required String title,
    required String description,
    required int colorIndex,
    required bool detachOnEdit,
    required int? remindMinutesBefore,
  });
  Future<void> setStatus({required int id, required BlockStatus status});
  Future<void> deleteInstance(int id);
  Future<void> skipTemplateOccurrence({
    required ScheduleTemplate template,
    required int dateDay,
  });
  Stream<List<ScheduleTemplate>> watchTemplates();
  Future<ScheduleTemplate?> getTemplate(int id);
  Future<int> saveTemplate(ScheduleTemplate t, {required bool isNew});
  Future<void> deleteTemplate(int id);
  Future<void> regenerate({DateTime? now});
  Future<void> markNotified(int instanceId);

  /// 今天是否已生成过（App 启动 / 页面打开时判断，避免重复全量扫）
  bool get needsRegenerate;
}

abstract interface class MediaRepository {
  Stream<List<MediaItem>> watchFor(MediaOwner owner, int ownerId);
  Future<List<MediaItem>> listFor(MediaOwner owner, int ownerId);
  Future<int> attach(MediaItem item);
  Future<void> remove(int mediaId);
  Future<MediaItem?> get(int mediaId);

  /// 把外部文件拷入私有目录，返回目标路径
  Future<String> copyInto(String sourcePath, MediaOwner owner, int ownerId);

  /// 解析实况照片（双文件/单文件归一），非实况返回 null
  Future<LivePhoto?> resolveLivePhoto(String imagePath);
}

abstract interface class BackupRepository {
  Future<String> exportAllJson();
  Future<String> databasePath();
  Future<void> walCheckpoint();
}

abstract interface class SettingsRepository {
  Future<String?> get(String key);
  Future<void> set(String key, String value);
  Stream<String?> watch(String key);
}
