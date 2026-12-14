import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../haptics.dart';
import '../theme.dart';
import '../ui.dart';
import 'auth.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _pages = PageController();
  int page = 0;
  bool _auth = false; // showing the sign-in page
  bool _authSignIn = false; // opened from "Sign in" rather than "Get started"

  static const _introPages = [
    (
      '📍',
      [
        ('📸', 'attraction'),
        ('🎵', 'bar'),
        ('▶️', 'restaurant'),
        ('🗺️', 'nature'),
      ],
      'Save spots from anywhere',
      'Share a reel, a TikTok, a YouTube video or a Google Maps link to Spotlist. That is the whole trick.',
    ),
    (
      '🗺️',
      [('🍜', 'restaurant'), ('☕', 'cafe'), ('🍸', 'bar'), ('🌿', 'nature')],
      'Every place, on one map',
      'We read the post, find every place it mentions and pin it. Even when it hides in the comments.',
    ),
    (
      '👯',
      [
        ('✈️', 'attraction'),
        ('🏖️', 'accommodation'),
        ('🎉', 'event'),
        ('❤️', 'shopping'),
      ],
      'Plan it with friends',
      'Make lists for trips, cravings and date nights. Share them with a code and build them together.',
    ),
  ];

  void _openAuth({required bool signIn}) {
    Haptics.select();
    setState(() {
      _auth = true;
      _authSignIn = signIn;
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_auth,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && _auth) setState(() => _auth = false);
    },
    child: AnimatedSwitcher(
      duration: const Duration(milliseconds: 420),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (w, a) => FadeTransition(
        opacity: a,
        child: ScaleTransition(
          scale: Tween(begin: 0.97, end: 1.0).animate(a),
          child: w,
        ),
      ),
      child: _auth
          ? AuthView(
              key: ValueKey('auth$_authSignIn'),
              signIn: _authSignIn,
              onBack: () {
                Haptics.select();
                setState(() => _auth = false);
              },
            )
          : KeyedSubtree(key: const ValueKey('intro'), child: _intro(context)),
    ),
  );

  Widget _intro(BuildContext context) {
    final theme = Theme.of(context);
    final last = page == _introPages.length - 1;
    return Scaffold(
      body: Stack(
        children: [
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
                  child: Row(
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: brand,
                          borderRadius: BorderRadius.circular(11),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.14),
                              blurRadius: 10,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.location_on_rounded,
                          color: Colors.white,
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Spotlist',
                        style: display(23, weight: FontWeight.w800),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () => _openAuth(signIn: true),
                        child: const Text(
                          'Sign in',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: PageView(
                    controller: _pages,
                    onPageChanged: (i) {
                      Haptics.select();
                      setState(() => page = i);
                    },
                    children: [
                      for (final (center, orbit, title, body) in _introPages)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _Floaters(center: center, orbit: orbit),
                              const SizedBox(height: 34),
                              Text(
                                title,
                                textAlign: TextAlign.center,
                                style: display(36, weight: FontWeight.w800),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                body,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 16,
                                  color: theme.hintColor,
                                  height: 1.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
                  child: Row(
                    children: [
                      for (var i = 0; i < _introPages.length; i++)
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 300),
                          curve: Curves.easeOutCubic,
                          margin: const EdgeInsets.only(right: 6),
                          width: i == page ? 26 : 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: i == page
                                ? brand
                                : theme.colorScheme.onSurface.withValues(
                                    alpha: 0.15,
                                  ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      const Spacer(),
                      MainButton(
                        expand: false,
                        label: last ? 'Get started' : 'Next',
                        icon: Icons.arrow_forward_rounded,
                        onTap: last
                            ? () => _openAuth(signIn: false)
                            : () => _pages.nextPage(
                                duration: const Duration(milliseconds: 400),
                                curve: Curves.easeOutCubic,
                              ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A big flat mint disc with emoji tiles floating around it, each bobbing on its own rhythm.
class _Floaters extends StatefulWidget {
  final String center;
  final List<(String, String)> orbit;
  const _Floaters({required this.center, required this.orbit});
  @override
  State<_Floaters> createState() => _FloatersState();
}

class _FloatersState extends State<_Floaters>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 4),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const spots = [
      Offset(-0.78, -0.62),
      Offset(0.80, -0.48),
      Offset(-0.70, 0.66),
      Offset(0.74, 0.70),
    ];
    const sizes = [62.0, 56.0, 54.0, 64.0];
    const tilts = [-0.14, 0.12, 0.10, -0.08];
    return SizedBox(
      width: 280,
      height: 250,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) {
          final t = _c.value * 2 * math.pi;
          return Stack(
            alignment: Alignment.center,
            children: [
              Transform.scale(
                scale: 1 + 0.03 * math.sin(t),
                child: Container(
                  width: 150,
                  height: 150,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: brand,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.14),
                        blurRadius: 44,
                        offset: const Offset(0, 16),
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    widget.center,
                    style: const TextStyle(fontSize: 70),
                  ),
                ),
              ),
              for (var i = 0; i < widget.orbit.length && i < spots.length; i++)
                Align(
                  alignment: Alignment(spots[i].dx, spots[i].dy),
                  child: Transform.translate(
                    offset: Offset(0, 7 * math.sin(t + i * 1.7)),
                    child: Transform.rotate(
                      angle: tilts[i] + 0.04 * math.sin(t + i),
                      child: Container(
                        width: sizes[i],
                        height: sizes[i],
                        decoration: BoxDecoration(
                          color: Theme.of(context).colorScheme.surface,
                          borderRadius: BorderRadius.circular(sizes[i] * 0.32),
                          border: Border.all(
                            color: typeColor(
                              widget.orbit[i].$2,
                            ).withValues(alpha: 0.35),
                            width: 2,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.14),
                              blurRadius: 18,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          widget.orbit[i].$1,
                          style: TextStyle(fontSize: sizes[i] * 0.48),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
