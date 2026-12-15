import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import '../haptics.dart';
import '../theme.dart';
import '../ui.dart';
import 'auth.dart';
import 'welcome_scenes.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen>
    with SingleTickerProviderStateMixin {
  // A long run of pages, so the three scenes go round and round in either direction.
  static const _start = 3000;
  final _pages = PageController(initialPage: _start);
  int page = _start;
  bool _auth = false; // showing the sign-in page
  bool _authSignIn = false; // opened from "Sign in" rather than "Get started"

  /// How long each scene has before the next slides in; the bar under the words fills as it runs.
  late final _dwell =
      AnimationController(vsync: this, duration: const Duration(seconds: 4))
        ..addStatusListener((st) {
          if (st == AnimationStatus.completed && mounted && !_auth) {
            _pages.nextPage(
              duration: const Duration(milliseconds: 650),
              curve: Curves.easeInOutCubic,
            );
          }
        });

  int get _scene => page % _introPages.length;

  /// Scenes move on by themselves unless motion is turned down or a screen reader is reading them.
  bool get _cycles {
    final mq = MediaQuery.of(context);
    return !mq.disableAnimations && !mq.accessibleNavigation;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_cycles && !_auth && !_dwell.isAnimating) _dwell.forward(from: 0);
    if (!_cycles) _dwell.stop();
  }

  static const _introPages = [
    (
      'Save spots from anywhere',
      'Share a reel, a TikTok, a YouTube video or a Google Maps link to Spotlist. That is the whole trick.',
    ),
    (
      'Every place, on one map',
      'We read the post, find every place it mentions and pin it. Even when it hides in the comments.',
    ),
    (
      'Plan it with friends',
      'Make lists for trips, cravings and date nights. Share them with a code and build them together.',
    ),
  ];

  void _openAuth({required bool signIn}) {
    Haptics.select();
    _dwell.stop();
    setState(() {
      _auth = true;
      _authSignIn = signIn;
    });
  }

  void _closeAuth() {
    Haptics.select();
    setState(() => _auth = false);
    if (_cycles) _dwell.forward(from: 0);
  }

  bool _swiping = false;

  /// A swipe takes over from the timer; it picks up again once the page settles.
  bool _onScroll(ScrollNotification n) {
    if (n is UserScrollNotification) {
      _swiping = n.direction != ScrollDirection.idle;
      if (_swiping) {
        _dwell.stop();
      } else if (_cycles && !_auth) {
        _dwell.forward(from: 0);
      }
    }
    return false;
  }

  @override
  void dispose() {
    _dwell.dispose();
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    // the sign-in page steps back through its own stages (see AuthView), then here
    canPop: !_auth,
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
              onBack: _closeAuth,
            )
          : KeyedSubtree(key: const ValueKey('intro'), child: _intro(context)),
    ),
  );

  /// The welcome: one page whose three scenes take turns, each with its words. Swipe to move them along.
  Widget _intro(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 16, 0),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: brand,
                      borderRadius: BorderRadius.circular(11),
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
                    style: display(TextSize.heading, weight: FontWeight.w800),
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
              child: LayoutBuilder(
                builder: (context, box) {
                  // the picture gets what the words leave, measured at the text size the phone uses
                  final words = _wordsHeight(context, box.maxWidth - 56);
                  final h = (box.maxHeight - words).clamp(
                    110.0,
                    WelcomeScene.size.height,
                  );
                  return NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: PageView.builder(
                      controller: _pages,
                      onPageChanged: (i) {
                        // a swipe gets a tick; the timer moves on quietly
                        if (_swiping) {
                          Haptics.select();
                        }
                        setState(() => page = i);
                        if (_cycles && !_auth && !_swiping) {
                          _dwell.forward(from: 0);
                        }
                      },
                      itemBuilder: (context, i) =>
                          _scenePage(context, i % _introPages.length, h),
                    ),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 18),
              child: Column(
                children: [
                  _Progress(
                    count: _introPages.length,
                    at: _scene,
                    run: _dwell,
                    onTap: (i) => _pages.animateToPage(
                      page - _scene + i,
                      duration: const Duration(milliseconds: 500),
                      curve: Curves.easeInOutCubic,
                    ),
                  ),
                  const SizedBox(height: 18),
                  MainButton(
                    label: 'Get started',
                    icon: Icons.arrow_forward_rounded,
                    onTap: () => _openAuth(signIn: false),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// How tall the tallest scene's words are at this width and text size: two lines of title kept, and the body.
  double _wordsHeight(BuildContext context, double width) {
    final ts = MediaQuery.textScalerOf(context);
    double measure(String text, TextStyle style) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: style),
        textScaler: ts,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout(maxWidth: width);
      final h = tp.height;
      tp.dispose();
      return h;
    }

    var tallest = 0.0;
    for (final (title, body) in _introPages) {
      final t = math.max(
        measure(title, display(TextSize.hero, weight: FontWeight.w800)),
        ts.scale(TextSize.hero) * 1.08 * 2,
      );
      final b = measure(
        body,
        const TextStyle(
          fontFamily: bodyFont,
          fontSize: TextSize.body,
          height: 1.5,
        ),
      );
      tallest = math.max(tallest, 26 + t + 12 + b + 8);
    }
    return tallest;
  }

  /// One scene and its words. The words keep room for two lines, so the picture stays put as they change.
  Widget _scenePage(BuildContext context, int i, double pictureHeight) {
    final (title, body) = _introPages[i];
    // with very large text the words can outgrow the page: then the page scrolls rather than clipping
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: _sceneWords(context, i, title, body, pictureHeight),
        ),
      ),
    );
  }

  Widget _sceneWords(
    BuildContext context,
    int i,
    String title,
    String body,
    double pictureHeight,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 4, 28, 0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            height: pictureHeight,
            child: FittedBox(child: WelcomeScene(index: i)),
          ),
          const SizedBox(height: 26),
          Container(
            constraints: BoxConstraints(
              minHeight:
                  MediaQuery.textScalerOf(context).scale(TextSize.hero) *
                  1.08 *
                  2,
            ),
            alignment: Alignment.bottomCenter,
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: display(TextSize.hero, weight: FontWeight.w800),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            body,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: TextSize.body,
              color: Theme.of(context).hintColor,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

/// Where the welcome is: a short bar per scene. Scenes already seen are full, the one showing fills as its time
/// runs. Tap a bar to go to its scene.
class _Progress extends StatelessWidget {
  final int count, at;
  final Animation<double> run;
  final ValueChanged<int> onTap;
  const _Progress({
    required this.count,
    required this.at,
    required this.run,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final track = theme.colorScheme.onSurface.withValues(alpha: 0.12);
    return Semantics(
      label: 'Scene ${at + 1} of $count',
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onTap(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 3,
                  vertical: 10,
                ),
                child: SizedBox(
                  width: 34,
                  height: 5,
                  child: AnimatedBuilder(
                    animation: run,
                    builder: (context, _) {
                      final fill = i < at
                          ? 1.0
                          : i == at
                          ? (run.isAnimating || run.value > 0 ? run.value : 1.0)
                          : 0.0;
                      return ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: Stack(
                          children: [
                            Positioned.fill(child: ColoredBox(color: track)),
                            FractionallySizedBox(
                              widthFactor: fill,
                              heightFactor: 1,
                              child: const ColoredBox(color: brand),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
