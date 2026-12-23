import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'safety.dart';

/// A title that fits the hour, so most votes need no typing.
String suggestedVoteTitle(List<Place> picked) {
  final h = DateTime.now().hour;
  final types = picked.map((p) => p.type).toSet();
  final when = h < 11
      ? 'this morning'
      : h < 15
      ? 'for lunch'
      : h < 18
      ? 'this evening'
      : 'tonight';
  if (types.length == 1 && types.first == 'bar') return 'Drinks $when?';
  if (types.length == 1 && types.first == 'cafe') return 'Coffee $when?';
  if (types.every((t) => {'restaurant', 'food', 'cafe', 'bar'}.contains(t))) {
    return h < 11
        ? 'Breakfast?'
        : h < 15
        ? 'Lunch?'
        : 'Dinner $when?';
  }
  return 'Where should we go $when?';
}

Rect? _origin(BuildContext context) {
  final box = context.findRenderObject() as RenderBox?;
  if (box == null || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

Future<void> shareVote(BuildContext context, Poll p) async {
  Haptics.tap();
  final names = p.options.take(3).map((o) => o.name).join(', ');
  await SharePlus.instance.share(
    ShareParams(
      sharePositionOrigin: _origin(context),
      text:
          '${p.title} 🗳️\nVote for $names${p.options.length > 3 ? ' and more' : ''}:\n${p.url}',
    ),
  );
}

Future<void> shareWinner(BuildContext context, Poll p) async {
  final w = p.winning;
  if (w == null) return;
  Haptics.tap();
  await SharePlus.instance.share(
    ShareParams(
      sharePositionOrigin: _origin(context),
      text:
          "We're going to ${w.name}! 🎉\n${w.votes} of ${p.voters} voted for it.\n${w.mapsUrl}",
    ),
  );
}

/// Start a vote: pick 2 to 8 places (from [from], or all my saves) and a title.
Future<void> startVote(
  BuildContext context, {
  List<Place>? from,
  String? listName,
}) async {
  Haptics.tap();
  final poll = await showModalBottomSheet<Poll>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    showDragHandle: false,
    builder: (_) => _NewVoteSheet(from: from, listName: listName),
  );
  if (poll == null || !context.mounted) return;
  Haptics.celebrate();
  context.read<AppState>().refreshPolls().catchError((_) {});
  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => VoteScreen(pollId: poll.id, justMade: true),
    ),
  );
}

class _NewVoteSheet extends StatefulWidget {
  final List<Place>? from;
  final String? listName;
  const _NewVoteSheet({this.from, this.listName});
  @override
  State<_NewVoteSheet> createState() => _NewVoteSheetState();
}

class _NewVoteSheetState extends State<_NewVoteSheet> {
  static const maxPicks = 8;
  final title = TextEditingController();
  final query = TextEditingController();
  final picked = <int>[];
  bool titleTouched = false, busy = false;

  List<Place> get pool => widget.from ?? context.read<AppState>().places;

  @override
  void initState() {
    super.initState();
    // a small list comes pre-ticked; a big one starts empty
    final p = widget.from;
    if (p != null && p.length <= maxPicks) picked.addAll(p.map((e) => e.id));
    afterFrame(() => _retitle());
  }

  @override
  void dispose() {
    title.dispose();
    query.dispose();
    super.dispose();
  }

  void _retitle() {
    if (titleTouched || !mounted) return;
    final chosen = pool.where((p) => picked.contains(p.id)).toList();
    title.text = suggestedVoteTitle(chosen);
  }

  void _toggle(Place p) {
    setState(() {
      if (picked.contains(p.id)) {
        picked.remove(p.id);
        Haptics.select();
      } else if (picked.length >= maxPicks) {
        Haptics.warning();
        toast(context, 'Up to $maxPicks places, so the choice stays easy');
      } else {
        picked.add(p.id);
        Haptics.tick();
      }
    });
    _retitle();
  }

