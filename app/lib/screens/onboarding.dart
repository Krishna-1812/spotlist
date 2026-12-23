import 'package:flutter/material.dart';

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

class _OnboardingScreenState extends State<OnboardingScreen> {
  var _pages = PageController();
  int page = 0;
  bool _auth = false; // showing the sign-in page
  bool _authSignIn = false; // opened from "Sign in" rather than "Get started"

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
    setState(() {
      _auth = true;
      _authSignIn = signIn;
    });
  }

  /// Back to the welcome page they left, not to the first one under the last one's button.
  void _closeAuth() {
    final old = _pages;
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    setState(() {
      _pages = PageController(initialPage: page);
      _auth = false;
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
      if (!popped && _auth) _closeAuth();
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
                _closeAuth();
              },
            )
          : KeyedSubtree(key: const ValueKey('intro'), child: _intro(context)),
    ),
  );

  /// One welcome page: its picture, scaled to the room left once the words have theirs, then the words.
  Widget _introPage(BuildContext context, int i) {
    final (title, body) = _introPages[i];
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
      child: LayoutBuilder(
        builder: (context, box) {
          final scale = MediaQuery.textScalerOf(context);
          // two lines of title on every page, so the picture stays put as you swipe
          final titleRoom = scale.scale(36) * 1.08 * 2;
          final words = titleRoom + scale.scale(16) * 1.5 * 4 + 60;
          final h = (box.maxHeight - words).clamp(
            130.0,
            WelcomeScene.size.height + 20,
          );
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: box.maxWidth,
                    height: h,
                    child: FittedBox(child: WelcomeScene(index: i)),
                  ),
                  const SizedBox(height: 30),
                  Container(
                    constraints: BoxConstraints(minHeight: titleRoom),
                    alignment: Alignment.bottomCenter,
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: display(36, weight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    body,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 16,
                      color: Theme.of(context).hintColor,
                      height: 1.5,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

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
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: WholeWords(
                            child: Text(
                              'Spotlist',
                              style: display(23, weight: FontWeight.w800),
                            ),
                          ),
                        ),
                      ),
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
                      for (var i = 0; i < _introPages.length; i++)
                        _introPage(context, i),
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
