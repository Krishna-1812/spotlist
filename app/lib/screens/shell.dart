import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../haptics.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'add_link.dart';
import 'collections.dart';
import 'friends.dart';
import 'home.dart';
import 'settings.dart';

/// The signed-in app: the map and three pages behind a flat bar, with Save in the middle as a stamp to stick
/// on. A page is built the first time it's opened and keeps its place while you're on another.
class AppShell extends StatefulWidget {
  const AppShell({super.key});
  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _tab = 0;
  final _opened = <int>{0};

  void _go(int i) {
    if (i == _tab) return;
    final s = context.read<AppState>();
    setState(() {
      _tab = i;
      _opened.add(i);
    });
    // catch the page up as it opens; it shows what it had meanwhile
    switch (i) {
      case 1:
        s.refreshCollections().catchError((_) {});
        s.refreshPolls().catchError((_) {});
      case 2:
        s.refreshFriends().catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    // Places to show on the map (a link just pinned, a city picked on You) bring the map forward.
    if (s.focusRequest != null) _tab = 0;
    const pages = [
      HomeScreen(),
      ListsScreen(),
      FriendsScreen(),
      SettingsScreen(),
    ];
    return PopScope(
      // back on another page goes to the map first, then leaves
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _go(0);
      },
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            for (final (i, page) in pages.indexed)
              Offstage(
                offstage: i != _tab,
                child: TickerMode(
                  enabled: i == _tab,
                  child: _opened.contains(i) ? page : const SizedBox.shrink(),
                ),
              ),
          ],
        ),
        bottomNavigationBar: _TabBar(
          index: _tab,
          onTap: _go,
          onSave: () => openAddLink(context),
        ),
      ),
    );
  }
}

class _TabBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  final VoidCallback onSave;
  const _TabBar({
    required this.index,
    required this.onTap,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = context.watch<AppState>();
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant, width: 0.8),
        ),
      ),
      padding: EdgeInsets.only(bottom: math.max(bottom - 10, 4)),
      child: SizedBox(
        height: 62,
        child: Row(
          children: [
            _TabItem(
              label: 'Map',
              icon: Icons.map_outlined,
              active: Icons.map_rounded,
              selected: index == 0,
              onTap: () => onTap(0),
            ),
            _TabItem(
              label: 'Lists',
              icon: Icons.bookmarks_outlined,
              active: Icons.bookmarks_rounded,
              selected: index == 1,
              onTap: () => onTap(1),
            ),
            _SaveStamp(onTap: onSave),
            _TabItem(
              label: 'Friends',
              icon: Icons.people_alt_outlined,
              active: Icons.people_alt_rounded,
              selected: index == 2,
              count: s.friendRequests,
              onTap: () => onTap(2),
            ),
            _TabItem(
              key: const ValueKey('open-settings'),
              label: 'You',
              initial: s.me?.displayName ?? '',
              selected: index == 3,
              dot: s.needsSecuring,
              onTap: () => onTap(3),
            ),
          ],
        ),
      ),
    );
  }
}

