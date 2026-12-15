import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'account.dart';
import 'welcome_scenes.dart';

enum _Stage { choose, email, forgot, code }

/// The front door: a hand of saved-spot cards that flicks through itself, and a card that turns into
/// whichever way in someone picks: Google, an email and password, or "skip for now".
class AuthView extends StatefulWidget {
  final bool signIn; // opened from "Sign in" rather than "Get started"
  final VoidCallback? onBack; // back to the intro pages
  const AuthView({super.key, this.signIn = false, this.onBack});
  @override
  State<AuthView> createState() => _AuthViewState();
}

class _AuthViewState extends State<AuthView> {
  late bool creating = !widget.signIn;
  _Stage stage = _Stage.choose;
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _code = TextEditingController();
  final _newPassword = TextEditingController();
  final _nameFocus = FocusNode();
  bool busy = false;
  bool googleBusy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    for (final c in [_name, _email, _password, _code, _newPassword]) {
      onTextEdit(c, () {
        if (error != null) setState(() => error = null);
      });
    }
    context.read<AppState>().loadAuthOptions();
    // writing your name folds the headline away, so the passport stays in view above the keyboard
    _nameFocus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    for (final c in [_name, _email, _password, _code, _newPassword]) {
      c.dispose();
    }
    _nameFocus.dispose();
    super.dispose();
  }

  void _go(_Stage next) {
    Haptics.select();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      stage = next;
      error = null;
    });
  }

  void _fail(String message) {
    Haptics.warning();
    setState(() => error = message);
  }

  Future<void> _run(Future<void> Function() job) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await job();
    } on ApiException catch (e) {
      Haptics.error();
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  static final _emailShape = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]{2,}$');

  Future<void> _google() async {
    if (googleBusy || busy) return;
    final s = context.read<AppState>();
    setState(() {
      googleBusy = true;
      error = null;
    });
    try {
      final res = await s.continueWithGoogle();
      if (res != null) Haptics.celebrate();
    } on ApiException catch (e) {
      Haptics.error();
      if (mounted) {
        if (stage == _Stage.choose) {
          toast(context, e.message);
        } else {
          setState(() => error = e.message);
        }
      }
    } finally {
      if (mounted) setState(() => googleBusy = false);
    }
  }

  Future<void> _submitEmail() async {
    final s = context.read<AppState>();
    final email = _email.text.trim();
    final name = _name.text.trim();
    if (creating && name.isEmpty) return _fail('Tell us your name');
    if (!creating && email.isEmpty) return _fail('Type your email');
    if (creating && !_emailShape.hasMatch(email)) {
      return _fail("That email address doesn't look right");
    }
    if (_password.text.isEmpty) return _fail('Type your password');
    if (creating && _password.text.length < 8) {
      return _fail('Use at least 8 characters');
    }
    await _run(() async {
      if (creating) {
        await s.signUpWithEmail(name, email, _password.text);
      } else {
        await s.signIn(email, _password.text);
      }
      TextInput.finishAutofillContext();
      Haptics.celebrate();
    });
  }

  Future<void> _sendCode() async {
    final email = _email.text.trim();
    if (!_emailShape.hasMatch(email)) {
      return _fail("That email address doesn't look right");
    }
    await _run(() async {
      await context.read<AppState>().api.forgotPassword(email);
      Haptics.success();
      if (mounted) {
        setState(() => stage = _Stage.code);
        toast(context, 'If $email has an account, a code is on its way.');
      }
    });
  }

  Future<void> _reset() async {
    final code = _code.text.replaceAll(RegExp(r'\D'), '');
    if (code.length != 6) return _fail('Type the 6-digit code from the email');
    if (_newPassword.text.length < 8) return _fail('Use at least 8 characters');
    await _run(() async {
      await context.read<AppState>().resetPassword(
        _email.text.trim(),
        code,
        _newPassword.text,
      );
      TextInput.finishAutofillContext();
      Haptics.celebrate();
    });
  }

  /// One way back, a stage at a time, then out to the welcome page.
  void _back() {
    if (busy || googleBusy) return;
    switch (stage) {
      case _Stage.choose:
        widget.onBack?.call();
      case _Stage.email:
        _go(_Stage.choose);
      case _Stage.forgot:
        _go(_Stage.email);
      case _Stage.code:
        _go(_Stage.forgot);
    }
  }

  Future<void> _skip() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      _nameFocus.requestFocus();
      return _fail('Add your name to start');
    }
    await _run(() async {
      await context.read<AppState>().signUp(name, '');
      Haptics.celebrate();
    });
  }

  // ---------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // past the first choice the form is what matters: the headline folds away and the deck gets its room
    final calm = stage != _Stage.choose || _nameFocus.hasFocus;
    final passport = stage == _Stage.choose && creating;
    // with large text the page is taller than the screen: the deck then has a set height and the page scrolls
    final bigText =
        MediaQuery.textScalerOf(context).scale(TextSize.body) >
        TextSize.body * 1.3;
    const deck = Padding(
      padding: EdgeInsets.fromLTRB(24, 18, 24, 22),
      child: SpotDeck(),
    );
    return PopScope(
      canPop: stage == _Stage.choose && widget.onBack == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        body: Stack(
          children: [
            const Positioned.fill(child: _AuthBackdrop()),
            SafeArea(
              bottom: false,
              child: CustomScrollView(
                physics: const ClampingScrollPhysics(),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  _fill(
                    bigText,
                    Column(
                      children: [
                        _topBar(theme),
                        if (bigText)
                          const SizedBox(height: 230, child: deck)
                        else
                          const Expanded(child: deck),
                        AnimatedSize(
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                          child: calm
                              ? const SizedBox(width: double.infinity)
                              : _headline(theme),
                        ),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 320),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          layoutBuilder: (current, previous) => Stack(
                            alignment: Alignment.bottomCenter,
                            children: [...previous, ?current],
                          ),
                          transitionBuilder: (w, a) => FadeTransition(
                            opacity: a,
                            child: SlideTransition(
                              position: Tween(
                                begin: const Offset(0, 0.05),
                                end: Offset.zero,
                              ).animate(a),
                              child: w,
                            ),
                          ),
                          child: passport
                              ? KeyedSubtree(
                                  key: const ValueKey('passport'),
                                  child: _passport(theme),
                                )
                              : KeyedSubtree(
                                  key: const ValueKey('card'),
                                  child: _card(theme),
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
      ),
    );
  }

  /// The page fills the screen; with large text it is simply as tall as it needs to be, and scrolls.
  Widget _fill(bool bigText, Widget page) => bigText
      ? SliverToBoxAdapter(child: page)
      : SliverFillRemaining(hasScrollBody: false, child: page);

  Widget _topBar(ThemeData theme) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 20, 0),
    child: Row(
      children: [
        if (widget.onBack != null || stage != _Stage.choose)
          _RoundIcon(
            icon: Icons.arrow_back_rounded,
            tooltip: 'Back',
            onTap: busy || googleBusy ? null : _back,
          )
        else
          const SizedBox(width: 44),
        const Spacer(),
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: brand,
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Icon(Icons.place_rounded, color: Colors.white, size: 19),
        ),
        const SizedBox(width: 8),
        Text(
          'Spotlist',
          style: display(TextSize.title, weight: FontWeight.w800),
        ),
        const Spacer(),
        const SizedBox(width: 44),
      ],
    ),
  );

  Widget _headline(ThemeData theme) {
    final welcome = !creating;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 0, 28, 22),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 320),
        switchInCurve: Curves.easeOutCubic,
        transitionBuilder: (w, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, 0.08),
              end: Offset.zero,
            ).animate(a),
            child: w,
          ),
        ),
        child: Column(
          key: ValueKey(welcome),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              welcome ? 'Welcome' : 'Every place',
              style: display(
                TextSize.hero,
                weight: FontWeight.w800,
                height: 1.0,
              ),
            ),
            Text(
              welcome ? 'back.' : 'you mean to go.',
              style: display(
                TextSize.hero,
                weight: FontWeight.w800,
                height: 1.05,
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              welcome
                  ? 'Your places are right where you left them.'
                  : 'Save it once. Find it on any phone, with anyone.',
              style: TextStyle(
                fontSize: TextSize.title,
                height: 1.4,
                color: theme.hintColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _card(ThemeData theme) {
    final bottom = MediaQuery.of(context).padding.bottom;
    final dark = theme.brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      padding: EdgeInsets.fromLTRB(20, 22, 20, 14 + bottom * 0.45),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(34),
        border: Border.all(
          color: theme.colorScheme.onSurface.withValues(
            alpha: dark ? 0.08 : 0.04,
          ),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.4 : 0.10),
            blurRadius: 40,
            offset: const Offset(0, 16),
          ),
        ],
      ),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 260),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [...previous, ?current],
          ),
          transitionBuilder: (w, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(
              position: Tween(
                begin: const Offset(0.06, 0),
                end: Offset.zero,
              ).animate(a),
              child: w,
            ),
          ),
          child: KeyedSubtree(
            key: ValueKey(stage),
            child: switch (stage) {
              _Stage.choose => _chooseStage(theme),
              _Stage.email => _emailStage(theme),
              _Stage.forgot => _forgotStage(theme),
              _Stage.code => _codeStage(theme),
            },
          ),
        ),
      ),
    );
  }

  /// Coming back: Google, or an email and password. Someone new is sent to the passport instead.
  Widget _chooseStage(ThemeData theme) {
    // Only once the server has Google's client IDs (SIGN_IN_SETUP.md); until then the button could only say no.
    final google = context.select<AppState, bool>((s) => s.googleReady);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (google) ...[
          GoogleButton(busy: googleBusy, onTap: busy ? null : _google),
          const SizedBox(height: 12),
        ],
        MainButton(
          label: 'Continue with email',
          icon: Icons.mail_rounded,
          onTap: googleBusy ? null : () => _go(_Stage.email),
        ),
        const SizedBox(height: 14),
        _QuietLink(
          lead: 'New here? ',
          text: 'Make a passport',
          onTap: googleBusy ? null : _newHere,
        ),
        const SizedBox(height: 10),
        _privacy(theme),
      ],
    );
  }

  void _newHere() {
    Haptics.select();
    setState(() {
      creating = true;
      error = null;
    });
  }

  Widget _privacy(ThemeData theme) {
    final s = context.read<AppState>();
    return Text.rich(
      TextSpan(
        text: 'By continuing you accept our ',
        children: [
          // a widget in a line of text is already scaled with the text: its own words must not scale again
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: MediaQuery.withNoTextScaling(
              child: Semantics(
                link: true,
                child: GestureDetector(
                  onTap: () =>
                      openUrl(context, '${s.server}/privacy', inApp: true),
                  child: Text(
                    'privacy policy',
                    style: TextStyle(
                      fontSize: TextSize.small,
                      color: theme.hintColor,
                      fontWeight: FontWeight.w700,
                      decoration: TextDecoration.underline,
                      decorationColor: theme.hintColor.withValues(alpha: 0.5),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const TextSpan(text: '.'),
        ],
      ),
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: TextSize.small, color: theme.hintColor),
    );
  }

  // ---------------------------------------------------------------- the passport
  /// Someone new gets a blank Spotlist passport to write their name on: the same passport that sits on You
  /// later, with their saves counted on it. Their name is all it takes to start.
  Widget _passport(ThemeData theme) {
    final google = context.select<AppState, bool>((s) => s.googleReady);
    final bottom = MediaQuery.of(context).padding.bottom;
    final soft = Colors.white.withValues(alpha: 0.8);
    final quiet = TextStyle(
      color: soft,
      fontSize: TextSize.small,
      fontWeight: FontWeight.w600,
    );
    // set inside a line of text, which already scales it: its own words must not scale again
    Widget link(String label, String say, VoidCallback onTap, {Widget? mark}) =>
        MediaQuery.withNoTextScaling(
          child: Semantics(
            button: true,
            label: say,
            excludeSemantics: true,
            child: Pressable(
              onTap: busy || googleBusy ? null : onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (mark != null) ...[mark, const SizedBox(width: 5)],
                    Text(
                      label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: TextSize.small,
                        fontWeight: FontWeight.w800,
                        decoration: TextDecoration.underline,
                        decorationColor: Colors.white54,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

    return Padding(
      padding: EdgeInsets.fromLTRB(12, 0, 12, 6 + bottom * 0.5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Ticket(
            color: brandDeep,
            radius: 30,
            notch: 13,
            top: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'SPOTLIST PASSPORT',
                        style: tagStyle(context, color: soft),
                      ),
                      const Spacer(),
                      Icon(Icons.public_rounded, size: 16, color: soft),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _name,
                        builder: (context, v, _) => _Initial(v.text),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'NAME',
                              style: tagStyle(
                                context,
                                color: soft,
                                size: TextSize.tiny,
                              ),
                            ),
                            TextField(
                              controller: _name,
                              focusNode: _nameFocus,
                              textCapitalization: TextCapitalization.words,
                              textInputAction: TextInputAction.go,
                              autofillHints: const [AutofillHints.name],
                              maxLength: 60,
                              onSubmitted: (_) => _skip(),
                              cursorColor: Colors.white,
                              style: display(
                                TextSize.heading,
                                color: Colors.white,
                                weight: FontWeight.w800,
                              ),
                              decoration: InputDecoration(
                                hintText: 'Your name',
                                hintStyle: display(
                                  TextSize.heading,
                                  color: Colors.white.withValues(alpha: 0.5),
                                  weight: FontWeight.w800,
                                ),
                                counterText: '',
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                isDense: true,
                                contentPadding: const EdgeInsets.only(
                                  top: 4,
                                  bottom: 6,
                                ),
                              ),
                            ),
                            // the line you write on
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              height: _nameFocus.hasFocus ? 2 : 1.4,
                              color: Colors.white.withValues(
                                alpha: _nameFocus.hasFocus ? 0.9 : 0.45,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Row(
                      key: ValueKey(error),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (error != null) ...[
                          const Icon(
                            Icons.error_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Text(
                            error ??
                                'Friends see this name when you share a list.',
                            style: error == null
                                ? quiet.copyWith(fontSize: TextSize.small)
                                : const TextStyle(
                                    color: Colors.white,
                                    fontSize: TextSize.small,
                                    fontWeight: FontWeight.w800,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            bottom: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              child: Column(
                children: [
                  _PaperButton(
                    label: 'Start saving',
                    busy: busy,
                    onTap: busy || googleBusy ? null : _skip,
                  ),
                  const SizedBox(height: 12),
                  Text.rich(
                    TextSpan(
                      style: quiet,
                      children: [
                        const TextSpan(
                          text:
                              'Saved on this phone. To use it on any phone, sign up with ',
                        ),
                        if (google) ...[
                          WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: link(
                              'Google',
                              'Sign up with Google',
                              _google,
                              mark: Container(
                                width: 18,
                                height: 18,
                                decoration: const BoxDecoration(
                                  color: Colors.white,
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: const GoogleMark(size: 12),
                              ),
                            ),
                          ),
                          const TextSpan(text: ' or '),
                        ],
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: link(
                            'email',
                            'Sign up with email',
                            () => _go(_Stage.email),
                          ),
                        ),
                        const TextSpan(text: '.'),
                      ],
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          _QuietLink(
            lead: 'Have an account? ',
            text: 'Sign in',
            onTap: busy || googleBusy
                ? null
                : () {
                    Haptics.select();
                    FocusManager.instance.primaryFocus?.unfocus();
                    setState(() {
                      creating = false;
                      error = null;
                    });
                  },
          ),
          _privacy(theme),
        ],
      ),
    );
  }

  /// A stage's title. Going back is the arrow at the top, the same on every stage.
  Widget _stageHeader(String title, {Widget? trailing}) =>
      trailing ??
      Semantics(
        header: true,
        child: Text(
          title,
          style: display(TextSize.heading, weight: FontWeight.w800),
        ),
      );

  Widget _emailStage(ThemeData theme) {
    final codes = context.select<AppState, bool>(
      (s) => s.authOptions?.emailCodes ?? false,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _stageHeader(
          '',
          trailing: _ModeSwitch(
            creating: creating,
            onChanged: busy
                ? null
                : (v) {
                    Haptics.select();
                    setState(() {
                      creating = v;
                      error = null;
                    });
                  },
          ),
        ),
        const SizedBox(height: 18),
        AutofillGroup(
          child: Column(
            children: [
              AnimatedSize(
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                child: creating
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: TextField(
                          controller: _name,
                          textCapitalization: TextCapitalization.words,
                          textInputAction: TextInputAction.next,
                          autofillHints: const [AutofillHints.name],
                          style: _fieldText,
                          decoration: const InputDecoration(
                            hintText: 'Your name',
                            prefixIcon: Icon(Icons.person_rounded),
                          ),
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
              TextField(
                controller: _email,
                keyboardType: creating
                    ? TextInputType.emailAddress
                    : TextInputType.text,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                autofillHints: const [
                  AutofillHints.email,
                  AutofillHints.username,
                ],
                style: _fieldText,
                decoration: InputDecoration(
                  hintText: creating ? 'Email' : 'Email or username',
                  prefixIcon: const Icon(Icons.mail_rounded),
                ),
              ),
              const SizedBox(height: 12),
              PasswordField(
                key: ValueKey(creating),
                controller: _password,
                hint: 'Password',
                isNew: creating,
                onSubmitted: _submitEmail,
              ),
            ],
          ),
        ),
        if (error == null && creating)
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 4),
            child: Text(
              'At least 8 characters.',
              style: TextStyle(
                color: theme.hintColor,
                fontSize: TextSize.small,
              ),
            ),
          ),
        errorLine(error),
        const SizedBox(height: 18),
        MainButton(
          label: creating ? 'Create account' : 'Sign in',
          icon: creating ? Icons.arrow_forward_rounded : Icons.login_rounded,
          busy: busy,
          onTap: busy ? null : _submitEmail,
        ),
        if (!creating && codes) ...[
          const SizedBox(height: 12),
          _QuietLink(
            text: 'Forgot password?',
            onTap: busy ? null : () => _go(_Stage.forgot),
          ),
        ],
      ],
    );
  }

  Widget _forgotStage(ThemeData theme) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _stageHeader('Reset your password'),
      const SizedBox(height: 8),
      Text(
        "We'll email you a 6-digit code. It works for 15 minutes.",
        style: TextStyle(color: theme.hintColor, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 18),
      TextField(
        controller: _email,
        autofocus: _email.text.isEmpty,
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        textInputAction: TextInputAction.send,
        autofillHints: const [AutofillHints.email],
        onSubmitted: (_) => _sendCode(),
        style: _fieldText,
        decoration: const InputDecoration(
          hintText: 'Email',
          prefixIcon: Icon(Icons.mail_rounded),
        ),
      ),
      errorLine(error),
      const SizedBox(height: 18),
      MainButton(
        label: 'Email me a code',
        icon: Icons.send_rounded,
        busy: busy,
        onTap: busy ? null : _sendCode,
      ),
    ],
  );

  Widget _codeStage(ThemeData theme) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _stageHeader('Check your email'),
      const SizedBox(height: 8),
      Text(
        'Type the code we sent to ${_email.text.trim()}, then pick a new password.',
        style: TextStyle(color: theme.hintColor, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 18),
      CodeBoxes(controller: _code, autofocus: true),
      const SizedBox(height: 12),
      AutofillGroup(
        child: Column(
          children: [
            Offstage(
              child: TextField(
                controller: _email,
                readOnly: true,
                autofillHints: const [AutofillHints.username],
              ),
            ),
            PasswordField(
              controller: _newPassword,
              hint: 'New password',
              isNew: true,
              onSubmitted: _reset,
            ),
          ],
        ),
      ),
      errorLine(error),
      const SizedBox(height: 18),
      MainButton(
        label: 'Set new password',
        icon: Icons.check_rounded,
        busy: busy,
        onTap: busy ? null : _reset,
      ),
      const SizedBox(height: 12),
      _QuietLink(
        lead: 'Nothing yet? ',
        text: 'Send a new code',
        onTap: busy ? null : _sendCode,
      ),
    ],
  );
}

const _fieldText = TextStyle(
  fontWeight: FontWeight.w600,
  fontSize: TextSize.title,
);

// ------------------------------------------------------------------ small parts
/// The passport's photo: the first letter of the name being written, or a blank face until there is one.
class _Initial extends StatelessWidget {
  final String name;
  const _Initial(this.name);

  @override
  Widget build(BuildContext context) {
    final t = name.trim();
    return Container(
      width: 60,
      height: 60,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white.withValues(alpha: 0.18),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.75),
          width: 2,
        ),
      ),
      alignment: Alignment.center,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        transitionBuilder: (w, a) => ScaleTransition(scale: a, child: w),
        child: t.isEmpty
            ? Icon(
                Icons.person_rounded,
                key: const ValueKey(''),
                size: 30,
                color: Colors.white.withValues(alpha: 0.85),
              )
            : Text(
                t[0].toUpperCase(),
                key: ValueKey(t[0].toUpperCase()),
                style: display(
                  TextSize.heading,
                  color: Colors.white,
                  weight: FontWeight.w800,
                ),
              ),
      ),
    );
  }
}

/// A white button for a coloured card: paper on the passport, its words in the passport's green.
class _PaperButton extends StatelessWidget {
  final String label;
  final bool busy;
  final VoidCallback? onTap;
  const _PaperButton({required this.label, this.busy = false, this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: Pressable(
      onTap: onTap,
      feel: Haptics.tap,
      child: Container(
        height: 54,
        width: double.infinity,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(27),
        ),
        alignment: Alignment.center,
        child: busy
            ? const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: brandDeep,
                ),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      color: brandDeep,
                      fontSize: TextSize.title,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Icon(
                    Icons.arrow_forward_rounded,
                    color: brandDeep,
                    size: 20,
                  ),
                ],
              ),
      ),
    ),
  );
}

class _RoundIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  const _RoundIcon({required this.icon, required this.tooltip, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const d = 44.0;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Pressable(
        label: tooltip,
        onTap: onTap,
        child: Container(
          width: d,
          height: d,
          decoration: BoxDecoration(
            color: theme.colorScheme.surface.withValues(alpha: 0.85),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 22),
        ),
      ),
    );
  }
}

class _QuietLink extends StatelessWidget {
  final String lead, text;
  final VoidCallback? onTap;
  const _QuietLink({this.lead = '', required this.text, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Pressable(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text.rich(
            TextSpan(
              text: lead,
              style: TextStyle(
                color: theme.hintColor,
                fontWeight: FontWeight.w600,
              ),
              children: [
                TextSpan(
                  text: text,
                  style: const TextStyle(
                    color: brandDeep,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            style: const TextStyle(fontSize: TextSize.body),
          ),
        ),
      ),
    );
  }
}

/// "Create account | Sign in", with a pill that slides to the chosen side.
class _ModeSwitch extends StatelessWidget {
  final bool creating;
  final ValueChanged<bool>? onChanged;
  const _ModeSwitch({required this.creating, this.onChanged});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget label(String t, bool on, bool value) => Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: on || onChanged == null ? null : () => onChanged!(value),
        child: Center(
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 200),
            // this replaces the inherited style outright, so it names the app's font itself
            style: TextStyle(
              fontFamily: bodyFont,
              fontSize: TextSize.body,
              fontWeight: FontWeight.w800,
              color: on ? theme.colorScheme.onSurface : theme.hintColor,
            ),
            child: Text(t),
          ),
        ),
      ),
    );
    return Container(
      height: 42,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Stack(
        children: [
          AnimatedAlign(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutBack,
            alignment: creating ? Alignment.centerLeft : Alignment.centerRight,
            child: FractionallySizedBox(
              widthFactor: 0.5,
              heightFactor: 1,
              child: Container(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(11),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Row(
            children: [
              label('Create account', creating, true),
              label('Sign in', !creating, false),
            ],
          ),
        ],
      ),
    );
  }
}

/// Six boxes over one hidden field: paste, autofill from the email and backspace all just work.
class CodeBoxes extends StatefulWidget {
  final TextEditingController controller;
  final bool autofocus;
  const CodeBoxes({
    super.key,
    required this.controller,
    this.autofocus = false,
  });
  @override
  State<CodeBoxes> createState() => _CodeBoxesState();
}

class _CodeBoxesState extends State<CodeBoxes> {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _focus.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final digits = widget.controller.text;
    return GestureDetector(
      onTap: () => _focus.requestFocus(),
      child: Stack(
        children: [
          Opacity(
            opacity: 0,
            child: TextField(
              controller: widget.controller,
              focusNode: _focus,
              autofocus: widget.autofocus,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              showCursor: false,
              enableInteractiveSelection: false,
            ),
          ),
          Row(
            children: [
              for (var i = 0; i < 6; i++) ...[
                if (i == 3) const SizedBox(width: 10),
                Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    height: 56,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        width: 2,
                        color: _focus.hasFocus && i == digits.length.clamp(0, 5)
                            ? brand
                            : Colors.transparent,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 160),
                      transitionBuilder: (w, a) =>
                          ScaleTransition(scale: a, child: w),
                      child: Text(
                        i < digits.length ? digits[i] : '',
                        key: ValueKey(
                          '$i${i < digits.length ? digits[i] : ''}',
                        ),
                        style: display(
                          TextSize.heading,
                          weight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ Google button
/// Google's sign-in button as its brand rules ask: the four-colour G on white (or near-black in dark mode).
class GoogleButton extends StatelessWidget {
  final VoidCallback? onTap;
  final bool busy;
  final String label;
  const GoogleButton({
    super.key,
    this.onTap,
    this.busy = false,
    this.label = 'Continue with Google',
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? const Color(0xFFE3E3E3) : const Color(0xFF1F1F1F);
    return Pressable(
      onTap: busy ? null : onTap,
      feel: Haptics.tap,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: onTap == null && !busy ? 0.5 : 1,
        child: Container(
          height: 56,
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF131314) : Colors.white,
            borderRadius: BorderRadius.circular(56),
            border: Border.all(
              color: dark ? const Color(0xFF8E918F) : const Color(0xFFDADCE0),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: dark ? 0.0 : 0.05),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy)
                SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.4, color: fg),
                )
              else ...[
                const GoogleMark(size: 20),
                const SizedBox(width: 12),
                Text(
                  label,
                  style: TextStyle(
                    color: fg,
                    fontWeight: FontWeight.w700,
                    fontSize: TextSize.title,
                    letterSpacing: -0.1,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Google's "G", drawn as vectors so it stays sharp at any size.
class GoogleMark extends StatelessWidget {
  final double size;
  const GoogleMark({super.key, this.size = 20});
  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _GPainter());
}

class _GPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final stroke = s * 0.2;
    final r = (s - stroke) / 2;
    final c = Offset(s / 2, s / 2);
    final rect = Rect.fromCircle(center: c, radius: r);
    Paint p(Color color) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    double rad(double d) => d * math.pi / 180;
    // clockwise from the bar (0deg = right): blue, green, yellow, red, then the open gap at the top right
    canvas.drawArc(rect, rad(0), rad(45), false, p(const Color(0xFF4285F4)));
    canvas.drawArc(rect, rad(44), rad(92), false, p(const Color(0xFF34A853)));
    canvas.drawArc(rect, rad(135), rad(83), false, p(const Color(0xFFFBBC05)));
    canvas.drawArc(rect, rad(217), rad(99), false, p(const Color(0xFFEA4335)));
    canvas.drawRect(
      Rect.fromLTRB(
        s * 0.5,
        c.dy - stroke / 2,
        s - stroke * 0.02,
        c.dy + stroke / 2,
      ),
      Paint()..color = const Color(0xFF4285F4),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

// ------------------------------------------------------------------ the deck
/// The page's backdrop: a faint dot grid that thins out toward the card.
class _AuthBackdrop extends StatelessWidget {
  const _AuthBackdrop();
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(color: theme.scaffoldBackgroundColor),
        child: Stack(
          fit: StackFit.expand,
          children: [CustomPaint(painter: _DotGridPainter(dark: dark))],
        ),
      ),
    );
  }
}

class _DotGridPainter extends CustomPainter {
  final bool dark;
  const _DotGridPainter({required this.dark});
  @override
  void paint(Canvas canvas, Size size) {
    const gap = 22.0;
    final base = dark ? Colors.white : ink;
    final paint = Paint();
    for (var y = gap / 2; y < size.height * 0.62; y += gap) {
      // full strength at the top, gone by the time the card starts
      final fade = (1 - y / (size.height * 0.62)).clamp(0.0, 1.0);
      paint.color = base.withValues(alpha: (dark ? 0.10 : 0.08) * fade);
      for (var x = gap / 2; x < size.width; x += gap) {
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGridPainter old) => old.dark != dark;
}

class _DeckSpot {
  final String name, area, town, source, score;
  final IconData icon, sourceIcon;
  final Color tone;
  const _DeckSpot({
    required this.name,
    required this.area,
    required this.town,
    required this.source,
    required this.sourceIcon,
    required this.score,
    required this.icon,
    required this.tone,
  });
}

const _deckSpots = [
  _DeckSpot(
    name: 'Kōen Ramen',
    area: 'Shibuya, Tokyo',
    town: 'TOKYO',
    source: 'REEL',
    sourceIcon: Icons.play_arrow_rounded,
    score: '9.4',
    icon: Icons.ramen_dining_rounded,
    tone: Color(0xFFD7735A),
  ),
  _DeckSpot(
    name: 'Little Fern',
    area: 'Indiranagar, Bengaluru',
    town: 'BENGALURU',
    source: 'TIKTOK',
    sourceIcon: Icons.music_note_rounded,
    score: '8.8',
    icon: Icons.local_cafe_rounded,
    tone: Color(0xFF3E9C86),
  ),
  _DeckSpot(
    name: 'Cliffside Point',
    area: 'Vagator, Goa',
    town: 'GOA',
    source: 'MAPS',
    sourceIcon: Icons.map_rounded,
    score: '9.7',
    icon: Icons.wb_twilight_rounded,
    tone: Color(0xFF7D7BB8),
  ),
];

typedef _Slot = ({
  double dx,
  double dy,
  double turns,
  double scale,
  double dim,
});

// where each card rests, front first; dx and dy are fractions of the card's own size
const List<_Slot> _slots = [
  (dx: 0.0, dy: 0.0, turns: -0.008, scale: 1.0, dim: 0.0),
  (dx: 0.34, dy: -0.06, turns: 0.022, scale: 0.9, dim: 0.22),
  (dx: -0.34, dy: -0.09, turns: -0.028, scale: 0.84, dim: 0.34),
];
// the front card on its way to the back
const _Slot _tossed = (dx: 0.62, dy: 0.18, turns: 0.06, scale: 0.94, dim: 0.0);
// before the deal, all three sit in one pile
const _Slot _pile = (dx: 0.0, dy: 0.12, turns: 0.0, scale: 0.9, dim: 0.0);

/// Three saved spots as a hand of cards. It deals itself out, then every few seconds the front card is
/// flicked to the back, like thumbing through what you saved. Each card says where the spot came from.
class SpotDeck extends StatefulWidget {
  const SpotDeck({super.key});
  @override
  State<SpotDeck> createState() => _SpotDeckState();
}

class _SpotDeckState extends State<SpotDeck>
    with SingleTickerProviderStateMixin {
  var order = [0, 1, 2]; // order[slot] = card
  int? tossing;
  bool dealt = false;
  Timer? _timer;
  late final _float = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 5),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.of(context).disableAnimations;
    if (still) {
      _timer?.cancel();
      _float.stop();
      dealt = true;
      return;
    }
    if (_timer != null) return;
    if (!_float.isAnimating) _float.repeat(reverse: true);
    Future.delayed(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => dealt = true);
    });
    _timer = Timer.periodic(
      const Duration(milliseconds: 3600),
      (_) => _flick(),
    );
  }

  void _flick() {
    if (!mounted) return;
    setState(() => tossing = order[0]);
    Future.delayed(const Duration(milliseconds: 360), () {
      if (!mounted) return;
      setState(() {
        order = [order[1], order[2], order[0]];
        tossing = null;
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _float.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: _ZeroIntrinsics(
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, box) {
            final h = box.maxHeight;
            if (h < 130) return const SizedBox.shrink();
            final cardH = math.min(h * 0.8, 250.0);
            final cardW = cardH * _SpotCard.aspect;
            // paint the back card first; the one being flicked stays on top until it lands
            final paint = [order[2], order[1], order[0]];
            if (tossing != null) {
              paint
                ..remove(tossing)
                ..add(tossing!);
            }
            return AnimatedBuilder(
              animation: _float,
              builder: (context, child) {
                final t = Curves.easeInOut.transform(_float.value);
                return Transform.translate(
                  offset: Offset(0, (t - 0.5) * 8),
                  child: child,
                );
              },
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  for (final i in paint)
                    _placed(
                      i,
                      !dealt
                          ? _pile
                          : i == tossing
                          ? _tossed
                          : _slots[order.indexOf(i)],
                      cardW,
                      cardH,
                    ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );

  Widget _placed(int i, _Slot s, double w, double h) {
    const d = Duration(milliseconds: 520);
    final curve = dealt ? Curves.easeOutCubic : Curves.easeOutBack;
    return AnimatedSlide(
      key: ValueKey('deck-$i'),
      offset: Offset(s.dx, s.dy),
      duration: d,
      curve: curve,
      child: AnimatedRotation(
        turns: s.turns,
        duration: d,
        curve: curve,
        child: AnimatedScale(
          scale: s.scale,
          duration: d,
          curve: curve,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: s.dim),
            duration: d,
            curve: curve,
            builder: (context, dim, _) => SizedBox(
              width: w,
              height: h,
              child: FittedBox(child: _SpotCard(_deckSpots[i], dim: dim)),
            ),
          ),
        ),
      ),
    );
  }
}

// The deck's stamps are pictures, like the welcome scenes: their lettering is drawn to fit them, off the six text
// sizes.

/// One saved spot as a postage stamp, drawn at a fixed size and scaled to fit by its parent: the place's
/// picture with its score as the stamp's value, where it was saved from, and a postmark with its town.
/// [dim] fades it towards the page, for the stamps further back.
class _SpotCard extends StatelessWidget {
  static const w = 184.0, h = 228.0;
  static const aspect = w / h;
  // inside the perforations and the frame line
  static const _inset = 17.0;
  static const _picture = 132.0;
  final _DeckSpot spot;
  final double dim;
  const _SpotCard(this.spot, {this.dim = 0});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final paper = dark ? const Color(0xFF23262E) : Colors.white;
    final white = Colors.white.withValues(alpha: 0.92);
    return SizedBox(
      width: w,
      height: h,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: StampPainter(
                fill: paper,
                frame: spot.tone.withValues(alpha: dark ? 0.7 : 0.55),
                elevation: dark ? 10 : 8,
              ),
            ),
          ),
          // the picture
          Positioned(
            left: _inset,
            top: _inset,
            right: _inset,
            height: _picture,
            child: ColoredBox(
              color: spot.tone,
              child: Stack(
                children: [
                  // an engraved line just inside the picture
                  Positioned.fill(
                    child: Container(
                      margin: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.32),
                        ),
                      ),
                    ),
                  ),
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Icon(spot.icon, size: 64, color: white),
                    ),
                  ),
                  Positioned(
                    left: 12,
                    top: 10,
                    child: Text(
                      spot.score,
                      style: display(
                        21,
                        weight: FontWeight.w800,
                        color: Colors.white,
                        height: 1,
                      ),
                    ),
                  ),
                  Positioned(
                    left: 12,
                    bottom: 11,
                    child: Row(
                      children: [
                        Icon(spot.sourceIcon, size: 13, color: white),
                        const SizedBox(width: 3),
                        Text(
                          spot.source,
                          style: tagStyle(context, color: white, size: 9),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: _inset + 2,
            right: _inset,
            top: _inset + _picture + 11,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  spot.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: display(17, weight: FontWeight.w800, height: 1.1),
                ),
                const SizedBox(height: 4),
                Text(
                  spot.area.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tagStyle(context, size: 9),
                ),
              ],
            ),
          ),
          if (dim > 0)
            Positioned.fill(
              child: CustomPaint(
                painter: _StampShade(
                  theme.scaffoldBackgroundColor.withValues(
                    alpha: dim * (dark ? 0.9 : 0.8),
                  ),
                ),
              ),
            ),
          // the postmark lands on the top corner and runs off the stamp
          if (dim < 0.2)
            Positioned(
              left: w - 58,
              top: -8,
              child: Transform.rotate(
                angle: -14 * math.pi / 180,
                alignment: const Alignment(-0.44, 0),
                child: CustomPaint(
                  size: const Size(128, 72),
                  painter: PostmarkPainter(
                    // only the stamp in front is franked; it fades in as the stamp comes forward
                    ink: (dark ? Colors.white : ink).withValues(
                      alpha: (dark ? 0.62 : 0.6) * (1 - dim / 0.2).clamp(0, 1),
                    ),
                    date: spot.town,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A wash of the page's colour in the shape of a stamp, perforations and all.
class _StampShade extends CustomPainter {
  final Color color;
  const _StampShade(this.color);
  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawPath(stampPath(size), Paint()..color = color);
  @override
  bool shouldRepaint(_StampShade old) => old.color != color;
}

/// Reports no intrinsic height, so the deck can sit in an Expanded inside the scrolling column
/// (which asks its children for intrinsics, and LayoutBuilder can't answer).
class _ZeroIntrinsics extends SingleChildRenderObjectWidget {
  const _ZeroIntrinsics({super.child});
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderZeroIntrinsics();
}

class _RenderZeroIntrinsics extends RenderProxyBox {
  @override
  double computeMinIntrinsicHeight(double width) => 0;
  @override
  double computeMaxIntrinsicHeight(double width) => 0;
  @override
  double computeMinIntrinsicWidth(double height) => 0;
  @override
  double computeMaxIntrinsicWidth(double height) => 0;
}

// ------------------------------------------------------------------ for people already signed in
/// "Keep your places safe": add Google, or an email and password, so a new phone never costs a save.
/// [saves] makes it personal: "Keep your 5 saves safe".
Future<void> showSecureSheet(BuildContext context, {int? saves}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SecureSheet(saves: saves),
    );

class _SecureSheet extends StatefulWidget {
  final int? saves;
  const _SecureSheet({this.saves});
  @override
  State<_SecureSheet> createState() => _SecureSheetState();
}

class _SecureSheetState extends State<_SecureSheet> {
  bool googleBusy = false;

  @override
  void initState() {
    super.initState();
    context.read<AppState>().loadAuthOptions();
  }

  Future<void> _google() async {
    final s = context.read<AppState>();
    setState(() => googleBusy = true);
    try {
      final res = await s.continueWithGoogle();
      if (res == null || !mounted) return;
      Haptics.celebrate();
      Navigator.pop(context);
      toast(context, 'Google added. Continue with Google on any phone.');
    } on ApiException catch (e) {
      Haptics.error();
      if (mounted) toast(context, e.message);
    } finally {
      if (mounted) setState(() => googleBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final me = app.me;
    final theme = Theme.of(context);
    return SheetCard(
      title: (widget.saves ?? 0) > 1
          ? 'Keep your ${widget.saves} saves safe'
          : 'Keep your places safe',
      subtitle:
          'Add a way back in, so a new phone or a lost one never costs you a save.',
      children: [
        if (me?.google != true && app.googleReady) ...[
          GoogleButton(busy: googleBusy, onTap: _google),
          const SizedBox(height: 12),
        ],
        if (me?.hasPassword != true)
          SoftButton(
            label: 'Use an email and password',
            icon: Icons.mail_rounded,
            onTap: googleBusy
                ? null
                : () async {
                    final saved = await showPasswordSheet(context);
                    if (saved && context.mounted) Navigator.pop(context);
                  },
          ),
        const SizedBox(height: 14),
        Row(
          children: [
            Icon(Icons.lock_rounded, size: 15, color: theme.hintColor),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Your saves stay exactly as they are. Nothing is posted anywhere.',
                style: TextStyle(
                  color: theme.hintColor,
                  fontSize: TextSize.small,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Confirms the account's email with an emailed code.
Future<void> showConfirmEmailSheet(BuildContext context) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _ConfirmEmailSheet(),
    );

class _ConfirmEmailSheet extends StatefulWidget {
  const _ConfirmEmailSheet();
  @override
  State<_ConfirmEmailSheet> createState() => _ConfirmEmailSheetState();
}

class _ConfirmEmailSheetState extends State<_ConfirmEmailSheet> {
  final _code = TextEditingController();
  bool busy = false, sent = false;
  String? error;

  @override
  void initState() {
    super.initState();
    onTextEdit(_code, () {
      if (error != null) setState(() => error = null);
      if (_code.text.length == 6 && !busy) _confirm();
    });
    _send();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    try {
      await context.read<AppState>().api.sendEmailCode();
      if (mounted) setState(() => sent = true);
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  Future<void> _confirm() async {
    if (_code.text.length != 6) {
      Haptics.warning();
      setState(() => error = 'Type the 6-digit code from the email');
      return;
    }
    setState(() => busy = true);
    try {
      await context.read<AppState>().confirmEmail(_code.text);
      Haptics.success();
      if (!mounted) return;
      Navigator.pop(context);
      toast(context, 'Email confirmed');
    } on ApiException catch (e) {
      Haptics.error();
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final email = context.select<AppState, String>((s) => s.me?.email ?? '');
    return SheetCard(
      title: 'Confirm your email',
      subtitle: sent
          ? 'We sent a 6-digit code to $email.'
          : 'Sending a code to $email...',
      children: [
        CodeBoxes(controller: _code, autofocus: true),
        errorLine(error),
        const SizedBox(height: 18),
        MainButton(
          label: 'Confirm',
          icon: Icons.check_rounded,
          busy: busy,
          onTap: busy ? null : _confirm,
        ),
        const SizedBox(height: 8),
        _QuietLink(
          lead: 'Nothing yet? ',
          text: 'Send a new code',
          onTap: busy
              ? null
              : () {
                  Haptics.select();
                  _send();
                  toast(context, 'A new code is on its way');
                },
        ),
      ],
    );
  }
}
