import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:xiaoman/app/router.dart';
import 'package:xiaoman/data/db/database.dart';
import 'package:xiaoman/design/theme.dart';
import 'package:xiaoman/design/tokens.dart';
import 'package:xiaoman/di/providers.dart';
import 'package:xiaoman/features/diary/diary_stats_screen.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer scope;

  setUpAll(() => initializeDateFormatting('zh_CN'));
  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final gate = LockGate();
    await gate.load(null);
    scope = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      lockGateProvider.overrideWithValue(gate),
    ]);
  });
  tearDown(() async {
    scope.dispose();
    await db.close();
  });

  Future<void> showScreen(WidgetTester tester, {bool stats = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final theme = buildAppTheme(lightPalette, dark: false);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: stats
          ? MaterialApp(theme: theme, home: const DiaryStatsScreen())
          : MaterialApp.router(
              theme: theme, routerConfig: scope.read(routerProvider)),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> closeScreen(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  testWidgets('打卡与取消不移动日记卡，续写只更新一条记录', (tester) async {
    await showScreen(tester);
    final before = tester.getTopLeft(find.text('今日日记'));
    for (final mood in ['开心', '开心', '期待']) {
      await tester.tap(find.text(mood).first);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('今日日记')), before);
    }
    await tester.tap(find.text('写下这一刻'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '周末去西湖边散步');
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    final row = await db.select(db.diaries).getSingle();
    expect(row.moodId, 2);
    expect(row.content, '周末去西湖边散步');
    expect(row.moodCheckin, isFalse);
    expect(find.text('再写一篇'), findsOneWidget);
    await closeScreen(tester);
  });

  testWidgets('底部四个分支连续切换不重复挂载导航键', (tester) async {
    await showScreen(tester);
    for (final label in ['日记', '待办', '备忘', '首页', '日记']) {
      final tab = find.descendant(
          of: find.byType(NavigationBar), matching: find.text(label));
      await tester.tap(tab);
      // 空态图标有常驻循环动画，只等待导航过渡完成。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.takeException(), isNull);
    }
    expect(find.text('心情统计'), findsOneWidget);
    await closeScreen(tester);
  });

  testWidgets('窄屏首次打开热力图，今天位于右侧可视列', (tester) async {
    await scope.read(diaryRepoProvider).save(
          id: null,
          title: '',
          content: '今天',
          extra: null,
        );
    await showScreen(tester, stats: true);
    final scroll = find.byWidgetPredicate((w) =>
        w is SingleChildScrollView && w.scrollDirection == Axis.horizontal);
    final today = find.descendant(
      of: scroll,
      matching: find.byWidgetPredicate((w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).color == lightPalette.primary),
    );
    final bounds = tester.getRect(scroll);
    final center = tester.getCenter(today);
    expect(bounds.contains(center), isTrue);
    expect(center.dx, greaterThan(bounds.right - 16));
    await closeScreen(tester);
  });
}