  Future<void> _create() async {
    if (picked.length < 2) return;
    setState(() => busy = true);
    final t = title.text.trim().isEmpty
        ? 'Where should we go?'
        : title.text.trim();
    final p = await guard(
      context,
      () => context.read<AppState>().api.createPoll(t, picked),
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (p != null) Navigator.pop(context, p);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final q = query.text.trim().toLowerCase();
    final shown = pool
        .where(
          (p) =>
              q.isEmpty ||
              p.name.toLowerCase().contains(q) ||
              p.city.toLowerCase().contains(q),
        )
        .toList();
    final mq = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
      child: Container(
        height: mq.size.height * 0.86,
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(32),
        ),
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.only(top: 10, bottom: 14),
              width: 42,
              height: 5,
              decoration: BoxDecoration(
                color: theme.hintColor.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      paperStamp(
                        '🗳️',
                        size: 52,
                        ink: nameColor('vote'),
                        tilt: -5,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text('Let friends pick', style: display(26)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Choose 2 to $maxPicks places. Everyone ticks the ones they like on a link, no app needed.',
                    style: TextStyle(
                      color: theme.hintColor,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: title,
                    maxLength: 80,
                    minLines: 1,
                    maxLines: 2,
                    textInputAction: TextInputAction.done,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) => titleTouched = true,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 17,
                    ),
                    decoration: InputDecoration(
                      counterText: '',
                      prefixIcon: const Icon(Icons.edit_rounded, size: 20),
                      filled: true,
                      hintText: 'Where should we go?',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  if (pool.length > 8) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: query,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        hintText: widget.listName == null
                            ? 'Search your saves'
                            : 'Search ${widget.listName}',
                        filled: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                ],
              ),
            ),
            Expanded(
              child: pool.isEmpty
                  ? const EmptyState(
                      emoji: '📍',
                      title: 'Nothing saved yet',
                      body: 'Save a few places first, then let friends pick.',
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 12),
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final p = shown[i];
                        final on = picked.contains(p.id);
                        return PlaceTile(
                          key: ValueKey('pick${p.id}'),
                          place: p,
                          onTap: () => _toggle(p),
                          trailing: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: on ? brandDeep : null,
                              borderRadius: BorderRadius.circular(14),
                              border: on
                                  ? null
                                  : Border.all(
                                      color: theme.hintColor.withValues(
                                        alpha: 0.5,
                                      ),
                                      width: 2,
                                    ),
                            ),
                            child: on
                                ? Center(
                                    child: Text(
                                      '${picked.indexOf(p.id) + 1}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 13,
                                      ),
                                    ),
                                  )
                                : null,
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(16, 8, 16, 12 + mq.padding.bottom),
              child: MainButton(
                label: picked.length < 2
                    ? 'Pick ${2 - picked.length} more'
                    : 'Make the vote · ${picked.length} places',
                icon: Icons.how_to_vote_rounded,
                busy: busy,
                onTap: picked.length < 2 ? null : _create,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ live results
class VoteScreen extends StatefulWidget {
  final int pollId;
  final bool justMade;
  const VoteScreen({super.key, required this.pollId, this.justMade = false});
  @override
  State<VoteScreen> createState() => _VoteScreenState();
}

class _VoteScreenState extends State<VoteScreen> {
  Poll? poll;
  String? error;
  Timer? timer;
  Set<int> mine = {};
  bool myDirty = false, closing = false;
  Timer? _send;
  int _sent = 0;
  final shareKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _load(first: true);
    timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (poll != null && !poll!.closed) _load();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    if (_send?.isActive ?? false) {
      _send!.cancel();
      // left before the last tick went out: it still counts
      _app.api
          .votePoll(widget.pollId, mine.toList())
          .then((_) => _app.refreshPolls())
          .catchError((_) {});
    }
    super.dispose();
  }

  late final AppState _app = context.read<AppState>();

  void _tick(PollOption o) {
    Haptics.tick();
    setState(() {
      mine.contains(o.idx) ? mine.remove(o.idx) : mine.add(o.idx);
      myDirty = true;
    });
    _send?.cancel();
    _send = Timer(const Duration(milliseconds: 550), _saveMine);
  }

  Future<void> _load({bool first = false}) async {
    try {
      final p = await _app.api.poll(widget.pollId);
      if (!mounted) return;
      final before = poll;
      setState(() {
        error = null;
        poll = p;
        if (!myDirty) mine = p.myPicks.toSet();
      });
      // a new voter arriving gets a little knock
      if (before != null && p.voters > before.voters) {
        Haptics.drops(math.min(p.voters - before.voters, 3));
      }
      if (first && widget.justMade) {
        afterFrame(() {
          final c = shareKey.currentContext;
          if (c != null && mounted) shareVote(c, p);
        });
      }
    } catch (e) {
      if (!mounted) return;
      final gone = e is ApiException && e.status == 404;
      // a missed refresh is quiet: the next one is four seconds away
      if (poll != null && !gone) return;
      if (gone) timer?.cancel();
      setState(() {
        poll = null;
        error = gone ? 'This vote was deleted.' : friendlyError(e);
      });
    }
  }

  Future<void> _saveMine() async {
    final turn = ++_sent;
    final p = await guard(
      context,
      () => _app.api.votePoll(widget.pollId, mine.toList()),
    );
    if (!mounted || turn != _sent || (_send?.isActive ?? false)) return;
    setState(() {
      myDirty = false;
      if (p != null) {
        poll = p;
      } else {
        mine = poll?.myPicks.toSet() ?? {}; // it didn't go through
      }
    });
    // the card under Lists counts it too
    if (p != null) _app.refreshPolls().catchError((_) {});
  }

  Future<void> _close() async {
    final p = poll!;
    final lead = p.leading;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Close the vote?'),
        content: Text(
          lead == null
              ? 'Nobody has voted yet. Closing now ends it without a winner.'
              : '${lead.name} wins with ${lead.votes} ${lead.votes == 1 ? 'vote' : 'votes'}. Nobody can vote after this.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Keep it open'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Close the vote'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => closing = true);
    final done = await guard(
      context,
      () => context.read<AppState>().api.closePoll(widget.pollId),
    );
    if (!mounted) return;
    setState(() {
      closing = false;
      if (done != null) poll = done;
    });
    if (done != null) {
      Haptics.celebrate();
      context.read<AppState>().refreshPolls().catchError((_) {});
    }
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete this vote?'),
        content: const Text(
          'The link stops working for everyone. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final s = context.read<AppState>();
    final done = await guard(
      context,
      () => s.api.deletePoll(widget.pollId).then((_) => true),
    );
    if (done == true && mounted) {
      Haptics.thud();
      s.refreshPolls().catchError((_) {});
      if (mounted) Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = poll;
    final g = nameColor(p?.code ?? 'vote');
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        actions: [
          if (p != null)
            PopupMenuButton<String>(
              tooltip: 'More',
              onSelected: (v) => v == 'delete'
                  ? _delete()
                  : showReport(
                      context,
                      Reported.vote,
                      p.id,
                      what: 'the names in this vote',
                    ),
              itemBuilder: (_) => [
                // anyone with the link can type a name
                if (p.names.isNotEmpty)
                  menuItem(
                    context,
                    'report',
                    Icons.flag_rounded,
                    'Report a name',
                  ),
                menuItem(
                  context,
                  'delete',
                  Icons.delete_rounded,
                  'Delete vote',
                  danger: true,
                ),
              ],
            ),
        ],
      ),
      body: p == null
          ? Center(
              child: error == null
                  ? const CircularProgressIndicator(strokeWidth: 2.4)
                  : EmptyState(
                      emoji: '🗳️',
                      title: error!,
                      body: 'You can start a new one from any list.',
                      action: error == 'This vote was deleted.'
                          ? null
                          : SoftHug(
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
            )
          : ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                30 + MediaQuery.of(context).padding.bottom,
              ),
              children: [
                // header card
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
                  decoration: BoxDecoration(
                    color: g,
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.12),
                        blurRadius: 24,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            p.closed ? '🎉' : '🗳️',
                            style: const TextStyle(fontSize: 26),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              p.closed
                                  ? 'Voting closed'
                                  : p.voters == 0
                                  ? 'Waiting for votes'
                                  : '${p.voters} ${p.voters == 1 ? 'person has' : 'people have'} voted',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.92),
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          if (!p.closed) const _LiveDot(),
                        ],
                      ),
                      const SizedBox(height: 10),
                      WholeWords(
                        child: Text(
                          p.title,
                          style: display(30, color: Colors.white),
                        ),
                      ),
                      if (p.names.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          p.names.join(', '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.85),
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      if (!p.closed)
                        Builder(
                          key: shareKey,
                          builder: (bc) => _WhitePill(
                            icon: Icons.ios_share_rounded,
                            label: 'Send the vote link',
                            color: g,
                            onTap: () => shareVote(bc, p),
                          ),
                        )
                      else if (p.winning != null)
                        Builder(
                          builder: (bc) => _WhitePill(
                            icon: Icons.campaign_rounded,
                            label: 'Tell everyone',
                            color: g,
                            onTap: () => shareWinner(bc, p),
                          ),
                        ),
                    ],
                  ),
                ),
                if (p.closed && p.winning != null) ...[
                  const SizedBox(height: 14),
                  FadeSlideIn(
                    child: _WinnerCard(option: p.winning!, voters: p.voters),
                  ),
                ],
                const SizedBox(height: 18),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text(
                    p.closed ? 'Final count' : 'Tap the places you would go to',
                    style: TextStyle(
                      color: theme.hintColor,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  ),
                ),
                for (final o in p.options)
                  _OptionRow(
                    option: o,
                    max: math.max(1, p.topVotes),
                    leading: p.leader == o.idx && o.votes > 0,
                    picked: mine.contains(o.idx),
                    closed: p.closed,
                    onTap: () => _tick(o),
                  ),
                if (!p.closed) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 2, 4, 14),
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: Row(
                        key: ValueKey('$myDirty${mine.isEmpty}'),
                        children: [
                          Icon(
                            myDirty
                                ? Icons.more_horiz_rounded
                                : mine.isEmpty
                                ? Icons.touch_app_rounded
                                : Icons.check_circle_rounded,
                            size: 17,
                            color: mine.isEmpty || myDirty
                                ? theme.hintColor
                                : theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              myDirty
                                  ? 'Saving your votes'
                                  : mine.isEmpty
                                  ? "You haven't voted yet"
                                  : 'Your votes are in',
                              style: TextStyle(
                                color: theme.hintColor,
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  SoftButton(
                    label: closing ? 'Closing…' : 'Close the vote',
                    icon: Icons.flag_rounded,
                    height: 50,
                    onTap: closing ? null : _close,
                  ),
                  const SizedBox(height: 10),
                  Center(
                    child: Text(
                      'Closes by itself ${_closesIn(p.closesAt)}',
                      style: TextStyle(
                        color: theme.hintColor,
                        fontWeight: FontWeight.w600,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ],
            ),
    );
  }

  static String _closesIn(double at) {
    final d = DateTime.fromMillisecondsSinceEpoch(
      (at * 1000).round(),
    ).difference(DateTime.now());
    final hours = (d.inMinutes / 60).ceil();
    if (hours <= 1) return 'within the hour';
    if (hours < 24) return 'in ${hours}h';
    final days = (hours / 24).round();
    return 'in $days ${days == 1 ? 'day' : 'days'}';
  }
}

class _LiveDot extends StatefulWidget {
  const _LiveDot();
  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (calm(context)) {
      c.value = 1; // a plain dot
    } else if (!c.isAnimating) {
      c.repeat();
    }
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      AnimatedBuilder(
        animation: c,
        builder: (_, _) => Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Colors.white.withValues(alpha: 0.7 * (1 - c.value)),
                blurRadius: 0,
                spreadRadius: 7 * c.value,
              ),
            ],
          ),
        ),
      ),
      const SizedBox(width: 7),
      const Text(
        'LIVE',
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w900,
          fontSize: 11.5,
          letterSpacing: 1,
        ),
      ),
    ],
  );
}

