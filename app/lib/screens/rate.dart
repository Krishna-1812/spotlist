import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'place_sheet.dart';

/// How each verdict looks.
class Verdict {
  final String key, emoji, label, short;
  final Color color;
  const Verdict(this.key, this.emoji, this.label, this.short, this.color);
}

const verdicts = [
  Verdict('loved', '😍', 'Loved it', 'loved', rose),
  Verdict('fine', '🙂', 'It was fine', 'fine', Color(0xFFC9964F)),
  Verdict('meh', '😕', 'Not for me', 'not for me', Color(0xFF7C8AA0)),
];

Verdict verdictOf(String key) =>
    verdicts.firstWhere((v) => v.key == key, orElse: () => verdicts.first);

/// A score as a small coloured badge: green for great, amber for fine, grey for meh.
Color scoreColor(double s) => s >= 7
    ? leaf
    : (s >= 4 ? const Color(0xFFC9964F) : const Color(0xFF7C8AA0));

/// Ask how a place was and where it sits among the others. Returns the updated place, or null when skipped.
Future<Place?> showRateSheet(BuildContext context, Place place) {
  Haptics.tap();
  return showModalBottomSheet<Place>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    showDragHandle: false,
    builder: (_) => _RateSheet(place: place),
  );
}

enum _Stage { verdict, compare, done }

class _RateSheet extends StatefulWidget {
  final Place place;
  const _RateSheet({required this.place});
  @override
  State<_RateSheet> createState() => _RateSheetState();
}

class _RateSheetState extends State<_RateSheet> {
  _Stage stage = _Stage.verdict;
  Verdict? verdict;
  List<Place> others = [];
  int lo = 0, hi = 0, asked = 0;
  bool saving = false;
  Place? saved;

  int get mid => (lo + hi) ~/ 2;
  int get rounds =>
      others.isEmpty ? 0 : (math.log(others.length + 1) / math.ln2).ceil();

  void _pick(Verdict v) {
    Haptics.select();
    final s = context.read<AppState>();
    setState(() {
      verdict = v;
      others = rankedTier(s.places, v.key, exclude: widget.place.id);
      lo = 0;
      hi = others.length;
      asked = 0;
    });
    if (others.isEmpty) {
      _save(0);
    } else {
      setState(() => stage = _Stage.compare);
    }
  }

  /// One "which did you like more?" answer: a binary search over the others, best first.
  void _answer({required bool newIsBetter}) {
    Haptics.tick();
    setState(() {
      asked++;
      if (newIsBetter) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    });
    if (lo >= hi) _save(lo);
  }

