import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../map_pins.dart';
import '../map_tiles.dart';
import '../models.dart';
import '../plan.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'collections.dart';
import 'place_sheet.dart';

/// Opens a list's plan. A list without one is planned first: how many days, and from when.
Future<void> openPlan(BuildContext context, Collection list) async {
  var col = list;
  if (col.plan == null) {
    final trip = await showTripSetup(context, places: col.items.length);
    if (trip == null || !context.mounted) return;
    final made = await guard(
      context,
      () => context.read<AppState>().api.savePlan(
        col.id,
        days: trip.days,
        start: trip.start,
        stops: [
          for (final d in spreadOverDays(col.items, trip.days))
            [for (final p in d) p.id],
        ],
      ),
    );
    if (made == null || !context.mounted) return;
    Haptics.celebrate();
    col = made;
  }
  await Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) =>
          PlanScreen(id: col.id, list: col.items.isEmpty ? null : col),
    ),
  );
}

/// How long the trip is, and when it starts. The date is optional: "4 days in Goa, some time" is a plan too.
Future<TripPlan?> showTripSetup(
  BuildContext context, {
  required int places,
  TripPlan? now,
}) => showModalBottomSheet<TripPlan>(
  context: context,
  isScrollControlled: true,
  builder: (_) => _TripSetup(places: places, now: now),
);

class _TripSetup extends StatefulWidget {
  final int places;
  final TripPlan? now;
  const _TripSetup({required this.places, this.now});
  @override
  State<_TripSetup> createState() => _TripSetupState();
}

class _TripSetupState extends State<_TripSetup> {
  static const _most = 30; // the server's limit
  late int days = widget.now?.days ?? daysFor(widget.places);
  late DateTime? start = widget.now?.start;

  void _set(int n) {
    Haptics.select();
    setState(() => days = n);
  }