/// One tab: its icon on a tinted pill when it's the page you're on. [count] is new friend requests; [dot]
/// says your account has no way back in yet. The You tab shows your initial instead of an icon.
class _TabItem extends StatelessWidget {
  final String label;
  final IconData? icon, active;
  final String? initial;
  final bool selected, dot;
  final int count;
  final VoidCallback onTap;
  const _TabItem({
    super.key,
    required this.label,
    this.icon,
    this.active,
    this.initial,
    required this.selected,
    this.dot = false,
    this.count = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final on = dark ? brand : brandDeep;
    final off = theme.hintColor;
    final c = selected ? on : off;

    Widget glyph;
    if (initial != null) {
      final letter = initial!.trim().isEmpty
          ? '?'
          : initial!.trim()[0].toUpperCase();
      glyph = AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        width: 25,
        height: 25,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          // the white letter needs the deep green under it, day and night
          color: selected ? brandDeep : theme.colorScheme.surface,
          border: Border.all(color: c, width: 1.6),
        ),
        alignment: Alignment.center,
        child: Text(
          letter,
          style: TextStyle(
            fontSize: TextSize.small,
            height: 1,
            fontWeight: FontWeight.w800,
            color: selected ? Colors.white : off,
          ),
        ),
      );
    } else {
      glyph = Icon(selected ? active : icon, size: 24, color: c);
    }
    if (count > 0 || dot) {
      glyph = Stack(
        clipBehavior: Clip.none,
        children: [
          glyph,
          Positioned(
            top: count > 0 ? -5 : -1,
            right: count > 0 ? -9 : -2,
            child: count > 0
                ? Container(
                    constraints: const BoxConstraints(minWidth: 17),
                    height: 17,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: rose,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: theme.colorScheme.surface,
                        width: 1.6,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      count > 9 ? '9+' : '$count',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: TextSize.tiny,
                        height: 1,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  )
                : Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: attention,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: theme.colorScheme.surface,
                        width: 1.6,
                      ),
                    ),
                  ),
          ),
        ],
      );
    }

    final say = [
      label,
      if (count > 0) '$count ${count == 1 ? 'request' : 'requests'}',
      if (dot) 'add a way to sign back in',
    ].join(', ');
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: say,
        excludeSemantics: true,
        child: Pressable(
          onTap: onTap,
          scale: 0.9,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                width: selected ? 58 : 36,
                height: 31,
                decoration: BoxDecoration(
                  color: brand.withValues(
                    alpha: selected ? (dark ? 0.20 : 0.13) : 0,
                  ),
                  borderRadius: BorderRadius.circular(16),
                ),
                alignment: Alignment.center,
                child: glyph,
              ),
              const SizedBox(height: 3),
              // the bar's words grow only a little: the tab is named in full to screen readers, and the bar
              // must keep five tabs side by side
              Text(
                label,
                maxLines: 1,
                textScaler: MediaQuery.textScalerOf(
                  context,
                ).clamp(maxScaleFactor: 1.25),
                style: TextStyle(
                  fontSize: TextSize.tiny,
                  height: 1.2,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
                  color: c,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Save, in the middle of the bar: a stamp stuck on a little crooked, standing proud of the bar's edge.
class _SaveStamp extends StatelessWidget {
  final VoidCallback onTap;
  const _SaveStamp({required this.onTap});

  @override
  Widget build(BuildContext context) {
    const c = brandDeep; // carries a white plus, day and night
    return Expanded(
      child: Semantics(
        button: true,
        label: 'Save a spot',
        excludeSemantics: true,
        child: Pressable(
          onTap: onTap,
          feel: Haptics.tap,
          scale: 0.9,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: [
              Positioned(
                top: -12,
                child: Stamp(
                  size: 50,
                  color: c,
                  tilt: -5,
                  elevation: 3,
                  frame: Colors.white.withValues(alpha: 0.6),
                  child: const CustomPaint(
                    size: Size.square(20),
                    painter: _Plus(),
                  ),
                ),
              ),
              Positioned(
                top: 41,
                child: Text(
                  'Save',
                  textScaler: MediaQuery.textScalerOf(
                    context,
                  ).clamp(maxScaleFactor: 1.25),
                  style: TextStyle(
                    fontSize: TextSize.tiny,
                    height: 1.2,
                    fontWeight: FontWeight.w800,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A bold plus with round ends, drawn rather than taken from an icon font so it sits square on the stamp.
class _Plus extends CustomPainter {
  const _Plus();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white
      ..strokeWidth = 3.4
      ..strokeCap = StrokeCap.round;
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 1.7;
    canvas.drawLine(c.translate(-r, 0), c.translate(r, 0), p);
    canvas.drawLine(c.translate(0, -r), c.translate(0, r), p);
  }

  @override
  bool shouldRepaint(_Plus old) => false;
}