class _WhitePill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  const _WhitePill({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 8),
          Flexible(
            child: WholeWords(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w800,
                  fontSize: 15.5,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _OptionRow extends StatelessWidget {
  final PollOption option;
  final int max;
  final bool leading, picked, closed;
  final VoidCallback onTap;
  const _OptionRow({
    required this.option,
    required this.max,
    required this.leading,
    required this.picked,
    required this.closed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final o = option;
    final c = typeColor(o.type);
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Pressable(
        onTap: closed ? null : onTap,
        selected: closed ? null : picked,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.55,
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: picked ? theme.colorScheme.primary : Colors.transparent,
              width: 2,
            ),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: o.votes / max),
                    duration: const Duration(milliseconds: 650),
                    curve: Curves.easeOutCubic,
                    builder: (_, v, _) => FractionallySizedBox(
                      widthFactor: v.clamp(0.0, 1.0),
                      heightFactor: 1,
                      child: Container(
                        color: c.withValues(alpha: leading ? 0.26 : 0.14),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                child: Row(
                  children: [
                    Stamp.type(
                      context,
                      type: o.type,
                      emoji: o.emoji,
                      size: 50,
                      tilt: stampTilt(o.idx * 5 + 2, max: 4),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: WholeWords(
                                  child: Text(
                                    o.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 15.5,
                                    ),
                                  ),
                                ),
                              ),
                              if (leading) ...[
                                const SizedBox(width: 6),
                                Text(
                                  closed ? '🏆' : '👑',
                                  style: const TextStyle(fontSize: 15),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            o.who.isEmpty
                                ? (o.city.isEmpty ? 'No votes yet' : o.city)
                                : o.who.join(', '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: theme.hintColor,
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      transitionBuilder: (w, a) =>
                          ScaleTransition(scale: a, child: w),
                      child: Text(
                        '${o.votes}',
                        key: ValueKey(o.votes),
                        style: display(22, weight: FontWeight.w800),
                      ),
                    ),
                    if (!closed) ...[
                      const SizedBox(width: 10),
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: picked ? brandDeep : null,
                          borderRadius: BorderRadius.circular(13),
                          border: picked
                              ? null
                              : Border.all(
                                  color: theme.hintColor.withValues(alpha: 0.5),
                                  width: 2,
                                ),
                        ),
                        child: picked
                            ? const Icon(
                                Icons.check_rounded,
                                size: 18,
                                color: Colors.white,
                              )
                            : null,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WinnerCard extends StatelessWidget {
  final PollOption option;
  final int voters;
  const _WinnerCard({required this.option, required this.voters});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: brand.withValues(alpha: 0.4), width: 2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Row(
        children: [
          Floaty(
            lift: 5,
            child: Stamp.type(
              context,
              type: option.type,
              emoji: option.emoji,
              size: 78,
              tilt: -5,
              elevation: 3,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "We're going to",
                  style: TextStyle(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
                WholeWords(
                  child: Text(
                    option.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: display(24),
                  ),
                ),
                Text(
                  '${option.votes} of $voters ${voters == 1 ? 'vote' : 'votes'}${option.city.isEmpty ? '' : ' · ${option.city}'}',
                  style: TextStyle(
                    color: theme.hintColor,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          IconButton.filledTonal(
            tooltip: 'Open in Maps',
            onPressed: () => openUrl(context, option.mapsUrl),
            icon: const Icon(Icons.directions_rounded),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ the votes row on the Lists tab
class VotesStrip extends StatelessWidget {
  final List<Poll> polls;
  const VotesStrip({super.key, required this.polls});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: 74 + wordsRoom(context, 58),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        children: [
          Pressable(
            onTap: () => startVote(context),
            child: Container(
              width: 128,
              margin: const EdgeInsets.only(right: 10),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: brand.withValues(alpha: 0.5),
                  width: 2,
                ),
                color: brand.withValues(alpha: 0.07),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    '🗳️',
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(fontSize: 24),
                  ),
                  Text(
                    'Where should we go?',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13.5,
                      color: theme.colorScheme.onSurface,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          for (final p in polls.take(10))
            Pressable(
              onTap: () {
                Haptics.tap();
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => VoteScreen(pollId: p.id)),
                );
              },
              child: Container(
                width: math.min(wordsRoom(context, 190), 270),
                margin: const EdgeInsets.only(right: 10),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: nameColor(p.code),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Text(
                          p.closed ? '🎉' : '🗳️',
                          textScaler: TextScaler.noScaling,
                          style: const TextStyle(fontSize: 18),
                        ),
                        const Spacer(),
                        Text(
                          p.closed ? 'Done' : '${p.voters} voted',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    WholeWords(
                      child: Text(
                        p.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                          height: 1.15,
                        ),
                      ),
                    ),
                    Text(
                      p.closed
                          ? (p.winning == null
                                ? 'No winner'
                                : 'Going to ${p.winning!.name}')
                          : (p.leading == null
                                ? '${p.options.length} places'
                                : 'Ahead: ${p.leading!.name}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.9),
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
