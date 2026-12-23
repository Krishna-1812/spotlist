import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'collections.dart';
import 'place_sheet.dart';
import 'search.dart';

enum _Step { input, processing, done, failed }

/// Paste or share a link -> we read it -> places land on your map.
class AddLinkScreen extends StatefulWidget {
  final String? initialText;
  const AddLinkScreen({super.key, this.initialText});
  @override
  State<AddLinkScreen> createState() => _AddLinkScreenState();
}

class _AddLinkScreenState extends State<AddLinkScreen> {
  final _url = TextEditingController();
  final _caption = TextEditingController();
  final _urlFocus = FocusNode();
  _Step step = _Step.input;
  LinkSource? result;
  LinkSource? live; // latest progress while processing
  String? error;
  bool showCaption = false;
  int _stepsSeen = 0; // steps finished so far, for a tick as each one lands
  AppState? _app;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _app = context.read<AppState>();
  }

  @override
  void dispose() {
    // Leaving early hands the link to the background: the home screen will say when it's done.
    if (_app?.watching == live?.id) _app?.watching = null;
    _url.dispose();
    _caption.dispose();
    _urlFocus.dispose();
    super.dispose();
  }

  void _progress(LinkSource p) {
    final steps = p.checked.length;
    if (steps > _stepsSeen) Haptics.tick();
    _stepsSeen = steps;
    setState(() => live = p);
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialText != null && widget.initialText!.trim().isNotEmpty) {
      _fill(widget.initialText!);
      afterFrame(() => _submit());
    }
  }

  /// Shared text is often "page title or caption + link" (Safari sends the title, the Instagram app the caption).
  /// The link goes in the link box and the rest in the caption box, so the one-line link box shows the link.
  void _fill(String raw) {
    final text = raw.trim();
    final m = RegExp(r'https?://\S+').firstMatch(text);
    if (m == null) {
      _url.text = text;
      return;
    }
    _url.text = m.group(0)!;
    final rest = text.replaceRange(m.start, m.end, ' ').trim();
    // A one-word page title ("Instagram") says nothing about the place.
    final useful = rest.contains(RegExp(r'\s'));
    if (useful && _caption.text.trim().isEmpty) _caption.text = rest;
  }

  /// The Paste button. When it can't paste, it says why instead of doing nothing: the clipboard is empty, or the
  /// phone said no (iPhone asks before an app reads the clipboard; once refused, or set to Deny in Settings, the read
  /// just comes back empty). Pasting by hand in the box always works, because that paste is the person's own.
  Future<void> _paste() async {
    final has = await Clipboard.hasStrings();
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = d?.text?.trim() ?? '';
    if (text.isNotEmpty) {
      setState(() => _fill(text));
      if (RegExp(r'https?://').hasMatch(text)) Haptics.success();
      return;
    }
    Haptics.warning();
    _urlFocus.requestFocus();
    toast(
      context,
      has
          ? "Your phone didn't let Spotlist paste. Touch and hold the box, then tap Paste."
          : 'Nothing to paste yet. Copy a link first, then tap Paste.',
    );
  }

  Future<void> _submit() async {
    if (_url.text.trim().isEmpty) {
      Haptics.warning();
      setState(() => error = 'Paste a link first.');
      _urlFocus.requestFocus();
      return;
    }
    FocusScope.of(context).unfocus();
    final s = context.read<AppState>();
    setState(() {
      step = _Step.processing;
      error = null;
      live = null;
      _stepsSeen = 0;
    });
    try {
      var src = await s.addLink(_url.text.trim(), text: _caption.text.trim());
      s.watching = src.id;
      if (mounted) setState(() => live = src);
      if (src.processing) {
        src = await s.waitFor(
          src.id,
          onProgress: (p) {
            if (mounted) _progress(p);
          },
        );
      }
      if (!mounted) return;
      if (s.watching == src.id) s.watching = null;
      // Fresh places celebrate with the confetti (it plays the haptic); the rest say how it went here.
      if (src.failed) {
        Haptics.error();
      } else if (src.alreadySaved || src.places.isEmpty) {
        Haptics.knock();
      }
      setState(() {
        result = src;
        step = src.failed ? _Step.failed : _Step.done;
        if (src.failed && src.kind == 'instagram') showCaption = true;
      });
    } catch (e) {
      Haptics.error();
      if (mounted) {
        setState(() {
          error = friendlyError(e);
          step = _Step.input;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Stack(
        children: [
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                  child: Row(
                    children: [
                      Pressable(
                        label: 'Close',
                        onTap: () => Navigator.maybePop(
                          context,
                          step == _Step.done ? result : null,
                        ),
                        child: Panel(
                          radius: BorderRadius.circular(24),
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: Icon(
                              Icons.close_rounded,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 380),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (w, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(
                        position: Tween(
                          begin: const Offset(0, 0.04),
                          end: Offset.zero,
                        ).animate(a),
                        child: w,
                      ),
                    ),
                    child: switch (step) {
                      _Step.input || _Step.failed => _input(),
                      _Step.processing => _processing(),
                      _Step.done => _done(),
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _input() {
    final theme = Theme.of(context);
    final failed = step == _Step.failed ? result : null;
    const sources = [
      (Icons.movie_rounded, Color(0xFFC2577F), 'Reels'),
      (Icons.music_note_rounded, Color(0xFF7D7AB8), 'TikTok'),
      (Icons.smart_display_rounded, Color(0xFFD9694F), 'YouTube'),
      (Icons.place_rounded, Color(0xFF2FA66F), 'Maps'),
      (Icons.article_rounded, Color(0xFFC9974A), 'Articles'),
    ];
    return ListView(
      key: const ValueKey('input'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      children: [
        FadeSlideIn(
          child: Text(
            'Save a spot',
            style: display(38, weight: FontWeight.w800),
          ),
        ),
        const SizedBox(height: 8),
        FadeSlideIn(
          index: 1,
          child: Text(
            'Drop in a link. We read it, find every place it mentions and pin them on your map.',
            style: TextStyle(
              fontSize: 15.5,
              color: theme.hintColor,
              height: 1.45,
            ),
          ),
        ),
        const SizedBox(height: 16),
        FadeSlideIn(
          index: 2,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (icon, tint, l) in sources)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 17, color: tint),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          l,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        if (failed != null)
          FadeSlideIn(
            child: Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: failed.retrying
                    ? brand.withValues(alpha: 0.12)
                    : const Color(0xFFC9964F).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    failed.retrying ? '⏳' : '🧐',
                    style: const TextStyle(fontSize: 26),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          failed.retrying
                              ? "We'll keep trying"
                              : "Couldn't pin this one",
                          style: display(18),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          failed.error.isEmpty
                              ? "We couldn't read that link."
                              : failed.error,
                          style: const TextStyle(height: 1.4),
                        ),
                        if (failed.missed.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          _Missed(names: failed.missed),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        FadeSlideIn(
          index: 3,
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.10),
                  blurRadius: 30,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              children: [
                TextField(
                  controller: _url,
                  focusNode: _urlFocus,
                  keyboardType: TextInputType.url,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15.5,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Paste a link here',
                    errorText: error,
                    errorMaxLines: 5, // the reason is no use cut short
                    prefixIcon: const Icon(Icons.link_rounded),
                    suffixIcon: Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: TextButton.icon(
                        onPressed: _paste,
                        icon: const Icon(Icons.content_paste_rounded, size: 18),
                        label: const Text('Paste'),
                      ),
                    ),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  child: showCaption
                      ? Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: TextField(
                            controller: _caption,
                            maxLines: 4,
                            minLines: 2,
                            decoration: const InputDecoration(
                              hintText:
                                  "Paste the caption, or type the place's name and area",
                              prefixIcon: Padding(
                                padding: EdgeInsets.only(bottom: 40),
                                child: Icon(Icons.notes_rounded),
                              ),
                            ),
                          ),
                        )
                      : const SizedBox(width: double.infinity),
                ),
              ],
            ),
          ),
        ),
        if (!showCaption)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => showCaption = true),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add the caption or the place name'),
            ),
          )
        else
          const SizedBox(height: 16),
        const SizedBox(height: 6),
        FadeSlideIn(
          index: 4,
          child: MainButton(
            label: failed != null ? 'Try again' : 'Find the places',
            icon: Icons.travel_explore_rounded,
            onTap: _submit,
          ),
        ),
        const SizedBox(height: 30),
        _ToSortOut(
          except: failed?.id,
          onRetry: (l) {
            setState(() {
              _url.text = l.url;
              _caption.clear();
            });
            _submit();
          },
        ),
        FadeSlideIn(
          index: 5,
          child: Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.7,
              ),
              borderRadius: BorderRadius.circular(24),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text('⚡', style: TextStyle(fontSize: 18)),
                    const SizedBox(width: 8),
                    Text('Even faster', style: display(18)),
                  ],
                ),
                const SizedBox(height: 12),
                for (final (i, t) in const [
                  'Open a reel, video or place in its app',
                  'Tap Share',
                  'Pick Spotlist, and carry on. The places land on your map.',
                ].indexed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 9),
                    child: Row(
                      children: [
                        Container(
                          width: 24,
                          height: 24,
                          decoration: const BoxDecoration(
                            color: brandDeep,
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '${i + 1}',
                            textScaler: TextScaler.noScaling,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            t,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _processing() {
    final l = live;
    final hint = Theme.of(context).hintColor;
    final checked = {
      for (final c in l?.checked ?? const <CheckedStep>[]) c.step: c,
    };
    final stage = l?.stage ?? '';
    final reachedComments =
        stage == 'comments' ||
        stage == 'web' ||
        checked.containsKey('comments');
    final reachedWeb = stage == 'web' || checked.containsKey('web');
    final sorting = stage == 'sorting';
    final digging = reachedComments || reachedWeb;
    // a map link has no caption to read
    final maps = l?.kind == 'google_maps' || _isMapsLink(_url.text);
    String captionDone() {
      final f = checked['caption']?.found ?? 0;
      if (f > 0) return f == 1 ? 'Found 1 place' : 'Found $f places';
      return "The caption doesn't name the place";
    }

    String commentsDone() {
      final c = checked['comments'];
      if (c == null) return '';
      if (c.error.isNotEmpty) return c.error;
      final n = c.count ?? 0;
      final f = c.found ?? 0;
      if (n == 0) return 'No comments to read';
      return 'Read ${n == 1 ? '1 comment' : '$n comments'}${f > 0 ? ' · found it' : ''}';
    }

    return ListView(
      key: const ValueKey('processing'),
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
      children: [
        const Center(child: _Reading()),
        const SizedBox(height: 18),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          child: Text(
            digging ? 'Digging a little deeper…' : 'Finding the places…',
            key: ValueKey(digging),
            textAlign: TextAlign.center,
            style: display(28, weight: FontWeight.w800),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          digging
              ? "This post doesn't say where it is, so we're checking where creators usually share it."
              : maps
              ? 'Pinning the exact spot it points to.'
              : 'Reading the post and pinning everything it mentions.',
          textAlign: TextAlign.center,
          style: TextStyle(color: hint, height: 1.45, fontSize: 15),
        ),
        const SizedBox(height: 22),
        if (l != null &&
            (l.thumbnailUrl.isNotEmpty ||
                l.caption.isNotEmpty ||
                l.author.isNotEmpty))
          FadeSlideIn(child: _PostPreview(source: l)),
        const SizedBox(height: 6),
        _StepRow(
          icon: maps ? Icons.place_rounded : Icons.notes_rounded,
          title: maps ? 'Opening the map link' : 'Reading the caption',
          state: checked.containsKey('caption') || sorting
              ? _StepState.done
              : _StepState.active,
          detail: maps
              ? (sorting ? 'Found the place' : 'Looking up the spot')
              : checked.containsKey('caption')
              ? captionDone()
              : 'Looking for names, areas and addresses',
          last: !reachedComments && !reachedWeb && !sorting,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: Column(
            children: [
              if (reachedComments)
                FadeSlideIn(
                  child: _StepRow(
                    icon: Icons.forum_rounded,
                    title: 'Checking the comments',
                    state: checked.containsKey('comments')
                        ? (checked['comments']!.error.isNotEmpty
                              ? _StepState.skipped
                              : _StepState.done)
                        : _StepState.active,
                    detail: checked.containsKey('comments')
                        ? commentsDone()
                        : (l != null && l.author.isNotEmpty
                              ? "@${l.author}'s own replies first"
                              : "The creator's own replies first"),
                    last: !reachedWeb && !sorting,
                  ),
                ),
              if (reachedWeb)
                FadeSlideIn(
                  child: _StepRow(
                    icon: Icons.travel_explore,
                    title: 'Searching the web',
                    state: checked.containsKey('web')
                        ? _StepState.done
                        : _StepState.active,
                    detail: checked.containsKey('web')
                        ? ((checked['web']!.found ?? 0) > 0
                              ? 'Found it'
                              : 'Nothing certain')
                        : 'Signs in the video, the creator\'s other posts',
                    last: !sorting,
                  ),
                ),
              if (sorting)
                const FadeSlideIn(
                  child: _StepRow(
                    icon: Icons.bookmarks_rounded,
                    title: 'Filing it into a list',
                    state: _StepState.active,
                    detail: 'Picking the right list for it',
                    last: true,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Center(
          child: TextButton.icon(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text('Keep going in the background'),
          ),
        ),
      ],
    );
  }

  Widget _done() {
    final r = result!;
    final n = r.places.length;
    final fresh = !r.alreadySaved && n > 0;
    return Stack(
      key: const ValueKey('done'),
      children: [
        ListView(
          padding: const EdgeInsets.fromLTRB(0, 4, 0, 120),
          children: [
            const SizedBox(height: 10),
            Center(
              child: _Landed(places: r.places, already: r.alreadySaved),
            ),
            const SizedBox(height: 20),
            FadeSlideIn(
              index: 1,
              child: Text(
                r.alreadySaved
                    ? 'Already on your map'
                    : (n == 1 ? '1 place saved' : '$n places saved'),
                textAlign: TextAlign.center,
                style: display(32, weight: FontWeight.w800),
              ),
            ),
            const SizedBox(height: 6),
            FadeSlideIn(
              index: 2,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 28),
                child: Text(
                  [
                    r.kindLabel,
                    if (r.author.isNotEmpty) '@${r.author}',
                    if (r.summary.isNotEmpty) r.summary,
                  ].join(' · '),
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Theme.of(context).hintColor,
                    height: 1.4,
                  ),
                ),
              ),
            ),
            if (r.list != null && n > 0) ...[
              const SizedBox(height: 14),
              FadeSlideIn(
                index: 3,
                child: Center(child: _FiledIn(list: r.list!)),
              ),
            ],
            if (r.missed.isNotEmpty) ...[
              const SizedBox(height: 16),
              FadeSlideIn(
                index: 3,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _Missed(names: r.missed),
                ),
              ),
            ],
            const SizedBox(height: 18),
            if (r.places.any((p) => p.hasLocation))
              FadeSlideIn(
                index: 3,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(26),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.10),
                          blurRadius: 20,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: MiniMap(
                      places: r.places,
                      height: 190,
                      radius: BorderRadius.circular(26),
                      zoom: 14,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 10),
            for (final (i, p) in r.places.indexed) ...[
              FadeSlideIn(
                index: 4 + i,
                child: PlaceTile(
                  place: p,
                  onTap: () => showPlaceSheet(context, p.id),
                ),
              ),
              if (p.evidence.isDugUp)
                FadeSlideIn(
                  index: 5 + i,
                  child: EvidenceCard(evidence: p.evidence),
                ),
            ],
          ],
        ),
        if (fresh)
          const Positioned.fill(child: IgnorePointer(child: _Confetti())),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            decoration: BoxDecoration(
              color: Theme.of(context).scaffoldBackgroundColor,
              border: Border(
                top: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SoftButton(
                    label: 'Add to list',
                    icon: Icons.playlist_add_rounded,
                    onTap: n == 0
                        ? null
                        : () => showAddToListSheet(
                            context,
                            r.places.map((p) => p.id).toList(),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: MainButton(
                    label: 'See on map',
                    icon: Icons.map_rounded,
                    onTap: () => Navigator.pop(context, r),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// "Filed in 🍜 Bengaluru Street Food": the list Spotlist put this save in. Tap to open it.
class _FiledIn extends StatelessWidget {
  final CollectionRef list;
  const _FiledIn({required this.list});

  @override
  Widget build(BuildContext context) {
    final g = listColor(list.id, list.tone);
    return Pressable(
      onTap: () {
        Haptics.tap();
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => CollectionScreen(id: list.id)),
        );
      },
      child: Container(
        padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
        decoration: BoxDecoration(
          color: g,
          borderRadius: BorderRadius.circular(30),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.3),
                shape: BoxShape.circle,
              ),
              child: Text(
                list.emoji.isEmpty ? '🗺️' : list.emoji,
                style: const TextStyle(fontSize: 18),
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: 'Filed in ',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextSpan(
                      text: list.title,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.chevron_right_rounded,
              color: Colors.white,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

/// The "reading" animation: stamps for each kind of place are dealt onto a pile one after another, the way the post
/// is being gone through.
class _Reading extends StatefulWidget {
  const _Reading();
  @override
  State<_Reading> createState() => _ReadingState();
}

class _ReadingState extends State<_Reading>
    with SingleTickerProviderStateMixin {
  static const _kinds = [
    'food',
    'bar',
    'nature',
    'cafe',
    'attraction',
    'shopping',
  ];
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: 950 * _kinds.length),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (calm(context)) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _stamp(int turn, double tilt) {
    final k = _kinds[turn % _kinds.length];
    return Stamp(
      size: 108,
      tilt: tilt,
      elevation: 4,
      color: stampPaper,
      frame: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: ColoredBox(
          color: typeColor(k),
          child: Center(
            child: Text(
              placeEmoji[k]!,
              textScaler: TextScaler.noScaling,
              style: const TextStyle(fontSize: 42),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      width: 220,
      height: 160,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) {
          final at = _c.value * _kinds.length;
          final n = at.floor() + _kinds.length;
          final t = at - at.floor();
          // the new stamp swings in from the right, then rests
          final fly = Curves.easeOutBack.transform((t / 0.5).clamp(0.0, 1.0));
          double lean(int i) => stampTilt(i * 7 + 3, max: 9);
          return Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              for (var back = 3; back >= 1; back--)
                Opacity(
                  // the oldest slips away as the next one lands
                  opacity: back == 3 ? (1 - t * 2).clamp(0.0, 1.0) : 1,
                  child: _stamp(n - back, lean(n - back)),
                ),
              Transform.translate(
                offset: Offset(150 * (1 - fly), -46 * (1 - fly)),
                child: Opacity(
                  opacity: (t * 5).clamp(0.0, 1.0),
                  child: Transform.rotate(
                    angle: 0.5 * (1 - fly),
                    child: _stamp(n, lean(n)),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// The saved places stamped down onto the page one after another, or a bookmark when they were already there.
class _Landed extends StatelessWidget {
  final List<Place> places;
  final bool already;
  const _Landed({required this.places, required this.already});

  @override
  Widget build(BuildContext context) {
    final shown = places.take(3).toList();
    if (shown.isEmpty) {
      return Stamp(
        size: 96,
        tilt: -5,
        elevation: 3,
        color: actionColor(context),
        child: Icon(
          already ? Icons.bookmark_added_rounded : Icons.check_rounded,
          size: 46,
          color: inkOn(actionColor(context)),
        ),
      );
    }
    final size = shown.length == 1 ? 128.0 : 104.0;
    final step = size * 0.74;
    return SizedBox(
      width: size + step * (shown.length - 1),
      height: size + 14,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (i, p) in shown.indexed)
            Positioned(
              left: i * step,
              top: i.isOdd ? 12 : 2,
              child: Thump(
                order: i,
                child: Stamp(
                  size: size,
                  tilt: const [-5.0, 4.0, -3.0][i],
                  elevation: 4,
                  color: stampPaper,
                  frame: Colors.transparent,
                  child: Padding(
                    padding: EdgeInsets.all(size * 0.12),
                    child: PlaceFace(p, emoji: size * 0.4),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Places the post names that couldn't be put on the map, with a way to add them by hand.
class _Missed extends StatelessWidget {
  final List<String> names;
  const _Missed({required this.names});

  @override
  Widget build(BuildContext context) {
    final n = names.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            n == 1
                ? "1 more place we couldn't pin"
                : "$n more places we couldn't pin",
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
          ),
          const SizedBox(height: 3),
          Text(
            'The post names ${n == 1 ? 'it' : 'them'}, but the map has no sure match. Search by name to add ${n == 1 ? 'it' : 'them'} yourself.',
            style: TextStyle(
              color: Theme.of(context).hintColor,
              fontSize: 13,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final name in names)
                Pressable(
                  label: 'Search for $name',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => SearchScreen(initial: name),
                    ),
                  ),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.search_rounded, size: 17),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            name,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One burst of confetti in the mint colours, for a fresh save.
class _Confetti extends StatefulWidget {
  const _Confetti();
  @override
  State<_Confetti> createState() => _ConfettiState();
}

class _ConfettiState extends State<_Confetti>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  )..forward();
  final _bits = List.generate(46, (i) {
    final r = math.Random(i * 7919 + 13);
    const colors = [
      brand,
      aqua,
      rose,
      Color(0xFFFFD166),
      Color(0xFF8A78B8),
      leaf,
      Color(0xFF5A8DB8),
    ];
    return (
      angle: -math.pi / 2 + (r.nextDouble() - 0.5) * 2.4,
      speed: 380 + r.nextDouble() * 420,
      spin: (r.nextDouble() - 0.5) * 14,
      size: 6 + r.nextDouble() * 6,
      color: colors[i % colors.length],
      round: r.nextBool(),
    );
  });

  @override
  void initState() {
    super.initState();
    Haptics.celebrate();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => calm(context)
      ? const SizedBox.shrink()
      : AnimatedBuilder(
          animation: _c,
          builder: (_, _) =>
              CustomPaint(painter: _ConfettiPainter(_c.value, _bits)),
        );
}

class _ConfettiPainter extends CustomPainter {
  final double t;
  final List<
    ({
      double angle,
      double speed,
      double spin,
      double size,
      Color color,
      bool round,
    })
  >
  bits;
  _ConfettiPainter(this.t, this.bits);

  @override
  void paint(Canvas canvas, Size s) {
    if (t >= 1) return;
    final origin = Offset(s.width / 2, 70);
    final secs = t * 1.8;
    for (final b in bits) {
      final x = origin.dx + math.cos(b.angle) * b.speed * secs;
      final y =
          origin.dy +
          math.sin(b.angle) * b.speed * secs +
          0.5 * 900 * secs * secs;
      final paint = Paint()
        ..color = b.color.withValues(alpha: (1 - t).clamp(0, 1));
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(b.spin * secs);
      if (b.round) {
        canvas.drawCircle(Offset.zero, b.size / 2.4, paint);
      } else {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: b.size,
              height: b.size * 0.5,
            ),
            const Radius.circular(1.5),
          ),
          paint,
        );
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => old.t != t;
}

enum _StepState { active, done, skipped }

class _StepRow extends StatelessWidget {
  final IconData icon;
  final String title, detail;
  final _StepState state;
  final bool last;
  const _StepRow({
    required this.icon,
    required this.title,
    required this.detail,
    required this.state,
    this.last = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = state == _StepState.active;
    final color = switch (state) {
      _StepState.active => brand,
      _StepState.done => leaf,
      _StepState.skipped => theme.hintColor,
    };
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 44,
            child: Column(
              children: [
                SizedBox(
                  width: 44,
                  height: 44,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 300),
                        decoration: BoxDecoration(
                          color: state == _StepState.done
                              ? leaf
                              : color.withValues(alpha: 0.13),
                          shape: BoxShape.circle,
                        ),
                      ),
                      if (active)
                        SizedBox(
                          width: 44,
                          height: 44,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.6,
                            color: color,
                          ),
                        ),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 250),
                        transitionBuilder: (w, a) =>
                            ScaleTransition(scale: a, child: w),
                        child: Icon(
                          state == _StepState.done
                              ? Icons.check_rounded
                              : state == _StepState.skipped
                              ? Icons.remove_rounded
                              : icon,
                          key: ValueKey(state),
                          size: 21,
                          color: state == _StepState.done
                              ? Colors.white
                              : color,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!last)
                  Expanded(
                    child: Container(
                      width: 2.5,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      decoration: BoxDecoration(
                        color:
                            (state == _StepState.done
                                    ? leaf
                                    : theme.colorScheme.outlineVariant)
                                .withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(top: 3, bottom: last ? 0 : 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: active ? FontWeight.w800 : FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Text(
                      detail,
                      key: ValueKey(detail),
                      style: TextStyle(color: theme.hintColor, fontSize: 13.5),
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

/// The post being read: its cover, creator and caption, so the wait feels like progress.
class _PostPreview extends StatelessWidget {
  final LinkSource source;
  const _PostPreview({required this.source});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = source;
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(15),
            child: SizedBox(
              width: 68,
              height: 90,
              child: Cover(s.thumbnailUrl),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [
                    s.kindLabel,
                    if (s.author.isNotEmpty) '@${s.author}',
                  ].join(' · '),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  (s.caption.isNotEmpty ? s.caption : s.title).trim(),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.hintColor,
                    fontSize: 13,
                    height: 1.3,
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

/// Links from before that never became a place: one tap tries again, the cross forgets it.
class _ToSortOut extends StatefulWidget {
  const _ToSortOut({required this.onRetry, this.except});
  final ValueChanged<LinkSource> onRetry;
  final int? except; // the one the screen is already talking about

  @override
  State<_ToSortOut> createState() => _ToSortOutState();
}

class _ToSortOutState extends State<_ToSortOut> {
  static const _few = 3;
  bool all = false;

  String _name(LinkSource l) {
    if (l.author.isNotEmpty) return "@${l.author}'s post";
    if (l.title.isNotEmpty) return l.title;
    final host = Uri.tryParse(l.url)?.host.replaceFirst('www.', '') ?? '';
    return host.isEmpty ? 'A link' : 'A link from $host';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stuck = context
        .watch<AppState>()
        .stuckLinks
        .where((l) => l.id != widget.except)
        .toList();
    final shown = all ? stuck : stuck.take(_few).toList();
    return AnimatedSize(
      duration: calm(context)
          ? Duration.zero
          : const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: stuck.isEmpty
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(bottom: 26),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Links to sort out', style: display(18)),
                  const SizedBox(height: 10),
                  for (final l in shown)
                    Padding(
                      key: ValueKey(l.id),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: theme.colorScheme.outlineVariant,
                          ),
                        ),
                        child: Row(
                          children: [
                            Text(
                              l.retrying ? '⏳' : '🧐',
                              textScaler: TextScaler.noScaling,
                              style: const TextStyle(fontSize: 22),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _name(l),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    l.retrying
                                        ? 'Spotlist keeps trying this one'
                                        : l.error.isEmpty
                                        ? "Couldn't find a place in it"
                                        : l.error,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: theme.hintColor,
                                      fontSize: 12.5,
                                      height: 1.35,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Try again',
                              icon: Icon(
                                Icons.refresh_rounded,
                                size: 21,
                                color: actionColor(context),
                              ),
                              onPressed: () => widget.onRetry(l),
                            ),
                            IconButton(
                              tooltip: 'Forget this link',
                              icon: Icon(
                                Icons.close_rounded,
                                size: 20,
                                color: theme.hintColor,
                              ),
                              onPressed: () async {
                                Haptics.select();
                                try {
                                  await context.read<AppState>().dropLink(l);
                                } catch (e) {
                                  if (context.mounted) {
                                    toast(context, friendlyError(e));
                                  }
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (stuck.length > shown.length)
                    TextButton(
                      onPressed: () => setState(() => all = true),
                      child: Text('Show ${stuck.length - shown.length} more'),
                    ),
                ],
              ),
            ),
    );
  }
}

bool _isMapsLink(String url) => RegExp(
  r'maps\.app\.goo\.gl|goo\.gl/maps|google\.[a-z.]+/maps|maps\.google\.',
).hasMatch(url);
