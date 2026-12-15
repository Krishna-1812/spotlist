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
import 'import.dart';
import 'place_sheet.dart';

enum _Step { input, processing, done, failed }

/// Paste or share a link -> we read it -> places land on your map.
/// Opens Save a spot, sliding up over the app. When the link pins places, the map flies to them.
Future<void> openAddLink(BuildContext context, {String? text}) async {
  final app = context.read<AppState>();
  final r = await Navigator.of(context).push(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => AddLinkScreen(initialText: text),
    ),
  );
  if (r is LinkSource && r.places.isNotEmpty) {
    try {
      await app.refreshPlaces();
    } catch (_) {
      // the map still flies to what the link found
    }
    app.showOnMap(r.places);
  }
}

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
      WidgetsBinding.instance.addPostFrameCallback((_) => _submit());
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
    if (_url.text.trim().isEmpty) return;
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
    } on ApiException catch (e) {
      Haptics.error();
      if (mounted) {
        setState(() {
          error = e.message;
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
                            width: 46,
                            height: 46,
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
      (Icons.slideshow_rounded, 'Reels'),
      (Icons.music_note_rounded, 'TikTok'),
      (Icons.play_circle_rounded, 'YouTube'),
      (Icons.map_rounded, 'Maps'),
      (Icons.article_rounded, 'Articles'),
    ];
    return ListView(
      key: const ValueKey('input'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      children: [
        FadeSlideIn(
          child: Text(
            'Save a spot',
            style: display(TextSize.hero, weight: FontWeight.w800),
          ),
        ),
        const SizedBox(height: 8),
        FadeSlideIn(
          index: 1,
          child: Text(
            'Drop in a link. We read it, find every place it mentions and pin them on your map.',
            style: TextStyle(
              fontSize: TextSize.body,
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
              for (final (icon, l) in sources)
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
                      Icon(
                        icon,
                        size: 15,
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.72,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        l,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: TextSize.small,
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
                color: brand.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: brand.withValues(alpha: 0.25)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('🧐', style: TextStyle(fontSize: 26)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          "Couldn't pin this one",
                          style: display(TextSize.title),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          failed.error.isEmpty
                              ? "We couldn't read that link."
                              : failed.error,
                          style: const TextStyle(height: 1.4),
                        ),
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
                    fontSize: TextSize.body,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Paste a link here',
                    errorText: error,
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
                    Icon(
                      Icons.bolt_rounded,
                      size: 20,
                      color: Theme.of(context).brightness == Brightness.dark
                          ? brand
                          : brandDeep,
                    ),
                    const SizedBox(width: 8),
                    Text('Even faster', style: display(TextSize.title)),
                  ],
                ),
                const SizedBox(height: 12),
                for (final (i, t) in const [
                  'Open a reel, video or place in its app',
                  'Tap Share',
                  'Pick Spotlist. It saves in the background, so you can keep scrolling.',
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
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: TextSize.small,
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
        const SizedBox(height: 12),
        FadeSlideIn(index: 6, child: const _OldSaves()),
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
    // a Google Maps link has no post or caption: it is one pin, so say so
    final map = l?.kind == 'google_maps';
    String captionDone() {
      final f = checked['caption']?.found ?? 0;
      if (map) return f > 0 ? 'Found it' : "The link doesn't name the place";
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
        const Center(child: _Orb()),
        const SizedBox(height: 18),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          child: Text(
            digging
                ? 'Digging a little deeper…'
                : map
                ? 'Finding the place…'
                : 'Finding the places…',
            key: ValueKey(digging),
            textAlign: TextAlign.center,
            style: display(TextSize.heading, weight: FontWeight.w800),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          digging
              ? "This post doesn't say where it is, so we're checking where creators usually share it."
              : map
              ? 'Reading the map link and pinning the place.'
              : 'Reading the post and pinning everything it mentions.',
          textAlign: TextAlign.center,
          style: TextStyle(color: hint, height: 1.45, fontSize: TextSize.body),
        ),
        const SizedBox(height: 22),
        if (l != null &&
            (l.thumbnailUrl.isNotEmpty ||
                l.caption.isNotEmpty ||
                l.author.isNotEmpty))
          FadeSlideIn(child: _PostPreview(source: l)),
        const SizedBox(height: 6),
        _StepRow(
          icon: Icons.notes_rounded,
          title: map ? 'Reading the map link' : 'Reading the caption',
          state: checked.containsKey('caption')
              ? _StepState.done
              : _StepState.active,
          detail: checked.containsKey('caption')
              ? captionDone()
              : map
              ? 'Looking for the name and the pin'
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
            Center(child: _Badge(already: r.alreadySaved)),
            const SizedBox(height: 16),
            FadeSlideIn(
              index: 1,
              child: Text(
                r.alreadySaved
                    ? 'Already on your map'
                    : (n == 1 ? '1 place saved' : '$n places saved'),
                textAlign: TextAlign.center,
                style: display(TextSize.hero, weight: FontWeight.w800),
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
                  divider: i > 0,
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
            // Content scrolls up under the buttons, so fade the page colour in behind them.
            padding: const EdgeInsets.fromLTRB(16, 36, 16, 16),
            decoration: BoxDecoration(
              color: Theme.of(context).scaffoldBackgroundColor,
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
    final g = nameColor('${list.id}${list.title}');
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

/// The "reading" animation: a flat mint disc that breathes inside a turning arc, a pin bobbing at its heart.
class _Orb extends StatefulWidget {
  const _Orb();
  @override
  State<_Orb> createState() => _OrbState();
}

class _OrbState extends State<_Orb> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: SizedBox(
      width: 170,
      height: 170,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) {
          final t = _c.value;
          final breathe = 0.5 - 0.5 * math.cos(t * 2 * math.pi);
          return Stack(
            alignment: Alignment.center,
            children: [
              for (var k = 0; k < 2; k++)
                Builder(
                  builder: (_) {
                    final p = (t + k * 0.5) % 1;
                    return Container(
                      width: 90 + 80 * p,
                      height: 90 + 80 * p,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: brand.withValues(alpha: 0.35 * (1 - p)),
                          width: 2,
                        ),
                      ),
                    );
                  },
                ),
              Transform.rotate(
                angle: t * 2 * math.pi,
                child: const SizedBox(
                  width: 122,
                  height: 122,
                  child: CircularProgressIndicator(
                    value: 0.28,
                    strokeWidth: 3,
                    strokeCap: StrokeCap.round,
                    color: brand,
                  ),
                ),
              ),
              Container(
                width: 104 + 6 * breathe,
                height: 104 + 6 * breathe,
                decoration: BoxDecoration(shape: BoxShape.circle, color: brand),
              ),
              Transform.translate(
                offset: Offset(0, -5 * math.sin(t * 2 * math.pi * 2)),
                child: const Text('📍', style: TextStyle(fontSize: 44)),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// A check (or a bookmark, when it was already saved) that pops in on a flat mint disc.
class _Badge extends StatelessWidget {
  final bool already;
  const _Badge({required this.already});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: const Duration(milliseconds: 900),
    curve: Curves.elasticOut,
    builder: (_, t, child) => Transform.scale(scale: t, child: child),
    child: Container(
      width: 96,
      height: 96,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: already ? const Color(0xFF7D7BB8) : brand,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Icon(
        already ? Icons.bookmark_added_rounded : Icons.check_rounded,
        color: Colors.white,
        size: 50,
      ),
    ),
  );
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
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, _) => CustomPaint(painter: _ConfettiPainter(_c.value, _bits)),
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
                      fontSize: TextSize.title,
                      fontWeight: active ? FontWeight.w800 : FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Text(
                      detail,
                      key: ValueKey(detail),
                      style: TextStyle(
                        color: theme.hintColor,
                        fontSize: TextSize.small,
                      ),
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
              child: s.thumbnailUrl.isEmpty
                  ? Container(
                      color: brand.withValues(alpha: 0.12),
                      child: const Icon(Icons.play_arrow_rounded, color: brand),
                    )
                  : Image.network(
                      s.thumbnailUrl,
                      fit: BoxFit.cover,
                      cacheWidth: thumbDecodeWidth(context, 90),
                      errorBuilder: (_, _, _) => Container(
                        color: brand.withValues(alpha: 0.12),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: brand,
                        ),
                      ),
                    ),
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
                    fontSize: TextSize.small,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  (s.caption.isNotEmpty ? s.caption : s.title).trim(),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.hintColor,
                    fontSize: TextSize.small,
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

/// The way in for saves kept elsewhere: Instagram's saved posts, Google Maps lists, screenshots.
class _OldSaves extends StatelessWidget {
  const _OldSaves();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    const ink = Color(0xFFB9748C);
    return Semantics(
      button: true,
      label: 'Bring in your old saves',
      child: Pressable(
        feel: Haptics.tap,
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const ImportScreen()),
        ),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Row(
            children: [
              Stamp(
                size: 48,
                tilt: -4,
                color: Color.alphaBlend(
                  ink.withValues(alpha: dark ? 0.30 : 0.16),
                  theme.colorScheme.surface,
                ),
                child: Icon(
                  Icons.move_to_inbox_rounded,
                  color: dark ? const Color(0xFFE3A9BD) : ink,
                  size: 24,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Bring in your old saves',
                      style: display(TextSize.title),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Instagram saved posts, Google Maps lists, screenshots or a pile of links',
                      style: TextStyle(
                        color: theme.hintColor,
                        fontSize: TextSize.small,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: theme.hintColor),
            ],
          ),
        ),
      ),
    );
  }
}
