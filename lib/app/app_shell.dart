import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_flutter/phosphor_flutter.dart';

/// 四个分支共享同一个导航容器，由 StatefulShellRoute 保留各自的页面栈。
class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.shell});

  final StatefulNavigationShell shell;

  static const _tabs = <(String, IconData, IconData)>[
    ('首页', PhosphorIconsRegular.house, PhosphorIconsFill.house),
    ('日记', PhosphorIconsRegular.notebook, PhosphorIconsFill.notebook),
    ('待办', PhosphorIconsRegular.listChecks, PhosphorIconsFill.listChecks),
    ('备忘', PhosphorIconsRegular.sticker, PhosphorIconsFill.sticker),
  ];

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).colorScheme;
    final editingDiary = GoRouterState.of(context).uri.path.startsWith('/diary/edit');
    return Scaffold(
      body: shell,
      bottomNavigationBar: editingDiary ? null : NavigationBar(
        selectedIndex: shell.currentIndex,
        onDestinationSelected: (i) => shell.goBranch(
          i,
          initialLocation: i == shell.currentIndex,
        ),
        destinations: [
          for (var i = 0; i < _tabs.length; i++)
            NavigationDestination(
              icon: PhosphorIcon(_tabs[i].$2, size: 24, color: p.onSurfaceVariant),
              selectedIcon: PhosphorIcon(
                _tabs[i].$3,
                size: 24,
                color: p.primary,
                weight: 1.5,
              ),
              label: _tabs[i].$1,
            ),
        ],
      ),
    );
  }
}
