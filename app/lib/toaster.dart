import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import 'theme.dart';

enum ToastKind { plain, good, bad }

/// Short messages that drop in from the top of the screen. They live above every page, sheet and dialog, so an
/// error is never hidden behind the thing that caused it, and they always leave by themselves.
class Toasts {
  Toasts._();
  static final host = GlobalKey<ToastHostState>();

  /// [onGone] runs when the message leaves without its [action] being tapped (time ran out, or it was replaced).
  static void show(
    String message, {
    ToastKind kind = ToastKind.plain,
    String? action,
    VoidCallback? onAction,
    VoidCallback? onGone,
    Duration? stay,
  }) {
    final h = host.currentState;
    if (h == null) {
      onGone?.call();
      return;
    }
    h.show(
      _Toast(
        message,
        kind,
        action,
        onAction,
        onGone,
        stay ?? Duration(milliseconds: action == null ? 3400 : 6000),
      ),
    );
  }

  static void hide() => host.currentState?.hide();
}

class _Toast {
  final String message;
  final ToastKind kind;
  final String? action;
  final VoidCallback? onAction, onGone;
  final Duration stay;
  _Toast(
    this.message,
    this.kind,
    this.action,
    this.onAction,
    this.onGone,
    this.stay,
  );
}

/// Sits around the whole app (see main.dart) and draws the current message on top.
class ToastHost extends StatefulWidget {
  final Widget child;
  const ToastHost({super.key, required this.child});
  @override
  State<ToastHost> createState() => ToastHostState();
}

class ToastHostState extends State<ToastHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
    reverseDuration: const Duration(milliseconds: 200),
  );
  _Toast? _now;
  Timer? _timer;
  double _drag = 0;

  void show(_Toast t) {
    final before = _now;
    _timer?.cancel();
    setState(() {
      _now = t;
      _drag = 0;
    });
    before?.onGone?.call();
    _c.forward(from: 0);
    SemanticsService.sendAnnouncement(
      View.of(context),
      t.message,
      TextDirection.ltr,
    );
    // someone using a screen reader needs longer to reach the button
    final slow = MediaQuery.maybeOf(context)?.accessibleNavigation ?? false;
    _timer = Timer(slow && t.action != null ? t.stay * 3 : t.stay, hide);
  }

  Future<void> hide({bool acted = false}) async {
    final t = _now;
    if (t == null) return;
    _timer?.cancel();
    if (acted) {
      t.onAction?.call();
    } else {
      t.onGone?.call();
    }
    // the callback may have put up a new message
    if (_now != t) return;
    await _c.reverse();
    if (mounted && _now == t) setState(() => _now = null);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _now?.onGone?.call();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      widget.child,
      if (_now case final t?)
        Positioned(
          left: 14,
          right: 14,
          top: MediaQuery.paddingOf(context).top + 8,
          child: AnimatedBuilder(
            animation: _c,
            builder: (_, child) {
              final e = _c.status == AnimationStatus.reverse
                  ? Curves.easeIn.transform(_c.value)
                  : Curves.easeOutBack.transform(_c.value);
              return Opacity(
                opacity: _c.value.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, (e - 1) * 70 + _drag),
                  child: child,
                ),
              );
            },
            child: Center(
              child: GestureDetector(
                onVerticalDragUpdate: (d) => setState(
                  () => _drag = (_drag + d.delta.dy).clamp(-120.0, 12.0),
                ),
                onVerticalDragEnd: (d) {
                  if (_drag < -18 || (d.primaryVelocity ?? 0) < -200) {
                    hide();
                  } else {
                    setState(() => _drag = 0);
                  }
                },
                child: _card(context, t),
              ),
            ),
          ),
        ),
    ],
  );

  Widget _card(BuildContext context, _Toast t) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: Container(
        key: const ValueKey('toast'),
        constraints: const BoxConstraints(maxWidth: 520, minHeight: 50),
        padding: EdgeInsets.fromLTRB(16, 6, t.action == null ? 16 : 6, 6),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF2C2F38) : ink,
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.22),
              blurRadius: 22,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (t.kind != ToastKind.plain) ...[
              Icon(
                t.kind == ToastKind.good
                    ? Icons.check_circle_rounded
                    : Icons.error_rounded,
                size: 20,
                color: t.kind == ToastKind.good
                    ? const Color(0xFF5BE0B5)
                    : const Color(0xFFFF8F8A),
              ),
              const SizedBox(width: 10),
            ],
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  t.message,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 14.5,
                    height: 1.3,
                  ),
                ),
              ),
            ),
            if (t.action != null) ...[
              const SizedBox(width: 8),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF63E6BE),
                  minimumSize: const Size(48, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                onPressed: () => hide(acted: true),
                child: Text(t.action!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
