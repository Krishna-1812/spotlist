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
import 'safety.dart';

enum _Stage { choose, email, forgot, code, name }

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
  bool busy = false;
  bool googleBusy = false;
  bool agreed = false; // ticked "I'm 18 or older and I agree"
  bool _missedTick = false;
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
  }

  @override
  void dispose() {
    for (final c in [_name, _email, _password, _code, _newPassword]) {
      c.dispose();
    }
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

  /// New accounts only: the box has to be ticked by the person. (Google's own new accounts are asked right after,
  /// by the TermsGate, because until then nobody knows whether there is an account already.)
  bool _askToAgree() {
    if (agreed) return true;
    setState(() => _missedTick = true);
    _fail('Tick the box to agree first');
    return false;
  }

  Widget _tick() => AgreeTick(
    value: agreed,
    wrong: _missedTick,
    onChanged: busy
        ? null
        : (v) => setState(() {
            agreed = v;
            if (_missedTick) error = null;
            _missedTick = false;
          }),
  );

  Future<void> _run(Future<void> Function() job) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await job();
    } catch (e) {
      Haptics.error();
      if (mounted) setState(() => error = friendlyError(e));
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
    } catch (e) {
      Haptics.error();
      if (mounted) {
        if (stage == _Stage.choose) {
          toast(context, friendlyError(e), kind: ToastKind.bad);
        } else {
          setState(() => error = friendlyError(e));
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
    if (creating && !_askToAgree()) return;
    await _run(() async {
      if (creating) {
        await s.signUpWithEmail(name, email, _password.text, agreed: agreed);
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

  Future<void> _skip() async {
    final name = _name.text.trim();
    if (name.isEmpty) return _fail('Tell us your name');
    if (!_askToAgree()) return;
    await _run(() async {
      await context.read<AppState>().signUp(name, '', agreed: agreed);
      Haptics.celebrate();
    });
  }

  // ---------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // past the first choice the form is what matters: the headline folds away and the deck gets its room
    final calm = stage != _Stage.choose;
    return Scaffold(
      body: Stack(
        children: [
          const Positioned.fill(child: _AuthBackdrop()),
          SafeArea(
            bottom: false,
            child: CustomScrollView(
              physics: const ClampingScrollPhysics(),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Column(
                    children: [
                      _topBar(theme),
                      const Expanded(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(24, 18, 24, 22),
                          child: SpotDeck(),
                        ),
                      ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                        child: calm
                            ? const SizedBox(width: double.infinity)
                            : _headline(theme),
                      ),
                      _card(theme),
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

  Widget _topBar(ThemeData theme) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 20, 0),
    child: Row(
      children: [
        if (widget.onBack != null)
          _RoundIcon(
            icon: Icons.arrow_back_rounded,
            tooltip: 'Back',
            onTap: busy || googleBusy ? null : widget.onBack,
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
        Text('Spotlist', style: display(19, weight: FontWeight.w800)),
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
              style: display(42, weight: FontWeight.w800, height: 1.0),
            ),
            Text(
              welcome ? 'back.' : 'you mean to go.',
              style: display(
                42,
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
                fontSize: 16,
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
            children: [...previous, if (current != null) current],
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
              _Stage.name => _nameStage(theme),
            },
          ),
        ),
      ),
    );
  }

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
        if (creating)
          _QuietLink(
            text: 'Skip for now',
            onTap: googleBusy ? null : () => _go(_Stage.name),
          )
        else
          _QuietLink(
            lead: 'New here? ',
            text: 'Create an account',
            onTap: () {
              Haptics.select();
              setState(() => creating = true);
            },
          ),
        const SizedBox(height: 10),
        TermsText(
          before: 'Spotlist is for ages $minAge and up. Read our ',
          align: TextAlign.center,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.45,
            color: theme.hintColor,
          ),
        ),
      ],
    );
  }

  Widget _stageHeader(String title, {VoidCallback? back, Widget? trailing}) =>
      Row(
        children: [
          _RoundIcon(
            icon: Icons.arrow_back_rounded,
            tooltip: 'Back',
            small: true,
            onTap: busy ? null : back,
          ),
          const SizedBox(width: 10),
          Expanded(
            child:
                trailing ??
                Text(title, style: display(22, weight: FontWeight.w800)),
          ),
        ],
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
          back: () => _go(_Stage.choose),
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
              style: TextStyle(color: theme.hintColor, fontSize: 13),
            ),
          ),
        if (creating) ...[const SizedBox(height: 6), _tick()],
        errorLine(error),
        SizedBox(height: creating ? 12 : 18),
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
      _stageHeader('Reset your password', back: () => _go(_Stage.email)),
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
      _stageHeader('Check your email', back: () => _go(_Stage.forgot)),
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

  Widget _nameStage(ThemeData theme) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _stageHeader('What should we call you?', back: () => _go(_Stage.choose)),
      const SizedBox(height: 8),
      Text(
        'Friends see this name when you share a list.',
        style: TextStyle(color: theme.hintColor, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 18),
      TextField(
        controller: _name,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _skip(),
        style: _fieldText,
        decoration: const InputDecoration(
          hintText: 'Your name',
          prefixIcon: Icon(Icons.person_rounded),
        ),
      ),
      errorLine(error),
      const SizedBox(height: 14),
      _Note(
        icon: Icons.smartphone_rounded,
        text:
            'This account lives on this phone only. Add Google or an email later in You, and it follows you to a new phone.',
      ),
      const SizedBox(height: 8),
      _tick(),
      const SizedBox(height: 10),
      MainButton(
        label: 'Start saving',
        icon: Icons.rocket_launch_rounded,
        busy: busy,
        onTap: busy ? null : _skip,
      ),
    ],
  );
}

const _fieldText = TextStyle(fontWeight: FontWeight.w600, fontSize: 16);

// ------------------------------------------------------------------ small parts
class _RoundIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool small;
  const _RoundIcon({
    required this.icon,
    required this.tooltip,
    this.onTap,
    this.small = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Pressable(
      onTap: onTap,
      label: tooltip,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: small
              ? theme.colorScheme.surfaceContainerHighest
              : theme.colorScheme.surface,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: small ? 20 : 22),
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Text.rich(
            textAlign: TextAlign.center,
            TextSpan(
              text: lead,
              style: TextStyle(
                color: theme.hintColor,
                fontWeight: FontWeight.w600,
              ),
              children: [
                TextSpan(
                  text: text,
                  style: TextStyle(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            style: const TextStyle(fontSize: 14.5),
          ),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Note({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: theme.colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                height: 1.35,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.75),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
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
      child: Semantics(
        button: true,
        selected: on,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: on || onChanged == null ? null : () => onChanged!(value),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 200),
                style: TextStyle(
                  fontFamily: bodyFont,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  color: on ? theme.colorScheme.onSurface : theme.hintColor,
                ),
                child: Text(t),
              ),
            ),
          ),
        ),
      ),
    );
    return Container(
      height: 48,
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
            alwaysIncludeSemantics: true,
            child: TextField(
              decoration: const InputDecoration(labelText: '6-digit code'),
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
          ExcludeSemantics(
            child: Row(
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
                          color:
                              _focus.hasFocus && i == digits.length.clamp(0, 5)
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
                          textScaler: TextScaler.noScaling,
                          style: display(24, weight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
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
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: 20),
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
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                      letterSpacing: -0.1,
                    ),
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
/// The page's backdrop: a faint, even dot grid, like squared paper.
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
    final paint = Paint()..color = base.withValues(alpha: dark ? 0.07 : 0.06);
    for (var y = gap / 2; y < size.height; y += gap) {
      for (var x = gap / 2; x < size.width; x += gap) {
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGridPainter old) => old.dark != dark;
}

class _DeckSpot {
  final String emoji, name, area, source, score, verdict;
  final IconData sourceIcon;
  final Color tone;
  const _DeckSpot(
    this.emoji,
    this.name,
    this.area,
    this.source,
    this.sourceIcon,
    this.score,
    this.verdict,
    this.tone,
  );
}

const _deckSpots = [
  _DeckSpot(
    '🍜',
    'Kōen Ramen',
    'Shibuya, Tokyo',
    'From a reel',
    Icons.play_circle_fill_rounded,
    '9.4',
    'Loved it',
    Color(0xFFD7735A),
  ),
  _DeckSpot(
    '☕',
    'Little Fern',
    'Indiranagar, Bengaluru',
    'From a TikTok',
    Icons.music_note_rounded,
    '8.8',
    'Go back',
    Color(0xFF3E9C86),
  ),
  _DeckSpot(
    '🌅',
    'Cliffside Point',
    'Vagator, Goa',
    'From Maps',
    Icons.map_rounded,
    '9.7',
    'Sunset spot',
    Color(0xFF7D7BB8),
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
  Widget build(BuildContext context) => _ZeroIntrinsics(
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
  );

  Widget _placed(int i, _Slot s, double w, double h) {
    const d = Duration(milliseconds: 520);
    final curve = dealt ? Curves.easeOutCubic : Curves.easeOutBack;
    final dark = Theme.of(context).brightness == Brightness.dark;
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
          child: AnimatedContainer(
            duration: d,
            curve: curve,
            foregroundDecoration: BoxDecoration(
              color: (dark ? Colors.black : Colors.white).withValues(
                alpha: s.dim * (dark ? 1 : 0.8),
              ),
              borderRadius: BorderRadius.circular(
                _SpotCard.radius * h / _SpotCard.h,
              ),
            ),
            child: SizedBox(
              width: w,
              height: h,
              child: FittedBox(child: _SpotCard(_deckSpots[i])),
            ),
          ),
        ),
      ),
    );
  }
}

/// One saved spot, drawn at a fixed size and scaled to fit by its parent.
class _SpotCard extends StatelessWidget {
  static const w = 205.0, h = 250.0, radius = 24.0;
  static const aspect = w / h;
  final _DeckSpot spot;
  const _SpotCard(this.spot);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Container(
      width: w,
      height: h,
      padding: const EdgeInsets.all(7),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1C1F27) : Colors.white,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: (dark ? Colors.white : ink).withValues(
            alpha: dark ? 0.09 : 0.06,
          ),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.5 : 0.14),
            blurRadius: 30,
            offset: const Offset(0, 16),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 150,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radius - 6),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: spot.tone),
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text(
                        spot.emoji,
                        style: const TextStyle(fontSize: 58, height: 1),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 8,
                    top: 8,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(6, 4, 9, 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.30),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(spot.sourceIcon, size: 12, color: Colors.white),
                          const SizedBox(width: 4),
                          Text(
                            spot.source,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    right: 8,
                    top: 8,
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.92),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.favorite_rounded,
                        size: 14,
                        color: rose,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  spot.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: display(17, weight: FontWeight.w800, height: 1.1),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Icon(Icons.place_rounded, size: 12, color: theme.hintColor),
                    const SizedBox(width: 3),
                    Expanded(
                      child: Text(
                        spot.area,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: theme.hintColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: brandDeep,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        spot.score,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        spot.verdict,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.fade,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.75,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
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
Future<void> showSecureSheet(BuildContext context) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  backgroundColor: Colors.transparent,
  showDragHandle: false,
  builder: (_) => const _SecureSheet(),
);

class _SecureSheet extends StatefulWidget {
  const _SecureSheet();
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
    } catch (e) {
      Haptics.error();
      if (mounted) {
        toast(context, friendlyError(e), kind: ToastKind.bad);
      }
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
      title: 'Keep your places safe',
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
                style: TextStyle(color: theme.hintColor, fontSize: 12.5),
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
      showDragHandle: false,
      builder: (_) => const _ConfirmEmailSheet(),
    );

class _ConfirmEmailSheet extends StatefulWidget {
  const _ConfirmEmailSheet();
  @override
  State<_ConfirmEmailSheet> createState() => _ConfirmEmailSheetState();
}

class _ConfirmEmailSheetState extends State<_ConfirmEmailSheet> {
  final _code = TextEditingController();
  bool busy = false, sent = false, resending = false;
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

  Future<void> _send({bool again = false}) async {
    if (again) setState(() => resending = true);
    try {
      await context.read<AppState>().api.sendEmailCode();
      if (!mounted) return;
      setState(() {
        sent = true;
        error = null;
      });
      if (again) toast(context, 'A new code is on its way');
    } catch (e) {
      if (mounted) setState(() => error = friendlyError(e));
    } finally {
      if (mounted) setState(() => resending = false);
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
      toast(context, 'Email confirmed', kind: ToastKind.good);
    } catch (e) {
      Haptics.error();
      if (mounted) setState(() => error = friendlyError(e));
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
          : error != null
          ? "The code to $email didn't go out."
          : 'Sending a code to $email…',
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
          onTap: busy || resending ? null : () => _send(again: true),
        ),
      ],
    );
  }
}