  Future<void> _save(int position) async {
    setState(() {
      saving = true;
      stage = _Stage.done;
    });
    final s = context.read<AppState>();
    final p = await guard(
      context,
      () => s.ratePlace(widget.place, verdict!.key, position),
    );
    if (!mounted) return;
    if (p == null) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      saving = false;
      saved = p;
    });
    final rank = rankedTier(
      s.places,
      verdict!.key,
    ).indexWhere((x) => x.id == p.id);
    rank == 0 && verdict!.key == 'loved'
        ? Haptics.celebrate()
        : Haptics.success();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mq = MediaQuery.of(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      constraints: BoxConstraints(maxHeight: mq.size.height * 0.9),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(32),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 10, 20, 16 + mq.padding.bottom),
        child: AnimatedSize(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  width: 42,
                  height: 5,
                  decoration: BoxDecoration(
                    color: theme.hintColor.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 280),
                switchInCurve: Curves.easeOutCubic,
                transitionBuilder: (w, a) => FadeTransition(
                  opacity: a,
                  child: SlideTransition(
                    position: Tween(
                      begin: const Offset(0.08, 0),
                      end: Offset.zero,
                    ).animate(a),
                    child: w,
                  ),
                ),
                child: switch (stage) {
                  _Stage.verdict => _verdictStep(theme),
                  _Stage.compare => _compareStep(theme),
                  _Stage.done => _doneStep(theme),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _verdictStep(ThemeData theme) => Column(
    key: const ValueKey('verdict'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          PlaceStamp(widget.place, size: 62, tilt: -5),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'How was it?',
                  style: TextStyle(
                    color: theme.hintColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                WholeWords(
                  child: Text(
                    widget.place.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: display(24),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 18),
      for (final (i, v) in verdicts.indexed)
        FadeSlideIn(
          index: i,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Pressable(
              onTap: () => _pick(v),
              child: Container(
                constraints: const BoxConstraints(minHeight: 68),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: v.color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: v.color.withValues(alpha: 0.28),
                    width: 1.5,
                  ),
                ),
                child: Row(
                  children: [
                    Text(v.emoji, style: const TextStyle(fontSize: 32)),
                    const SizedBox(width: 14),
                    Expanded(
                      child: WholeWords(
                        child: Text(
                          v.label,
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 18,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ),
                    Text(
                      v.key == 'loved'
                          ? '7 to 10'
                          : v.key == 'fine'
                          ? '4 to 7'
                          : '0 to 4',
                      style: TextStyle(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.7,
                        ),
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(Icons.chevron_right_rounded, color: v.color),
                  ],
                ),
              ),
            ),
          ),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Not now'),
      ),
    ],
  );

  Widget _compareStep(ThemeData theme) {
    final other = others[mid];
    final v = verdict!;
    return Column(
      key: ValueKey('compare-$lo-$hi'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Which did you like more?', style: display(26)),
        const SizedBox(height: 4),
        WholeWords(
          child: Text(
            '${switch (v.key) {
              'loved' => 'You loved both',
              'fine' => 'Both were fine',
              _ => 'Neither was for you',
            }}. Pick ${asked + 1} of about ${math.max(rounds, asked + 1)}.',
            style: TextStyle(
              color: theme.hintColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 16),
        _ChoiceCard(
          place: widget.place,
          tag: 'This one',
          color: v.color,
          onTap: () => _answer(newIsBetter: true),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                'or',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: theme.hintColor,
                ),
              ),
            ),
          ),
        ),
        _ChoiceCard(
          place: other,
          color: v.color,
          onTap: () => _answer(newIsBetter: false),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: () {
            Haptics.select();
            _save(mid);
          },
          child: const Text('Too close to call'),
        ),
      ],
    );
  }

  Widget _doneStep(ThemeData theme) {
    final s = context.watch<AppState>();
    final v = verdict!;
    if (saving || saved == null) {
      return const SizedBox(
        key: ValueKey('saving'),
        height: 220,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
      );
    }
    final tier = rankedTier(s.places, v.key);
    final rank = tier.indexWhere((x) => x.id == saved!.id) + 1;
    final score = s.scores[saved!.id] ?? 0;
    final c = scoreColor(score);
    return Column(
      key: const ValueKey('done'),
      children: [
        const SizedBox(height: 10),
        Semantics(
          label: '${score.toStringAsFixed(1)} out of 10',
          excludeSemantics: true,
          child: SizedBox(
            width: 210,
            height: 168,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 14,
                  top: 4,
                  child: PlaceStamp(saved!, size: 142, tilt: -6, elevation: 5),
                ),
                // the score comes down on it like a postmark
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: Thump(
                    order: 1,
                    child: Transform.rotate(
                      angle: 0.12,
                      child: Container(
                        width: 98,
                        height: 98,
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: c,
                          border: Border.all(
                            color: theme.colorScheme.surface,
                            width: 4,
                          ),
                        ),
                        child: Container(
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: inkOn(c).withValues(alpha: 0.55),
                              width: 1.4,
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                score.toStringAsFixed(1),
                                textScaler: TextScaler.noScaling,
                                style: display(32, color: inkOn(c), height: 1),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'OUT OF 10',
                                textScaler: TextScaler.noScaling,
                                style: tagStyle(
                                  context,
                                  color: inkOn(c),
                                  size: 8.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          rank == 1 && tier.length > 1 && v.key == 'loved'
              ? 'Your new favourite 🏆'
              : '${v.emoji} ${v.label}',
          textAlign: TextAlign.center,
          style: display(24),
        ),
        const SizedBox(height: 4),
        Text(
          tier.length == 1
              ? 'Rate more places and your scores sharpen up.'
              : '#$rank of the ${tier.length} places you ${v.key == 'meh'
                    ? 'didn\'t love'
                    : v.short == 'loved'
                    ? 'loved'
                    : 'found fine'}',
          textAlign: TextAlign.center,
          style: TextStyle(color: theme.hintColor, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 18),
        MainButton(
          label: 'Done',
          icon: Icons.check_rounded,
          onTap: () => Navigator.pop(context, saved),
        ),
      ],
    );
  }
}

class _ChoiceCard extends StatelessWidget {
  final Place place;
  final String? tag;
  final Color color;
  final VoidCallback onTap;
  const _ChoiceCard({
    required this.place,
    required this.color,
    required this.onTap,
    this.tag,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: color.withValues(alpha: tag != null ? 0.55 : 0.22),
            width: 2,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.08),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Row(
          children: [
            PlaceStamp(place, size: 62, tilt: stampTilt(place.id, max: 4)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (tag != null)
                    Text(
                      tag!.toUpperCase(),
                      style: tagStyle(
                        context,
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.7,
                        ),
                        size: 10.5,
                      ),
                    ),
                  WholeWords(
                    child: Text(
                      place.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 17,
                      ),
                    ),
                  ),
                  if (place.city.isNotEmpty)
                    Text(
                      place.city,
                      style: TextStyle(
                        color: theme.hintColor,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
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
}

// ------------------------------------------------------------------ your ranking
class RankingScreen extends StatelessWidget {
  const RankingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final theme = Theme.of(context);
    final scores = s.scores;
    final unrated = s.places
        .where((p) => p.visited && p.verdict.isEmpty)
        .toList();
    final rated = scores.length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Your ranking'),
        surfaceTintColor: Colors.transparent,
      ),
      body: rated == 0 && unrated.isEmpty
          ? const EmptyState(
              emoji: '🏆',
              title: 'Nothing ranked yet',
              body:
                  'Tap “Been?” on a place you went to. Say how it was and it gets a score here.',
            )
          : ListView(
              padding: EdgeInsets.fromLTRB(
                0,
                4,
                0,
                30 + MediaQuery.of(context).padding.bottom,
              ),
              children: [
                for (final v in verdicts) ...[
                  if (rankedTier(s.places, v.key).isNotEmpty) ...[
                    SectionLabel(
                      '${v.emoji}  ${v.label}',
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                    ),
                    for (final (i, p) in rankedTier(s.places, v.key).indexed)
                      FadeSlideIn(
                        index: math.min(i, 8),
                        child: PlaceTile(
                          place: p,
                          onTap: () => showPlaceSheet(context, p.id),
                          trailing: _ScoreBadge(score: scores[p.id] ?? 0),
                        ),
                      ),
                  ],
                ],
                if (unrated.isNotEmpty) ...[
                  SectionLabel(
                    'Been there, not rated yet',
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                  ),
                  for (final p in unrated)
                    PlaceTile(
                      place: p,
                      onTap: () => showRateSheet(context, p),
                      trailing: Text(
                        'Rate',
                        style: TextStyle(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                ],
              ],
            ),
    );
  }
}

class _ScoreBadge extends StatelessWidget {
  final double score;
  const _ScoreBadge({required this.score});
  @override
  Widget build(BuildContext context) {
    final c = scoreColor(score);
    return Container(
      constraints: const BoxConstraints(minWidth: 46, minHeight: 32),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: c,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          score.toStringAsFixed(1),
          style: TextStyle(
            color: inkOn(c),
            fontWeight: FontWeight.w900,
            fontSize: 15,
          ),
        ),
      ),
    );
  }
}

/// The score row in a place's sheet: your score and where it ranks, or a nudge to rate it.
class PlaceScoreCard extends StatelessWidget {
  final Place place;
  final ValueChanged<Place> onRated;
  const PlaceScoreCard({super.key, required this.place, required this.onRated});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final theme = Theme.of(context);
    final p = s.places.firstWhere((x) => x.id == place.id, orElse: () => place);
    final score = s.scores[p.id];
    Future<void> rate() async {
      final u = await showRateSheet(context, p);
      if (u != null) onRated(u);
    }

    if (score == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Pressable(
          onTap: rate,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: rose.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: rose.withValues(alpha: 0.25),
                width: 1.5,
              ),
            ),
            child: Row(
              children: [
                const ExcludeSemantics(
                  child: Text(
                    '😍 🙂 😕',
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(fontSize: 20),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'How was it?',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                        ),
                      ),
                      Text(
                        'Rate it to get a score and build your ranking',
                        style: TextStyle(
                          color: theme.hintColor,
                          fontWeight: FontWeight.w600,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, color: rose),
              ],
            ),
          ),
        ),
      );
    }
    final v = verdictOf(p.verdict);
    final tier = rankedTier(s.places, p.verdict);
    final rank = tier.indexWhere((x) => x.id == p.id) + 1;
    final c = scoreColor(score);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Pressable(
        onTap: () {
          Haptics.tap();
          Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const RankingScreen()));
        },
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
          decoration: BoxDecoration(
            color: c.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(22),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Row(
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: c),
                    child: Text(
                      score.toStringAsFixed(1),
                      textScaler: TextScaler.noScaling,
                      style: display(21, color: inkOn(c)),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        WholeWords(
                          child: Text(
                            '${v.emoji} ${v.label}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 16,
                            ),
                          ),
                        ),
                        WholeWords(
                          child: Text(
                            tier.length == 1
                                ? 'Your score out of 10'
                                : '#$rank of ${tier.length} ${v.short} · see your ranking',
                            style: TextStyle(
                              color: theme.hintColor,
                              fontWeight: FontWeight.w600,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!bigText(context))
                    TextButton(onPressed: rate, child: const Text('Re-rate')),
                ],
              ),
              if (bigText(context))
                TextButton(onPressed: rate, child: const Text('Re-rate')),
            ],
          ),
        ),
      ),
    );
  }
}