  Future<void> _pick() async {
    Haptics.tap();
    final today = DateUtils.dateOnly(DateTime.now());
    final d = await showDatePicker(
      context: context,
      initialDate: start ?? today,
      firstDate: start != null && start!.isBefore(today) ? start! : today,
      lastDate: DateTime(today.year + 3, 12, 31),
      helpText: 'First day of the trip',
    );
    if (d != null && mounted) setState(() => start = d);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final each = (widget.places / days).round();
    Widget step(IconData icon, String label, VoidCallback? go) => Pressable(
      onTap: go,
      label: label,
      child: Opacity(
        opacity: go == null ? 0.35 : 1,
        child: Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: theme.colorScheme.surfaceContainerHighest,
          ),
          child: Icon(icon, color: theme.colorScheme.onSurface),
        ),
      ),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('How long is the trip?', style: display(24)),
            const SizedBox(height: 20),
            Row(
              children: [
                step(
                  Icons.remove_rounded,
                  'One day less',
                  days > 1 ? () => _set(days - 1) : null,
                ),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      transitionBuilder: (w, a) =>
                          ScaleTransition(scale: a, child: w),
                      child: FittedBox(
                        key: ValueKey(days),
                        fit: BoxFit.scaleDown,
                        child: Text(
                          days == 1 ? '1 day' : '$days days',
                          style: display(38, weight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ),
                ),
                step(
                  Icons.add_rounded,
                  'One day more',
                  days < _most ? () => _set(days + 1) : null,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              each < 1
                  ? 'More days than places: some stay free'
                  : 'About $each ${each == 1 ? 'place' : 'places'} a day',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: theme.hintColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: SoftButton(
                    label: start == null
                        ? 'Add a start date'
                        : 'Starts ${shortDay(start!)}',
                    icon: Icons.event_rounded,
                    onTap: _pick,
                  ),
                ),
                if (start != null)
                  IconButton(
                    tooltip: 'No date yet',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () {
                      Haptics.select();
                      setState(() => start = null);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            MainButton(
              label: widget.now == null ? 'Plan it' : 'Save',
              icon: widget.now == null
                  ? Icons.route_rounded
                  : Icons.check_rounded,
              onTap: () =>
                  Navigator.pop(context, TripPlan(days: days, start: start)),
            ),
            if (widget.now == null) ...[
              const SizedBox(height: 12),
              Text(
                'Places near each other go on the same day. You can move anything afterwards.',
                textAlign: TextAlign.center,
                style: TextStyle(color: theme.hintColor, height: 1.4),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A list as a trip, one day at a time: where to go, in what order, and how far it is in between.
class PlanScreen extends StatefulWidget {
  final int id;
  final Collection? list; // when it is already here, places and all
  const PlanScreen({super.key, required this.id, this.list});
  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  Collection? c;
  List<List<int>> _days = [[]]; // place ids
  DateTime? _start;
  int _rev = 0;
  int _on = 0; // the day shown, from 0
  String? error;

  bool _sending = false, _again = false;
  bool _dragging = false;
  Timer? _watch;
  final _chips = <int, GlobalKey>{};

  Api get _api => context.read<AppState>().api;

  @override
  void initState() {
    super.initState();
    final col = widget.list;
    col?.plan == null ? _load() : _show(col!);
    _openToday();
    _watch = Timer.periodic(const Duration(seconds: 15), (_) => _peek());
  }

  @override
  void dispose() {
    _watch?.cancel();
    super.dispose();
  }

  /// On the trip, it opens on today.
  void _openToday() {
    if (c?.plan == null) return;
    final today = tripDay(c!.plan!, DateTime.now());
    if (today >= 1 && today <= _days.length) _on = today - 1;
  }

  void _show(Collection col) {
    final plan = col.plan!;
    c = col;
    _days = [
      for (final d in plan.stops) [...d],
    ];
    if (_days.isEmpty) _days = [[]];
    _start = plan.start;
    _rev = plan.rev;
    _on = _on.clamp(0, _days.length - 1);
  }

  Future<void> _load() async {
    try {
      final col = await _api.collection(widget.id);
      if (!mounted) return;
      if (col.plan == null) return _stopped();
      final first = c == null;
      setState(() {
        _show(col);
        if (first) _openToday();
        error = null;
      });
    } catch (e) {
      if (!mounted) return;
      if (c == null) {
        setState(() => error = friendlyError(e));
      } else {
        toast(context, friendlyError(e), kind: ToastKind.bad);
      }
    }
  }

  void _stopped() {
    toast(context, 'This list is no longer planned by day');
    if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
  }

  /// In a shared list, what the others change shows up by itself.
  Future<void> _peek() async {
    if ((c?.members.length ?? 0) < 2 || _sending || _dragging) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return;
    final was = _rev;
    try {
      final col = await _api.collection(widget.id);
      if (!mounted || _sending || _dragging || _rev != was) return;
      col.plan == null ? _stopped() : setState(() => _show(col));
    } catch (_) {} // the next look will do
  }

  // ---------------------------------------------------------------- changing it
  /// Shows the change at once and sends it on. Changes made while one is on its way go together in the next.
  void _change(List<List<int>> days, {DateTime? Function()? start}) {
    setState(() {
      _days = days;
      if (start != null) _start = start();
      _on = _on.clamp(0, _days.length - 1);
    });
    _save();
  }

  Future<void> _save() async {
    if (_sending) {
      _again = true;
      return;
    }
    _sending = true;
    final api = _api;
    try {
      do {
        _again = false;
        final col = await api.savePlan(
          widget.id,
          days: _days.length,
          start: _start,
          stops: _days,
          rev: _rev,
        );
        _rev = col.plan!.rev;
        c = col;
      } while (_again); // even if they left the screen meanwhile
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.status == 409) {
        await _catchUp(api, e.message);
      } else {
        Haptics.error();
        toast(context, friendlyError(e), kind: ToastKind.bad);
        setState(() => _show(c!)); // what you see is what is saved
      }
    } finally {
      _sending = false;
    }
  }

  /// The server has a newer plan. Often it is our own, saved just before the connection dropped: then say nothing.
  Future<void> _catchUp(Api api, String why) async {
    try {
      final col = await api.collection(widget.id);
      if (!mounted) return;
      if (col.plan == null) return _stopped();
      final ours =
          '${col.plan!.stops}' == '$_days' && col.plan!.start == _start;
      if (!ours) {
        Haptics.warning();
        toast(context, why);
      }
      setState(() => _show(col));
    } catch (_) {
      if (mounted) setState(() => _show(c!));
    }
  }

  List<List<int>> get _copy => [
    for (final d in _days) [...d],
  ];

  Map<int, Place> get _by => {for (final p in c!.items) p.id: p};
  List<Place> _places(List<int> ids) {
    final by = _by;
    return [for (final id in ids) ?by[id]];
  }

  void _reorder(int from, int to) {
    if (from == to) return;
    Haptics.pop();
    final days = _copy;
    days[_on].insert(to, days[_on].removeAt(from));
    _change(days);
  }

  /// To another day, where it fits best there; or off the plan ([to] is null).
  void _move(Place p, int? to) {
    Haptics.pop();
    final was = _copy, days = _copy;
    for (final d in days) {
      d.remove(p.id);
    }
    if (to != null) {
      days[to].insert(slotFor(_places(days[to]), p).$1, p.id);
    }
    _change(days);
    Toasts.show(
      to == null
          ? 'Took ${p.name} off the plan'
          : '${p.name} is on Day ${to + 1}',
      action: 'Undo',
      onAction: () {
        if (mounted) _change(was);
      },
    );
  }

  void _add(Place p) {
    Haptics.success();
    final days = _copy;
    days[_on].insert(slotFor(_places(days[_on]), p).$1, p.id);
    _change(days);
  }

  void _fitAll(List<Place> loose) {
    Haptics.celebrate();
    final was = _copy;
    final days = fitIn([for (final d in _days) _places(d)], loose);
    _change([
      for (final d in days) [for (final p in d) p.id],
    ]);
    Toasts.show(
      'Each one went next to what is close by',
      action: 'Undo',
      onAction: () {
        if (mounted) _change(was);
      },
    );
  }

  void _best() {
    final now = _places(_days[_on]);
    final best = bestOrder(now);
    if (dayMetres(best) >= dayMetres(now) - 50) {
      Haptics.knock();
      toast(context, 'This is already the short way round');
      return;
    }
    Haptics.success();
    final was = _copy, days = _copy;
    days[_on] = [for (final p in best) p.id];
    _change(days);
    Toasts.show(
      'That saves about ${roughKm(dayMetres(now) - dayMetres(best))}',
      kind: ToastKind.good,
      action: 'Undo',
      onAction: () {
        if (mounted) _change(was);
      },
    );
  }

  void _addDay() {
    Haptics.success();
    final days = _copy..add([]);
    _on = days.length - 1;
    _change(days);
    _showChip();
  }

  Future<void> _edit() async {
    final t = await showTripSetup(
      context,
      places: c!.items.length,
      now: TripPlan(days: _days.length, start: _start),
    );
    if (t == null || !mounted) return;
    final days = _copy;
    while (days.length < t.days) {
      days.add([]);
    }
    // places from days that are gone wait under "Not on a day yet"
    _change(days.take(t.days).toList(), start: () => t.start);
    Haptics.success();
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'edit':
        return _edit();
      case 'again':
        final was = _copy;
        Haptics.celebrate();
        _change([
          for (final d in spreadOverDays(c!.items, _days.length))
            [for (final p in d) p.id],
        ]);
        Toasts.show(
          'Planned again from scratch',
          action: 'Undo',
          onAction: () {
            if (mounted) _change(was);
          },
        );
      case 'less':
        final was = _copy, gone = _on + 1;
        Haptics.thud();
        _change(_copy..removeAt(_on));
        Toasts.show(
          'Took out Day $gone',
          action: 'Undo',
          onAction: () {
            if (mounted) _change(was);
          },
        );
      case 'stop':
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Stop planning this list?'),
            content: Text(
              c!.members.length > 1
                  ? 'The days and the order go, for everyone in the list. The places stay.'
                  : 'The days and the order go. The places stay in the list.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFC02F3A),
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Stop planning'),
              ),
            ],
          ),
        );
        if (ok != true || !mounted) return;
        final done = await guard(context, () => _api.clearPlan(widget.id));
        if (done == null || !mounted) return;
        Haptics.thud();
        context.read<AppState>().refreshCollections().catchError((_) {});
        Navigator.pop(context);
    }
  }

  // ---------------------------------------------------------------- looking at it
  void _goTo(int day) {
    if (day == _on || day < 0 || day >= _days.length) return;
    Haptics.select();
    setState(() => _on = day);
    _showChip();
  }

  void _showChip() => afterFrame(() {
    final chip = _chips[_on]?.currentContext;
    if (chip != null && chip.mounted) {
      Scrollable.ensureVisible(
        chip,
        alignment: 0.5,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
  });

  void _open(Place p) {
    Haptics.tap();
    showPlaceSheet(context, p.id).then((_) {
      if (mounted && !_sending) _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final col = c;
    if (col == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: error == null
              ? const CircularProgressIndicator(color: brand)
              : EmptyState(
                  emoji: '📡',
                  title: "Couldn't open this plan",
                  body: error!,
                  action: SoftButton(
                    label: 'Try again',
                    icon: Icons.refresh_rounded,
                    onTap: () {
                      setState(() => error = null);
                      _load();
                    },
                  ),
                ),
        ),
      );
    }
    final theme = Theme.of(context);
    final g = listColor(col.id, col.tone);
    final today = _places(_days[_on]);
    final on = {for (final d in _days) ...d};
    final loose = [
      for (final p in col.items)
        if (!on.contains(p.id)) p,
    ];
    final trip = TripPlan(days: _days.length, start: _start);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: g,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        systemOverlayStyle: SystemUiOverlayStyle.light, // deep, day and night
        title: Text(
          '${col.displayEmoji} ${col.title}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: display(20, color: Colors.white, weight: FontWeight.w800),
        ),
        actions: [
          if (col.isOwner)
            IconButton(
              tooltip: 'Send the plan to friends',
              icon: const Icon(Icons.ios_share_rounded),
              onPressed: () => inviteToList(context, col),
            ),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: _menu,
            itemBuilder: (_) => [
              menuItem(
                context,
                'edit',
                Icons.event_rounded,
                'Change days or dates',
              ),
              menuItem(
                context,
                'again',
                Icons.shuffle_rounded,
                'Plan it again for me',
              ),
              if (_days.length > 1)
                menuItem(
                  context,
                  'less',
                  Icons.event_busy_rounded,
                  'Take out Day ${_on + 1}',
                ),
              menuItem(
                context,
                'stop',
                Icons.close_rounded,
                'Stop planning',
                danger: true,
              ),
            ],
          ),
        ],
      ),
      body: GestureDetector(
        // a sideways flick turns the day, like a page
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          if (v.abs() > 350) _goTo(_on + (v < 0 ? 1 : -1));
        },
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: _Header(
                color: g,
                trip: trip,
                planned: col.items.length - loose.length,
                places: col.items.length,
                onDates: _edit,
              ),
            ),
            PinnedHeaderSliver(
              child: ColoredBox(
                color: theme.scaffoldBackgroundColor,
                child: SizedBox(
                  height: 32 + wordsRoom(context, 42),
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 10, 6, 8),
                    children: [
                      for (var i = 0; i < _days.length; i++)
                        _DayChip(
                          key: _chips.putIfAbsent(i, GlobalKey.new),
                          name: 'Day ${i + 1}',
                          under: _start == null
                              ? _stops(_days[i].length)
                              : tripDay(trip, DateTime.now()) == i + 1
                              ? 'Today'
                              : shortDay(dayOf(_start!, i + 1)),
                          color: g,
                          selected: i == _on,
                          onTap: () => _goTo(i),
                        ),
                      if (_days.length < 30)
                        _DayChip(
                          name: '+',
                          under: 'Add a day',
                          color: g,
                          selected: false,
                          onTap: _addDay,
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (today.any((p) => p.hasLocation))
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                  child: DayMap(stops: today, color: g, onTap: _open),
                ),
              ),
            SliverToBoxAdapter(
              child: today.isEmpty
                  ? EmptyState(
                      emoji: '🕊️',
                      title: 'A free day',
                      body: loose.isEmpty
                          ? 'Move a place here from another day, or leave it open.'
                          : 'Add a place from below, or leave it open.',
                    )
                  : _DaySummary(
                      stops: today,
                      onRoute: () => openRoute(context, today),
                      onBest: today.where((p) => p.hasLocation).length > 2
                          ? _best
                          : null,
                    ),
            ),
            SliverReorderableList(
              itemCount: today.length,
              onReorderStart: (_) {
                Haptics.thud();
                setState(() => _dragging = true);
              },
              onReorderEnd: (_) {
                if (mounted) setState(() => _dragging = false);
              },
              onReorderItem: _reorder,
              proxyDecorator: (child, _, a) => ScaleTransition(
                scale: Tween(begin: 1.0, end: 1.03).animate(a),
                child: Material(type: MaterialType.transparency, child: child),
              ),
              itemBuilder: (_, i) => _Stop(
                key: ValueKey('stop-${today[i].id}'),
                index: i,
                place: today[i],
                next: i + 1 < today.length ? today[i + 1] : null,
                color: g,
                quiet: _dragging,
                days: _days.length,
                on: _on,
                start: _start,
                onOpen: () => _open(today[i]),
                onMove: (to) => _move(today[i], to),
              ),
            ),
            if (loose.isNotEmpty) ...[
              const SliverToBoxAdapter(child: SectionLabel('Not on a day yet')),
              if (loose.where((p) => p.hasLocation).length > 1)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: SoftButton(
                      label: 'Fit them in for me',
                      icon: Icons.playlist_add_check_rounded,
                      height: 48,
                      onTap: () => _fitAll(loose),
                    ),
                  ),
                ),
              SliverList.builder(
                itemCount: loose.length,
                itemBuilder: (_, i) => PlaceTile(
                  key: ValueKey('loose-${loose[i].id}'),
                  place: loose[i],
                  onTap: () => _open(loose[i]),
                  trailing: IconButton(
                    icon: Icon(
                      Icons.add_circle_rounded,
                      color: theme.colorScheme.primary,
                      size: 28,
                    ),
                    tooltip: 'Put ${loose[i].name} on Day ${_on + 1}',
                    onPressed: () => _add(loose[i]),
                  ),
                ),
              ),
            ],
            SliverToBoxAdapter(
              child: SizedBox(
                height: 32 + MediaQuery.paddingOf(context).bottom,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _stops(int n) => n == 0
    ? 'Free'
    : n == 1
    ? '1 stop'
    : '$n stops';

/// The top of the plan: when, how long, and how much of the list has found its day.
class _Header extends StatelessWidget {
  final Color color;
  final TripPlan trip;
  final int planned, places;
  final VoidCallback onDates;
  const _Header({
    required this.color,
    required this.trip,
    required this.planned,
    required this.places,
    required this.onDates,
  });

  @override
  Widget build(BuildContext context) {
    final away = countdown(trip, DateTime.now());
    final length = trip.days == 1 ? '1 day' : '${trip.days} days';
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 20),
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 18,
            runSpacing: 14,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              WholeWords(
                child: Text(
                  trip.start == null ? length : tripDates(trip),
                  style: display(
                    32,
                    color: Colors.white,
                    weight: FontWeight.w800,
                  ),
                ),
              ),
              if (away != null)
                MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.35,
                  child: RubberStamp(
                    text: away.toUpperCase(),
                    color: Colors.white,
                    animate: true,
                  ),
                )
              else if (trip.start == null)
                Pressable(
                  onTap: onDates,
                  label: 'Add dates',
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.event_rounded,
                          size: 18,
                          color: Colors.white,
                        ),
                        SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            'Add dates',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: places == 0 ? 0 : planned / places,
              minHeight: 6,
              color: Colors.white,
              backgroundColor: Colors.white.withValues(alpha: 0.28),
            ),
          ),
          const SizedBox(height: 9),
          Text(
            [
              if (trip.start != null) length,
              planned == places
                  ? 'every place has its day'
                  : '$planned of $places places planned',
            ].join(' · '),
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.95),
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}

class _DayChip extends StatelessWidget {
  final String name, under;
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  const _DayChip({
    super.key,
    required this.name,
    required this.under,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = selected ? Colors.white : theme.colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(right: 9),
      child: Pressable(
        onTap: onTap,
        selected: selected,
        label: name == '+' ? under : '$name, $under',
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          constraints: const BoxConstraints(minWidth: 74),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? color : theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                name,
                style: display(16, weight: FontWeight.w800, color: fg),
              ),
              const SizedBox(height: 2),
              Text(
                under,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? Colors.white.withValues(alpha: 0.95)
                      : theme.hintColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How far the day goes, the route to follow, and a shorter one if there is one.
class _DaySummary extends StatelessWidget {
  final List<Place> stops;
  final VoidCallback onRoute;
  final VoidCallback? onBest;
  const _DaySummary({
    required this.stops,
    required this.onRoute,
    required this.onBest,
  });

  @override
  Widget build(BuildContext context) {
    final far = dayMetres(stops);
    final on = stops.where((p) => p.hasLocation).length;
    final route = MainButton(
      label: on == 1 ? 'Directions' : 'Open route',
      icon: Icons.directions_rounded,
      height: 50,
      onTap: onRoute,
    );
    final best = SoftButton(
      label: 'Best order',
      icon: Icons.route_rounded,
      height: 50,
      onTap: onBest,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            [
              _stops(stops.length),
              if (far > 100) 'about ${roughKm(far)} in all',
            ].join(' · '),
            style: TextStyle(
              color: Theme.of(context).hintColor,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          if (on > 0)
            bigText(context) || onBest == null
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      route,
                      if (onBest != null) ...[const SizedBox(height: 10), best],
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: route),
                      const SizedBox(width: 10),
                      Expanded(child: best),
                    ],
                  ),
        ],
      ),
    );
  }
}

/// One stop: its number on its stamp, what it is, and under it the way to the next one.
class _Stop extends StatelessWidget {
  final int index, days, on;
  final Place place;
  final Place? next;
  final Color color;
  final bool
  quiet; // something is being dragged: the ways in between would be wrong
  final DateTime? start;
  final VoidCallback onOpen;
  final ValueChanged<int?> onMove;
  const _Stop({
    super.key,
    required this.index,
    required this.place,
    required this.next,
    required this.color,
    required this.quiet,
    required this.days,
    required this.on,
    required this.start,
    required this.onOpen,
    required this.onMove,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final leg = next == null ? null : metresApart(place, next!);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Pressable(
                  onTap: onOpen,
                  scale: 0.985,
                  label: 'Stop ${index + 1}: ${place.name}, ${place.line}',
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 60,
                          height: 58,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned(
                                left: 6,
                                top: 4,
                                child: PlaceStamp(
                                  place,
                                  tilt: stampTilt(place.id, max: 3),
                                ),
                              ),
                              Positioned(
                                left: 0,
                                top: 0,
                                child: NumberDot(index + 1, color: color),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              WholeWords(
                                child: Text(
                                  place.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    height: 1.2,
                                    fontSize: 15.5,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                place.shortLine.toUpperCase(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tagStyle(context, size: 10.5),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              PopupMenuButton<int>(
                tooltip: 'Move ${place.name}',
                icon: Icon(Icons.more_vert_rounded, color: theme.hintColor),
                onSelected: (d) => onMove(d < 0 ? null : d),
                itemBuilder: (_) => [
                  for (var d = 0; d < days; d++)
                    if (d != on)
                      PopupMenuItem(
                        value: d,
                        child: Text(
                          start == null
                              ? 'Move to Day ${d + 1}'
                              : 'Move to Day ${d + 1} · ${shortDay(dayOf(start!, d + 1))}',
                        ),
                      ),
                  const PopupMenuItem(value: -1, child: Text('Not on a day')),
                ],
              ),
              ReorderableDragStartListener(
                index: index,
                child: Semantics(
                  label: 'Drag to change the order',
                  child: SizedBox(
                    width: 40,
                    height: 52,
                    child: Icon(
                      Icons.drag_handle_rounded,
                      color: theme.hintColor,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (next != null)
            AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: quiet ? 0 : 1,
              child: Row(
                children: [
                  SizedBox(
                    width: 64,
                    height: 34,
                    child: CustomPaint(
                      painter: _Steps(theme.hintColor.withValues(alpha: 0.6)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (leg != null)
                    Expanded(
                      child: Pressable(
                        onTap: quiet
                            ? null
                            : () =>
                                  openUrl(context, googleRoute([place, next!])),
                        label:
                            '${legLabel(leg)} to ${next!.name}. Opens directions',
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 40),
                          child: Row(
                            children: [
                              Icon(
                                isWalk(leg)
                                    ? Icons.directions_walk_rounded
                                    : Icons.directions_car_rounded,
                                size: 16,
                                color: theme.hintColor,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  legLabel(leg),
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: theme.hintColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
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

/// A short dotted line down from one stamp to the next.
class _Steps extends CustomPainter {
  final Color color;
  const _Steps(this.color);
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()..color = color;
    for (double y = 3; y < s.height; y += 7) {
      canvas.drawCircle(Offset(s.width / 2, y), 1.6, p);
    }
  }

  @override
  bool shouldRepaint(_Steps old) => old.color != color;
}

/// A stop's number, on the list's colour.
class NumberDot extends StatelessWidget {
  final int n;
  final Color color;
  final double size;
  const NumberDot(this.n, {super.key, required this.color, this.size = 24});

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 2),
    ),
    child: Text(
      '$n',
      textScaler: TextScaler.noScaling,
      style: TextStyle(
        color: Colors.white,
        fontSize: size * (n > 9 ? 0.42 : 0.5),
        height: 1.1,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}

/// A day on the map: its stops as numbered stamps, joined by a dotted line in the order you'd go.
class DayMap extends StatefulWidget {
  final List<Place> stops;
  final Color color;
  final ValueChanged<Place> onTap;
  const DayMap({
    super.key,
    required this.stops,
    required this.color,
    required this.onTap,
  });
  @override
  State<DayMap> createState() => _DayMapState();
}

class _DayMapState extends State<DayMap> with SingleTickerProviderStateMixin {
  final _map = MapController();
  late final _flight = MapFlight(_map, this);
  bool _ready = false;

  List<LatLng> _at(List<Place> ps) => [
    for (final p in ps)
      if (p.hasLocation) LatLng(p.lat!, p.lng!),
  ];

  CameraFit _fit(List<LatLng> at) => CameraFit.coordinates(
    coordinates: at,
    padding: const EdgeInsets.fromLTRB(34, 56, 34, 26),
    maxZoom: 15,
  );

  @override
  void didUpdateWidget(DayMap old) {
    super.didUpdateWidget(old);
    final at = _at(widget.stops);
    if (setEquals(at.toSet(), _at(old.stops).toSet()) || at.isEmpty) return;
    afterFrame(() {
      if (!mounted || !_ready) return;
      final to = _fit(at).fit(_map.camera);
      _flight.to(to.center, to.zoom, jump: calm(context));
    });
  }

  @override
  void dispose() {
    _flight.dispose();
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final at = _at(widget.stops);
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: SizedBox(
        height: 220,
        child: FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: at.first,
            initialZoom: 14,
            initialCameraFit: _fit(at),
            onMapReady: () => _ready = true,
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.none,
            ),
          ),
          children: [
            spotTiles(context),
            PolylineLayer(
              polylines: [
                if (at.length > 1)
                  Polyline(
                    points: at,
                    strokeWidth: 4.5,
                    color: dark ? Colors.white : widget.color,
                    pattern: const StrokePattern.dotted(spacingFactor: 2),
                  ),
              ],
            ),
            MarkerLayer(
              markers: [
                // the first stop on top
                for (final (i, p) in widget.stops.indexed.toList().reversed)
                  if (p.hasLocation)
                    Marker(
                      key: ValueKey('day-pin-${p.id}'),
                      point: LatLng(p.lat!, p.lng!),
                      width: 44,
                      height: 44,
                      child: Pressable(
                        onTap: () => widget.onTap(p),
                        label: 'Stop ${i + 1}: ${p.name}',
                        child: Center(
                          child: Stamp(
                            size: 34,
                            color: widget.color,
                            elevation: 3,
                            tilt: stampTilt(p.id, max: 5),
                            frame: Colors.white.withValues(alpha: 0.6),
                            child: Text(
                              '${i + 1}',
                              textScaler: TextScaler.noScaling,
                              style: display(
                                15,
                                color: Colors.white,
                                weight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
              ],
            ),
            const MapCredits(data: false),
          ],
        ),
      ),
    );
  }
}

/// Hands the stops, in order, to a maps app: Google Maps anywhere, or Apple Maps on iPhones that understand it.
Future<void> openRoute(BuildContext context, List<Place> stops) async {
  Haptics.tap();
  final on = stops.where((p) => p.hasLocation).toList();
  if (on.isEmpty) return;
  if (on.length == 1) return openUrl(context, mapsLinkFor(on.first));
  final parts = routeParts(on);
  final apple =
      defaultTargetPlatform == TargetPlatform.iOS &&
      !kIsWeb &&
      appleTakesRoutes(Platform.operatingSystemVersion);
  if (!apple && parts.length == 1) return openUrl(context, googleRoute(on));
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (_) => RouteSheet(parts: parts, apple: apple),
  );
}

class RouteSheet extends StatelessWidget {
  final List<List<Place>> parts;
  final bool apple;
  const RouteSheet({super.key, required this.parts, required this.apple});

  @override
  Widget build(BuildContext context) {
    void go(String url) {
      Navigator.pop(context);
      openUrl(context, url);
    }

    var from = 1;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Open the route', style: display(24)),
            if (parts.length > 1) ...[
              const SizedBox(height: 6),
              Text(
                'Maps apps take $stopsPerRoute stops at a time, so this day comes in ${parts.length} parts.',
                style: TextStyle(
                  color: Theme.of(context).hintColor,
                  height: 1.4,
                ),
              ),
            ],
            for (final part in parts) ...[
              const SizedBox(height: 16),
              if (parts.length > 1) ...[
                Text(() {
                  final to = from + part.length - 1;
                  final words = 'STOPS $from TO $to';
                  from = to;
                  return words;
                }(), style: tagStyle(context)),
                const SizedBox(height: 8),
              ],
              MainButton(
                label: 'Google Maps',
                icon: Icons.map_rounded,
                height: 50,
                onTap: () => go(googleRoute(part)),
              ),
              if (apple) ...[
                const SizedBox(height: 10),
                SoftButton(
                  label: 'Apple Maps',
                  icon: Icons.explore_rounded,
                  height: 50,
                  onTap: () => go(appleRoute(part)),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// A trip as a ticket: which list, when, and how long until then. Sits where you'd look for it as the day comes near.
class TripTicket extends StatelessWidget {
  final Collection list;
  final VoidCallback onTap;
  const TripTicket({super.key, required this.list, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final trip = list.plan!;
    final now = DateTime.now();
    final away = countdown(trip, now);
    final today = tripDay(trip, now);
    final under = [
      if (trip.start != null) tripDates(trip),
      trip.days == 1 ? '1 day' : '${trip.days} days',
    ].join(' · ');
    final fg = Colors.white.withValues(alpha: 0.95);
    return Pressable(
      onTap: onTap,
      scale: 0.98,
      label: [list.title, ?away, under, 'See the plan'].join(', '),
      child: Ticket(
        color: listColor(list.id, list.tone),
        radius: 20,
        notch: 9,
        top: Padding(
          padding: const EdgeInsets.fromLTRB(16, 13, 14, 12),
          child: Row(
            children: [
              paperStamp(
                list.displayEmoji,
                size: 46,
                ink: listColor(list.id, list.tone),
                tilt: stampTilt(list.id, max: 5),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      (away ?? (today > trip.days ? 'All done' : 'The plan'))
                          .toUpperCase(),
                      style: tagStyle(context, color: fg),
                    ),
                    const SizedBox(height: 3),
                    WholeWords(
                      child: Text(
                        list.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: display(
                          18,
                          color: Colors.white,
                          weight: FontWeight.w800,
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
          padding: const EdgeInsets.fromLTRB(16, 10, 14, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  under,
                  style: TextStyle(color: fg, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.arrow_forward_rounded, size: 19, color: fg),
            ],
          ),
        ),
      ),
    );
  }
}
