import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';

/// Set a password (adding the email to sign in with, if there's no email or username yet), or change it.
/// Returns true once a password is saved.
Future<bool> showPasswordSheet(BuildContext context) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      builder: (_) => const _PasswordSheet(),
    ) ==
    true;

/// The rounded card every account sheet sits in, lifted above the keyboard.
class SheetCard extends StatelessWidget {
  final String title, subtitle;
  final List<Widget> children;
  const SheetCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mq = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
      child: Container(
        margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        padding: EdgeInsets.fromLTRB(22, 10, 22, 18 + mq.padding.bottom),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(32),
        ),
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 5,
                  margin: const EdgeInsets.only(bottom: 18),
                  decoration: BoxDecoration(
                    color: theme.hintColor.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Text(title, style: display(28)),
              const SizedBox(height: 6),
              WholeWords(
                child: Text(
                  subtitle,
                  style: TextStyle(
                    color: theme.hintColor,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
              const SizedBox(height: 20),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

/// A password field with a show/hide eye, so people can check what they typed instead of typing it twice.
class PasswordField extends StatefulWidget {
  final TextEditingController controller;
  final String hint;
  final bool isNew;
  final TextInputAction action;
  final VoidCallback? onSubmitted;
  final bool autofocus;
  final FocusNode? focusNode;
  const PasswordField({
    super.key,
    this.focusNode,
    required this.controller,
    required this.hint,
    this.isNew = false,
    this.action = TextInputAction.done,
    this.onSubmitted,
    this.autofocus = false,
  });
  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool shown = false;
  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    focusNode: widget.focusNode,
    obscureText: !shown,
    autofocus: widget.autofocus,
    autocorrect: false,
    enableSuggestions: false,
    textInputAction: widget.action,
    onSubmitted: (_) => widget.onSubmitted?.call(),
    autofillHints: [
      widget.isNew ? AutofillHints.newPassword : AutofillHints.password,
    ],
    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
    decoration: InputDecoration(
      hintText: widget.hint,
      prefixIcon: const Icon(Icons.lock_rounded),
      suffixIcon: IconButton(
        tooltip: shown ? 'Hide password' : 'Show password',
        icon: Icon(
          shown ? Icons.visibility_off_rounded : Icons.visibility_rounded,
        ),
        onPressed: () {
          Haptics.select();
          setState(() => shown = !shown);
        },
      ),
    ),
  );
}

Widget errorLine(String? error) => AnimatedSize(
  duration: const Duration(milliseconds: 200),
  curve: Curves.easeOutCubic,
  child: error == null
      ? const SizedBox(width: double.infinity)
      : Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Builder(
            builder: (context) => Semantics(
              liveRegion: true,
              child: Text(
                error,
                style: TextStyle(
                  color: dangerInk(context),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
);

/// Calls [onEdit] when the text changes, but not when only the cursor moves.
void onTextEdit(TextEditingController c, VoidCallback onEdit) {
  var last = c.text;
  c.addListener(() {
    if (c.text != last) {
      last = c.text;
      onEdit();
    }
  });
}

class _PasswordSheet extends StatefulWidget {
  const _PasswordSheet();
  @override
  State<_PasswordSheet> createState() => _PasswordSheetState();
}

class _PasswordSheetState extends State<_PasswordSheet> {
  final _user = TextEditingController();
  final _current = TextEditingController();
  final _new = TextEditingController();
  late final _knownUser = TextEditingController(
    text: () {
      final m = context.read<AppState>().me;
      return (m?.email.isNotEmpty ?? false) ? m!.email : (m?.username ?? '');
    }(),
  );
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    for (final c in [_user, _current, _new]) {
      onTextEdit(c, () {
        if (error != null) setState(() => error = null);
      });
    }
  }

  @override
  void dispose() {
    _user.dispose();
    _current.dispose();
    _new.dispose();
    _knownUser.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final s = context.read<AppState>();
    final me = s.me;
    if (me == null) return;
    final needsEmail = me.username.isEmpty && me.email.isEmpty;
    final email = _user.text.trim().toLowerCase();
    String? problem;
    if (needsEmail &&
        !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]{2,}$').hasMatch(email)) {
      problem = "That email address doesn't look right";
    } else if (me.hasPassword && _current.text.isEmpty) {
      problem = 'Type your current password';
    } else if (_new.text.length < 8) {
      problem = 'Use at least 8 characters';
    } else if (me.hasPassword && _new.text == _current.text) {
      problem = "That's the same as your current password";
    }
    if (problem != null) {
      Haptics.warning();
      setState(() => error = problem);
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final had = me.hasPassword;
    try {
      await s.setPassword(
        _new.text,
        current: had ? _current.text : null,
        email: needsEmail ? email : null,
      );
      TextInput.finishAutofillContext();
      Haptics.success();
      if (!mounted) return;
      final m = s.me;
      final handle = (m?.email.isNotEmpty ?? false)
          ? m!.email
          : '@${m?.username ?? ''}';
      Navigator.pop(context, true);
      toast(
        context,
        had
            ? 'Password changed. Any other phones were signed out.'
            : 'Password set. Sign in with $handle on any phone.',
      );
    } catch (e) {
      Haptics.error();
      if (mounted) setState(() => error = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = context.watch<AppState>().me;
    final had = me?.hasPassword ?? false;
    final needsEmail =
        (me?.username ?? '').isEmpty && (me?.email ?? '').isEmpty;
    final signInAs = (me?.email ?? '').isNotEmpty
        ? me!.email
        : '@${me?.username}';
    return SheetCard(
      title: had ? 'Change password' : 'Set a password',
      subtitle: had
          ? 'Any other phones signed in to your account will be signed out.'
          : 'Then you can sign in on a new phone and keep every save. '
                '${needsEmail ? "Add the email you'll sign in with." : 'You sign in with $signInAs.'}',
      children: [
        AutofillGroup(
          child: Column(
            children: [
              if (needsEmail) ...[
                TextField(
                  controller: _user,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.email],
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                  ),
                  decoration: const InputDecoration(
                    hintText: 'Email',
                    prefixIcon: Icon(Icons.mail_rounded),
                  ),
                ),
                const SizedBox(height: 12),
              ] else
                // Lets password managers file the new password under the right username.
                Offstage(
                  child: TextField(
                    controller: _knownUser,
                    readOnly: true,
                    autofillHints: const [AutofillHints.username],
                  ),
                ),
              if (had) ...[
                PasswordField(
                  controller: _current,
                  hint: 'Current password',
                  autofocus: true,
                  action: TextInputAction.next,
                ),
                const SizedBox(height: 12),
              ],
              PasswordField(
                controller: _new,
                hint: had ? 'New password' : 'Password',
                isNew: true,
                autofocus: !had && !needsEmail,
                onSubmitted: _save,
              ),
            ],
          ),
        ),
        if (error == null)
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 4),
            child: Text(
              'At least 8 characters.',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 13,
              ),
            ),
          ),
        errorLine(error),
        const SizedBox(height: 20),
        MainButton(
          label: 'Save password',
          icon: Icons.check_rounded,
          busy: busy,
          onTap: busy ? null : _save,
        ),
      ],
    );
  }
}
