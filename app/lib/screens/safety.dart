import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'account.dart' show SheetCard, errorLine;
import 'friends.dart' show Avatar;

/// Everything that keeps people safe with each other: agreeing to the terms, reporting, and blocking.

/// The youngest anyone may be to use Spotlist. The server's terms say the same number.
const minAge = 18;

// ------------------------------------------------------------------ the terms
/// "the terms and privacy policy", each opening its page inside the app.
class TermsText extends StatefulWidget {
  final String before, after;
  final TextStyle style;
  final TextAlign align;
  const TermsText({
    super.key,
    this.before = '',
    this.after = '.',
    required this.style,
    this.align = TextAlign.start,
  });
  @override
  State<TermsText> createState() => _TermsTextState();
}

class _TermsTextState extends State<TermsText> {
  late final _terms = TapGestureRecognizer()..onTap = () => _open('/terms');
  late final _privacy = TapGestureRecognizer()..onTap = () => _open('/privacy');

  void _open(String page) =>
      openUrl(context, '${context.read<AppState>().server}$page', inApp: true);

  @override
  void dispose() {
    _terms.dispose();
    _privacy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final link = TextStyle(
      fontWeight: FontWeight.w800,
      decoration: TextDecoration.underline,
      decorationColor: widget.style.color?.withValues(alpha: 0.5),
    );
    return Text.rich(
      TextSpan(
        text: widget.before,
        children: [
          TextSpan(text: 'terms', style: link, recognizer: _terms),
          const TextSpan(text: ' and '),
          TextSpan(text: 'privacy policy', style: link, recognizer: _privacy),
          TextSpan(text: widget.after),
        ],
      ),
      textAlign: widget.align,
      style: widget.style,
    );
  }
}

/// The box to tick before making an account. Never ticked for anyone.
class AgreeTick extends StatelessWidget {
  final bool value, wrong;
  final ValueChanged<bool>? onChanged;
  const AgreeTick({
    super.key,
    required this.value,
    required this.onChanged,
    this.wrong = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quiet = theme.colorScheme.onSurface.withValues(alpha: 0.8);
    const words = "I'm $minAge or older and I agree to the ";
    // the box says it all to a screen reader; the links in the words stay their own
    return Semantics(
      container: true,
      child: InkWell(
        excludeFromSemantics: true,
        borderRadius: BorderRadius.circular(16),
        onTap: onChanged == null
            ? null
            : () {
                Haptics.select();
                onChanged!(!value);
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 44,
                height: 44,
                child: Checkbox(
                  semanticLabel: '${words}terms and privacy policy',
                  isError: wrong,
                  value: value,
                  activeColor: brandDeep,
                  side: BorderSide(
                    width: 2,
                    color: wrong ? dangerInk(context) : theme.hintColor,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                  onChanged: onChanged == null
                      ? null
                      : (v) {
                          Haptics.select();
                          onChanged!(v == true);
                        },
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: TermsText(
                  before: words,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.4,
                    color: quiet,
                    fontWeight: FontWeight.w600,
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

/// Covers the app until someone whose account hasn't agreed to today's terms does: accounts from before there
/// were any, new ones made with Google, and everyone once after the terms change.
class TermsGate extends StatefulWidget {
  const TermsGate({super.key});
  @override
  State<TermsGate> createState() => _TermsGateState();
}

class _TermsGateState extends State<TermsGate> {
  bool ticked = false, busy = false;
  String? error;

  Future<void> _agree() async {
    if (!ticked) {
      Haptics.warning();
      setState(() => error = 'Tick the box first');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final done = await guard(
      context,
      () => context.read<AppState>().acceptTerms().then((_) => true),
    );
    if (done == true) Haptics.success();
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget rule(IconData icon, Color color, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(icon, color: Colors.white, size: 21),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                text,
                style: const TextStyle(
                  fontSize: 15.5,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: box.maxHeight > 44 ? box.maxHeight - 44 : 0,
                  maxWidth: 480,
                ),
                child: IntrinsicHeight(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 8),
                      Text(
                        'A few ground rules',
                        style: display(34, weight: FontWeight.w800),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'They keep Spotlist a good place to swap maps.',
                        style: TextStyle(
                          color: theme.hintColor,
                          fontSize: 16,
                          height: 1.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 28),
                      rule(
                        Icons.favorite_rounded,
                        rose,
                        'Be kind. No abuse, no spam, nothing that hurts anyone.',
                      ),
                      rule(
                        Icons.flag_rounded,
                        const Color(0xFFC9964F),
                        "See something that isn't OK? Report it, or block the person.",
                      ),
                      rule(
                        Icons.lock_rounded,
                        const Color(0xFF5A8DB8),
                        'Your saves are yours. Delete them, or your whole account, whenever you like.',
                      ),
                      const Spacer(),
                      const SizedBox(height: 12),
                      AgreeTick(
                        value: ticked,
                        wrong: error != null,
                        onChanged: busy
                            ? null
                            : (v) => setState(() {
                                ticked = v;
                                error = null;
                              }),
                      ),
                      errorLine(error),
                      const SizedBox(height: 14),
                      MainButton(
                        label: 'Agree and carry on',
                        icon: Icons.check_rounded,
                        busy: busy,
                        onTap: busy ? null : _agree,
                      ),
                      const SizedBox(height: 4),
                      Center(
                        child: TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: () => openUrl(
                            context,
                            '${context.read<AppState>().server}/account/delete',
                            inApp: true,
                          ),
                          child: const Text('Delete my account instead'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What a suspended person sees in place of the app. They can still ask why, and still delete everything.
class SuspendedScreen extends StatefulWidget {
  const SuspendedScreen({super.key});
  @override
  State<SuspendedScreen> createState() => _SuspendedScreenState();
}

class _SuspendedScreenState extends State<SuspendedScreen> {
  bool busy = false;

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete your account?'),
        content: const Text(
          'Your saves, lists and friends are removed for good. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: dangerInk(context)),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => busy = true);
    await guard(context, () => context.read<AppState>().deleteAccount());
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            child: EmptyState(
              emoji: '🚧',
              title: 'This account is on hold',
              body: s.suspended ?? '',
              action: Column(
                children: [
                  SoftHug(
                    child: SoftButton(
                      label: 'Ask us about it',
                      icon: Icons.mail_rounded,
                      onTap: () =>
                          openUrl(context, '${s.server}/help', inApp: true),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: busy ? null : s.refreshAll,
                    child: const Text('Try again'),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: busy ? null : s.signOut,
                    child: const Text('Sign out'),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      foregroundColor: dangerInk(context),
                    ),
                    onPressed: busy ? null : _delete,
                    child: const Text('Delete my account'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ reporting
/// What can be reported. The names are the server's.
enum Reported { person, place, list, vote, answer }

/// What can be wrong with it, in the order shown. The keys are the server's.
const _reasons = <String, (String, Set<Reported>)>{
  'wrong': ('Wrong or offensive answer', {Reported.answer}),
  'abuse': (
    'Bullying, hate or harassment',
    {
      Reported.person,
      Reported.place,
      Reported.list,
      Reported.vote,
      Reported.answer,
    },
  ),
  'sexual': (
    'Nudity or sexual content',
    {
      Reported.person,
      Reported.place,
      Reported.list,
      Reported.vote,
      Reported.answer,
    },
  ),
  'danger': (
    'Violence or something dangerous',
    {
      Reported.person,
      Reported.place,
      Reported.list,
      Reported.vote,
      Reported.answer,
    },
  ),
  'child': (
    'Harms a child',
    {
      Reported.person,
      Reported.place,
      Reported.list,
      Reported.vote,
      Reported.answer,
    },
  ),
  'spam': (
    'Spam or a scam',
    {Reported.person, Reported.place, Reported.list, Reported.vote},
  ),
  'pretend': (
    'Pretending to be someone else',
    {Reported.person, Reported.vote},
  ),
  'copyright': (
    'Uses my work without permission',
    {Reported.place, Reported.list, Reported.answer},
  ),
  'other': (
    'Something else',
    {
      Reported.person,
      Reported.place,
      Reported.list,
      Reported.vote,
      Reported.answer,
    },
  ),
};

/// Asks what's wrong and sends it to the people who look after Spotlist. With [person], offers to block them too.
/// Returns true when that person was blocked, so the screen about them can close.
Future<bool> showReport(
  BuildContext context,
  Reported kind,
  int id, {
  required String what,
  PersonRef? person,
}) async =>
    await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      showDragHandle: false,
      useSafeArea: true,
      builder: (_) =>
          _ReportSheet(kind: kind, id: id, what: what, person: person),
    ) ==
    true;

class _ReportSheet extends StatefulWidget {
  final Reported kind;
  final int id;
  final String what;
  final PersonRef? person;
  const _ReportSheet({
    required this.kind,
    required this.id,
    required this.what,
    this.person,
  });
  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  final _note = TextEditingController();
  String? reason;
  String? error;
  bool alsoBlock = false, busy = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (reason == null) {
      Haptics.warning();
      setState(() => error = "Pick what's wrong first");
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final s = context.read<AppState>();
    try {
      await s.api.report(
        widget.kind.name,
        widget.id,
        reason!,
        _note.text.trim(),
      );
      if (alsoBlock) await s.block(widget.person!.id);
    } catch (e) {
      Haptics.error();
      if (mounted) {
        setState(() {
          busy = false;
          error = friendlyError(e);
        });
      }
      return;
    }
    if (!mounted) return;
    Haptics.success();
    toast(
      context,
      alsoBlock
          ? 'Thank you. We will look at it, and ${widget.person!.first} is blocked.'
          : 'Thank you. A person will look at it.',
      kind: ToastKind.good,
    );
    Navigator.pop(context, alsoBlock);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = widget.person;
    return SheetCard(
      title: "What's wrong?",
      subtitle: 'About ${widget.what}. We never say who sent a report.',
      children: [
        // the rows' touch ripples are drawn on this, not behind the card's own colour
        Material(
          type: MaterialType.transparency,
          child: RadioGroup<String>(
            groupValue: reason,
            onChanged: (v) {
              if (busy) return;
              Haptics.select();
              setState(() {
                reason = v;
                error = null;
              });
            },
            child: Column(
              children: [
                for (final MapEntry(key: k, value: (words, kinds))
                    in _reasons.entries)
                  if (kinds.contains(widget.kind))
                    RadioListTile<String>(
                      value: k,
                      activeColor: theme.colorScheme.primary,
                      contentPadding: EdgeInsets.zero,
                      horizontalTitleGap: 6,
                      visualDensity: VisualDensity.compact,
                      title: Text(
                        words,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                    ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _note,
          enabled: !busy,
          maxLength: 1000, // the server's limit
          minLines: 1,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            hintText: 'Anything else? (optional)',
            counterText: '',
          ),
        ),
        if (p != null) ...[
          const SizedBox(height: 6),
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile.adaptive(
              value: alsoBlock,
              activeTrackColor: brandDeep,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              title: WholeWords(
                child: Text(
                  'Block ${p.first} too',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              onChanged: busy
                  ? null
                  : (v) {
                      Haptics.select();
                      setState(() => alsoBlock = v);
                    },
            ),
          ),
        ],
        errorLine(error),
        const SizedBox(height: 14),
        MainButton(
          label: 'Send report',
          icon: Icons.flag_rounded,
          busy: busy,
          onTap: busy ? null : _send,
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ blocking
/// The two lines every menu about a person ends with. The menu gets 'report' or 'block' back.
List<PopupMenuEntry<String>> personMenu(BuildContext context, PersonRef who) =>
    [
      menuItem(context, 'report', Icons.flag_rounded, 'Report ${who.first}'),
      menuItem(
        context,
        'block',
        Icons.block_rounded,
        'Block ${who.first}',
        danger: true,
      ),
    ];

/// Asks once, then blocks. True when it was done.
Future<bool> blockPerson(BuildContext context, PersonRef who) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: WholeWords(child: Text('Block ${who.first}?')),
      content: Text(
        "You won't be friends any more, and neither of you can find, add or invite the other. "
        "${who.first} isn't told.",
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          style: TextButton.styleFrom(foregroundColor: dangerInk(c)),
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Block'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  final done = await guard(
    context,
    () => context.read<AppState>().block(who.id).then((_) => true),
  );
  if (done != true) return false;
  Haptics.thud();
  if (context.mounted) toast(context, '${who.first} is blocked');
  return true;
}

/// People this account blocked, each with a way back.
class BlockedScreen extends StatefulWidget {
  const BlockedScreen({super.key});
  @override
  State<BlockedScreen> createState() => _BlockedScreenState();
}

class _BlockedScreenState extends State<BlockedScreen> {
  List<PersonRef>? people;
  String? error;
  int? _going;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await context.read<AppState>().api.blocked();
      if (mounted) {
        setState(() {
          people = p;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = friendlyError(e));
    }
  }

  Future<void> _unblock(PersonRef p) async {
    setState(() => _going = p.id);
    final s = context.read<AppState>();
    final done = await guard(
      context,
      () => s.api.unblock(p.id).then((_) => true),
    );
    if (!mounted) return;
    setState(() {
      _going = null;
      if (done == true) people = people!.where((x) => x.id != p.id).toList();
    });
    if (done == true) {
      Haptics.success();
      toast(context, '${p.first} can find you again');
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = people;
    return Scaffold(
      appBar: AppBar(title: const Text('Blocked people')),
      body: list == null
          ? Center(
              child: error == null
                  ? const CircularProgressIndicator(strokeWidth: 2.4)
                  : SingleChildScrollView(
                      child: EmptyState(
                        emoji: '📡',
                        title: "Couldn't load this",
                        body: error!,
                        action: SoftHug(
                          child: SoftButton(
                            label: 'Try again',
                            icon: Icons.refresh_rounded,
                            onTap: () {
                              setState(() => error = null);
                              _load();
                            },
                          ),
                        ),
                      ),
                    ),
            )
          : list.isEmpty
          ? const Center(
              child: SingleChildScrollView(
                child: EmptyState(
                  emoji: '🕊️',
                  title: 'Nobody here',
                  body:
                      "To block someone, open their map or a list you share and use the menu. They aren't told.",
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                for (final p in list)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    // the button under the name when text is large, so a long name keeps its room
                    child: Flex(
                      direction: bigText(context)
                          ? Axis.vertical
                          : Axis.horizontal,
                      crossAxisAlignment: bigText(context)
                          ? CrossAxisAlignment.end
                          : CrossAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          fit: bigText(context) ? FlexFit.loose : FlexFit.tight,
                          child: Row(
                            children: [
                              Avatar(p, size: 44),
                              const SizedBox(width: 12),
                              Expanded(
                                child: WholeWords(
                                  child: Text(
                                    p.displayName,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15.5,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: _going == null ? () => _unblock(p) : null,
                          child: Text(
                            _going == p.id ? 'One moment' : 'Unblock',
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
