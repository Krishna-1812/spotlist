import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'ask.dart';
import 'place_sheet.dart';

/// Where old saves can come from.
enum ImportSource { instagram, google, screenshots, links }

const _igTone = Color(0xFFB9748C);
const _mapsTone = Color(0xFF3E9C86);
const _shotTone = Color(0xFF5A8DB8);
const _linkTone = Color(0xFFC9964F);

/// "Bring your saves home": pick where old saves are, then preview and start the import.
class ImportScreen extends StatelessWidget {
  const ImportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final past = s.imports.where((i) => !i.preview).toList();
    final hint = Theme.of(context).hintColor;
    return Scaffold(
      body: Stack(
        children: [
          SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 40),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: IconButton(
                    tooltip: 'Back',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                ),
                const SizedBox(height: 4),
                const _HeroStack(),
                const SizedBox(height: 22),
                FadeSlideIn(
                  child: Text(
                    'Bring your saves home',
                    style: display(TextSize.hero, weight: FontWeight.w800),
                  ),
                ),
                const SizedBox(height: 8),
                FadeSlideIn(
                  index: 1,
                  child: Text(
                    'All those reels you saved and never went to. Spotlist reads them and pins every place, in lists like the ones you made.',
                    style: TextStyle(
                      color: hint,
                      fontSize: TextSize.body,
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                for (final (i, src) in ImportSource.values.indexed)
                  FadeSlideIn(
                    index: i + 2,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _SourceCard(
                        source: src,
                        onTap: () => _choose(context, src),
                      ),
                    ),
                  ),
                if (past.isNotEmpty) ...[
                  const SectionLabel(
                    'Your imports',
                    padding: EdgeInsets.fromLTRB(4, 18, 4, 10),
                  ),
                  for (final job in past.take(6))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _PastImport(job: job),
                    ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.lock_rounded, size: 15, color: hint),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        "Only your saves are read. Nothing is posted, and your password never leaves Instagram or Google.",
                        style: TextStyle(color: hint, fontSize: TextSize.small),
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

  Future<void> _choose(BuildContext context, ImportSource src) async {
    Haptics.tap();
    switch (src) {
      case ImportSource.instagram:
      case ImportSource.google:
        await showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          builder: (_) => _GuideSheet(source: src),
        );
      case ImportSource.screenshots:
        await pickScreenshots(context);
      case ImportSource.links:
        await showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          builder: (_) => const _PasteLinksSheet(),
        );
    }
  }
}

/// Three tilted cards bobbing over each other: Instagram, Maps, a screenshot, all heading for your map.
class _HeroStack extends StatelessWidget {
  const _HeroStack();

  @override
  Widget build(BuildContext context) {
    Widget card(
      Color g,
      IconData icon,
      String label,
      double angle,
      Offset at,
      double lift,
    ) => Positioned(
      left: at.dx,
      top: at.dy,
      child: Floaty(
        lift: lift,
        child: Transform.rotate(
          angle: angle,
          child: Container(
            width: 112,
            height: 132,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: g,
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 24,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: Colors.white, size: 30),
                const Spacer(),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: display(
                      TextSize.body,
                      color: Colors.white,
                      weight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return SizedBox(
      height: 196,
      child: LayoutBuilder(
        builder: (context, box) {
          final mid = box.maxWidth / 2;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              card(
                _shotTone,
                Icons.photo_library_rounded,
                'Screenshots',
                -0.16,
                Offset(mid - 170, 26),
                5,
              ),
              card(
                _mapsTone,
                Icons.place_rounded,
                'Maps lists',
                0.14,
                Offset(mid + 58, 22),
                7,
              ),
              card(
                _igTone,
                Icons.bookmark_rounded,
                'Saved reels',
                -0.02,
                Offset(mid - 56, 2),
                9,
              ),
              Positioned(
                left: mid - 26,
                top: 140,
                child: Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: brandDeep,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.14),
                        blurRadius: 18,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.south_east_rounded,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SourceCard extends StatelessWidget {
  final ImportSource source;
  final VoidCallback onTap;
  const _SourceCard({required this.source, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final (g, icon, title, body) = switch (source) {
      ImportSource.instagram => (
        _igTone,
        Icons.bookmark_rounded,
        'Instagram saved posts',
        'Every reel and post in your Saved. Collections become lists.',
      ),
      ImportSource.google => (
        _mapsTone,
        Icons.place_rounded,
        'Google Maps lists',
        'Want to go, Favourites and your own lists, with their notes.',
      ),
      ImportSource.screenshots => (
        _shotTone,
        Icons.photo_library_rounded,
        'Screenshots',
        'Pick screenshots of reels, maps or chats. We find the places in them.',
      ),
      ImportSource.links => (
        _linkTone,
        Icons.link_rounded,
        'Paste a pile of links',
        'From Notes, or that chat with yourself full of reels.',
      ),
    };
    return Pressable(
      onTap: onTap,
      scale: 0.98,
      child: Panel(
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        child: Row(
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: g,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(icon, color: Colors.white, size: 27),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: display(TextSize.title, weight: FontWeight.w800),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    body,
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      fontSize: TextSize.small,
                      height: 1.3,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              color: Theme.of(context).hintColor,
            ),
          ],
        ),
      ),
    );
  }
}

class _PastImport extends StatelessWidget {
  final ImportJob job;
  const _PastImport({required this.job});

  @override
  Widget build(BuildContext context) {
    final status = job.running
        ? 'Reading · ${job.read} of ${job.inRun}'
        : job.paused
        ? '${job.staged} waiting for tomorrow'
        : '${job.places} ${job.places == 1 ? 'place' : 'places'} found';
    return Pressable(
      onTap: () => openImportProgress(context, job.id),
      scale: 0.98,
      child: Panel(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            _KindStamp(kind: job.kind, size: 42),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    job.label,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: TextSize.body,
                    ),
                  ),
                  Text(
                    status,
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      fontSize: TextSize.small,
                    ),
                  ),
                ],
              ),
            ),
            if (job.running)
              SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                  value: job.progress == 0 ? null : job.progress,
                  strokeWidth: 3,
                  color: brand,
                ),
              )
            else
              Icon(
                job.paused
                    ? Icons.pause_circle_rounded
                    : Icons.check_circle_rounded,
                color: job.paused ? const Color(0xFFC9964F) : leaf,
              ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ how to get the file
class _GuideSheet extends StatefulWidget {
  final ImportSource source;
  const _GuideSheet({required this.source});
  @override
  State<_GuideSheet> createState() => _GuideSheetState();
}

class _GuideSheetState extends State<_GuideSheet> {
  double? _sent; // upload progress 0..1 while sending
  bool _reading = false;

  bool get ig => widget.source == ImportSource.instagram;

  List<(String, String)> get steps => ig
      ? const [
          (
            'Open Download your information',
            'In Instagram: your profile, ☰, Accounts Center, Your information and permissions. Or tap the button below.',
          ),
          (
            'Choose Some of your information',
            'Tick only Saved (under Your Instagram activity). The file stays small.',
          ),
          (
            'Download to device, in JSON',
            'Date range: All time. Media quality: Low. Then Create files.',
          ),
          (
            'Wait for the email, then download',
            'Usually ready within an hour. Save the .zip to Files.',
          ),
          (
            'Come back and choose it',
            "Spotlist finds your saved posts and collections in the .zip.",
          ),
        ]
      : const [
          (
            'Open Google Takeout',
            'Signed in to the Google account you use for Maps.',
          ),
          (
            'Deselect all, then tick two',
            '"Saved" for your lists, and "Maps (your places)" for starred places.',
          ),
          (
            'Export once, as .zip',
            'Google emails you when it is ready, often within minutes.',
          ),
          ('Download the .zip', 'Save it to Files on your phone.'),
          (
            'Come back and choose it',
            'Each Maps list becomes a Spotlist list, notes included.',
          ),
        ];

  Future<void> _pick() async {
    Haptics.tap();
    final res = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip', 'json', 'csv', 'html'],
    );
    final f = res?.files.single;
    if (f == null || f.path == null || !mounted) return;
    final file = File(f.path!);
    final size = await file.length();
    setState(() => _sent = 0);
    final s = context.read<AppState>();
    try {
      final job = await s.api.importFile(
        f.name,
        file.openRead(),
        size,
        onSent: (n) {
          if (!mounted) return;
          final v = size == 0 ? 1.0 : n / size;
          if (v >= 1 && !_reading) setState(() => _reading = true);
          if ((v - (_sent ?? 0)).abs() > 0.01 || v >= 1)
            setState(() => _sent = v);
        },
      );
      if (!mounted) return;
      Haptics.success();
      Navigator.pop(context);
      await showImportPreview(context, job);
    } on ApiException catch (e) {
      Haptics.error();
      if (mounted) {
        setState(() {
          _sent = null;
          _reading = false;
        });
        toast(context, e.message);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final g = ig ? _igTone : _mapsTone;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: g,
                    borderRadius: BorderRadius.circular(15),
                  ),
                  child: Icon(
                    ig ? Icons.bookmark_rounded : Icons.place_rounded,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    ig ? 'Your Instagram saves' : 'Your Google Maps lists',
                    style: display(TextSize.heading, weight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              ig
                  ? "Instagram doesn't let apps read your Saved, but it gives you a copy. Five steps, once."
                  : "Google gives you a copy of your lists through Takeout. Five steps, once.",
              style: TextStyle(
                color: theme.hintColor,
                fontSize: TextSize.body,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 16),
            for (final (i, st) in steps.indexed)
              _Step(
                n: i + 1,
                title: st.$1,
                body: st.$2,
                last: i == steps.length - 1,
                tone: g,
              ),
            const SizedBox(height: 10),
            if (_sent != null)
              Panel(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _reading
                          ? 'Looking for your saves…'
                          : 'Sending your file… ${((_sent ?? 0) * 100).round()}%',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: _reading ? null : _sent,
                        minHeight: 8,
                        color: brand,
                        backgroundColor: brand.withValues(alpha: 0.15),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              SoftButton(
                label: ig
                    ? 'Open Download your information'
                    : 'Open Google Takeout',
                icon: Icons.open_in_new_rounded,
                height: 50,
                onTap: () => openUrl(
                  context,
                  ig
                      ? 'https://accountscenter.instagram.com/info_and_permissions/dyi/'
                      : 'https://takeout.google.com/',
                ),
              ),
              const SizedBox(height: 10),
              MainButton(
                label: 'Choose the downloaded file',
                icon: Icons.folder_open_rounded,
                onTap: _pick,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final int n;
  final String title, body;
  final bool last;
  final Color tone;
  const _Step({
    required this.n,
    required this.title,
    required this.body,
    required this.last,
    required this.tone,
  });

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Column(
          children: [
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
              child: Text(
                '$n',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: TextSize.small,
                ),
              ),
            ),
            if (!last)
              Expanded(
                child: Container(
                  width: 2,
                  margin: const EdgeInsets.symmetric(vertical: 3),
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
          ],
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(bottom: last ? 4 : 14, top: 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: TextSize.body,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: TextStyle(
                    color: Theme.of(context).hintColor,
                    fontSize: TextSize.small,
                    height: 1.35,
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

// ------------------------------------------------------------------ pasted links
class _PasteLinksSheet extends StatefulWidget {
  const _PasteLinksSheet();
  @override
  State<_PasteLinksSheet> createState() => _PasteLinksSheetState();
}

class _PasteLinksSheetState extends State<_PasteLinksSheet> {
  final text = TextEditingController();
  bool busy = false;
  int get count => RegExp(r'https?://\S+').allMatches(text.text).length;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    setState(() => busy = true);
    final job = await guard(
      context,
      () => context.read<AppState>().api.importLinks(text.text),
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (job == null) return;
    Haptics.success();
    Navigator.pop(context);
    await showImportPreview(context, job);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
    child: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Paste your links',
              style: display(TextSize.heading, weight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            Text(
              'Reels, TikToks, YouTube, Google Maps or articles. Paste as many as you like, with any text around them.',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: TextSize.body,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: text,
              minLines: 5,
              maxLines: 10,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'https://www.instagram.com/reel/…',
              ),
            ),
            const SizedBox(height: 12),
            MainButton(
              label: count == 0
                  ? 'Find the links'
                  : 'Find places in $count ${count == 1 ? 'link' : 'links'}',
              icon: Icons.travel_explore_rounded,
              busy: busy,
              onTap: count == 0 ? null : _go,
            ),
          ],
        ),
      ),
    ),
  );
}

// ------------------------------------------------------------------ screenshots
/// Pick screenshots and send them one by one; each is read as soon as it arrives.
Future<void> pickScreenshots(BuildContext context) async {
  final s = context.read<AppState>();
  final picked = await ImagePicker().pickMultiImage(
    limit: 30,
    imageQuality: 90,
    maxWidth: 2000,
  );
  if (picked.isEmpty || !context.mounted) return;
  final progress = ValueNotifier<int>(0);
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: Dialog(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ValueListenableBuilder<int>(
            valueListenable: progress,
            builder: (_, n, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const AskSpark(size: 64, spinning: true),
                const SizedBox(height: 16),
                Text(
                  'Sending ${math.min(n + 1, picked.length)} of ${picked.length}',
                  style: display(TextSize.heading),
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(value: n / picked.length, color: brand),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  ImportJob? job;
  String? error;
  for (final (i, x) in picked.indexed) {
    try {
      job = await s.api.importScreenshot(await x.readAsBytes());
      Haptics.tick();
    } on ApiException catch (e) {
      error = e.message;
      if (e.status == 429 || e.status == 503) break;
    }
    progress.value = i + 1;
  }
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();
  if (error != null) toast(context, error);
  if (job != null) {
    s.trackImport(job);
    Haptics.success();
    openImportProgress(context, job.id, replace: false);
  }
}

// ------------------------------------------------------------------ preview
Future<void> showImportPreview(BuildContext context, ImportJob job) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => _PreviewSheet(job: job),
    );

class _PreviewSheet extends StatefulWidget {
  final ImportJob job;
  const _PreviewSheet({required this.job});
  @override
  State<_PreviewSheet> createState() => _PreviewSheetState();
}

class _PreviewSheetState extends State<_PreviewSheet> {
  bool busy = false;

  Future<void> _start() async {
    setState(() => busy = true);
    final s = context.read<AppState>();
    final job = await guard(context, () => s.api.startImport(widget.job.id));
    if (!mounted) return;
    setState(() => busy = false);
    if (job == null) return;
    s.trackImport(job);
    Haptics.celebrate();
    Navigator.pop(context);
    openImportProgress(context, job.id);
  }

  @override
  Widget build(BuildContext context) {
    final j = widget.job;
    final hint = Theme.of(context).hintColor;
    final nothing = j.total == 0;
    final today = math.min(j.total, j.allowance);
    // each post takes a few seconds; several are read at once
    final minutes = math.max(1, (today * 5 / 3 / 60).ceil());
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: nothing
                  ? const _KindStamp(kind: 'done', size: 72)
                  : _KindStamp(kind: j.kind, size: 72),
            ),
            const SizedBox(height: 8),
            Center(
              child: nothing
                  ? Text(
                      'All caught up',
                      style: display(TextSize.hero, weight: FontWeight.w800),
                    )
                  : CountUp(
                      value: j.total,
                      style: display(TextSize.hero, weight: FontWeight.w800),
                      text: (n) => '$n ${n == 1 ? 'save' : 'saves'} found',
                    ),
            ),
            const SizedBox(height: 6),
            Text(
              nothing
                  ? 'Everything in this file is already in Spotlist${j.already > 0 ? ' (${j.already})' : ''}.'
                  : [
                      if (j.lists.length == 1)
                        'Your ${j.kind == 'instagram' ? 'collection' : 'list'} becomes a Spotlist list.'
                      else if (j.lists.length > 1)
                        'Your ${j.lists.length} ${j.kind == 'instagram' ? 'collections' : 'lists'} become Spotlist lists.',
                      if (j.already > 0)
                        '${j.already} already in Spotlist, skipped.',
                    ].join(' '),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: hint,
                fontSize: TextSize.body,
                height: 1.35,
              ),
            ),
            if (j.lists.isNotEmpty) ...[
              const SizedBox(height: 14),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final l in j.lists.take(12))
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: nameColor(l.title),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        '${l.title} · ${l.count}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: TextSize.small,
                        ),
                      ),
                    ),
                  if (j.lists.length > 12) Pill('+${j.lists.length - 12} more'),
                ],
              ),
            ],
            if (!nothing) ...[
              const SizedBox(height: 16),
              Panel(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const Icon(Icons.schedule_rounded, color: brand),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        j.total > j.allowance
                            ? (j.allowance == 0
                                  ? "You've used today's ${j.dailyLimit} imports. Start now and these wait for tomorrow."
                                  : "We'll bring in $today today (about $minutes min) and the other ${j.total - today} tomorrow.")
                            : 'About $minutes min. You can leave the app: it keeps going.',
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: TextSize.small,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (nothing)
              MainButton(label: 'Done', onTap: () => Navigator.pop(context))
            else
              MainButton(
                label: j.allowance == 0
                    ? 'Queue for tomorrow'
                    : 'Import $today ${today == 1 ? 'save' : 'saves'}',
                icon: Icons.download_rounded,
                busy: busy,
                onTap: j.allowance == 0 ? () => Navigator.pop(context) : _start,
              ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ progress
void openImportProgress(BuildContext context, int id, {bool replace = false}) {
  final route = MaterialPageRoute(builder: (_) => ImportProgressScreen(id: id));
  replace
      ? Navigator.pushReplacement(context, route)
      : Navigator.push(context, route);
}

class ImportProgressScreen extends StatefulWidget {
  final int id;
  const ImportProgressScreen({super.key, required this.id});
  @override
  State<ImportProgressScreen> createState() => _ImportProgressScreenState();
}

class _ImportProgressScreenState extends State<ImportProgressScreen> {
  ImportJob? job;
  Timer? _timer;
  final Set<int> _seen = {};
  final Set<int> _digging = {};
  bool _showFailures = false;
  String? error;
  late final AppState _app = context.read<AppState>();

  @override
  void initState() {
    super.initState();
    _app.watchingImport = widget.id;
    _load(first: true);
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (_app.watchingImport == widget.id) _app.watchingImport = null;
    super.dispose();
  }

  Future<void> _load({bool first = false}) async {
    try {
      final j = await _app.api.importJob(widget.id);
      if (!mounted) return;
      final fresh = j.recent.where((p) => !_seen.contains(p.id)).length;
      if (!first && fresh > 0) Haptics.drops(math.min(fresh, 4));
      _seen.addAll(j.recent.map((p) => p.id));
      final wasRunning = job?.running ?? false;
      setState(() {
        job = j;
        error = null;
      });
      if (wasRunning && !j.running) {
        Haptics.celebrate();
        _app.refreshAll();
      }
      if (!j.running && !first) _timer?.cancel();
      if (first && !j.running) _timer?.cancel();
    } on ApiException catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  Future<void> _stop() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop this import?'),
        content: const Text(
          'Places found so far stay saved. The posts not read yet are dropped.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep going'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Stop'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final j = await guard(context, () => _app.api.cancelImport(widget.id));
    if (j != null && mounted) {
      Haptics.thud();
      setState(() => job = j);
      _app.refreshAll();
    }
  }

  Future<void> _continue() async {
    final j = await guard(context, () => _app.api.startImport(widget.id));
    if (j != null && mounted) {
      Haptics.success();
      _app.trackImport(j);
      setState(() => job = j);
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => _load());
    }
  }

  Future<void> _dig(ImportFailure f) async {
    setState(() => _digging.add(f.id));
    final ok = await guard(
      context,
      () => _app.api.digImportItem(f.id).then((_) => true),
    );
    if (ok == true && mounted) {
      Haptics.tap();
      toast(context, 'Digging through the comments and the web…');
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => _load());
      _load();
    } else if (mounted) {
      setState(() => _digging.remove(f.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final j = job;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(j?.label ?? 'Import')),
      body: j == null
          ? Center(
              child: error != null
                  ? EmptyState(
                      icon: Icons.cloud_off_rounded,
                      title: "Couldn't load this import",
                      body: error!,
                    )
                  : const CircularProgressIndicator(color: brand),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
              children: [
                Center(child: _Ring(job: j)),
                const SizedBox(height: 18),
                Center(
                  child: Text(
                    j.running
                        ? (j.read == 0
                              ? 'Reading your saves…'
                              : 'Finding the places…')
                        : j.paused
                        ? 'Paused for today'
                        : j.places == 0
                        ? 'Finished'
                        : 'Your map just grew',
                    style: display(TextSize.heading, weight: FontWeight.w800),
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: Text(
                    j.running
                        ? 'You can leave this screen. Spotlist keeps going and pins appear on your map.'
                        : j.paused
                        ? '${j.staged} more ${j.staged == 1 ? 'save waits' : 'saves wait'} for tomorrow (${j.dailyLimit} a day).'
                        : '${j.read} ${j.read == 1 ? 'save' : 'saves'} read${j.already > 0 ? ', ${j.already} already here' : ''}.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: theme.hintColor,
                      fontSize: TextSize.body,
                      height: 1.35,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    _StatTile(
                      value: j.places,
                      label: j.places == 1 ? 'place found' : 'places found',
                      color: brand,
                    ),
                    const SizedBox(width: 10),
                    _StatTile(
                      value: j.lists.length,
                      label: j.lists.length == 1 ? 'list' : 'lists',
                      color: const Color(0xFF7D7BB8),
                    ),
                    const SizedBox(width: 10),
                    _StatTile(
                      value: j.failed,
                      label: 'no place',
                      color: const Color(0xFFC9964F),
                    ),
                  ],
                ),
                if (j.recent.isNotEmpty) ...[
                  const SectionLabel(
                    'Just found',
                    padding: EdgeInsets.fromLTRB(4, 22, 4, 8),
                  ),
                  for (final (i, p) in j.recent.take(12).indexed)
                    FadeSlideIn(
                      key: ValueKey('imp-${p.id}'),
                      index: i < 6 ? i : 0,
                      child: PlaceTile(
                        place: p,
                        divider: i > 0,
                        onTap: () => showPlaceSheet(context, p.id),
                      ),
                    ),
                ],
                if (j.failures.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Pressable(
                    scale: 0.98,
                    onTap: () => setState(() => _showFailures = !_showFailures),
                    child: Panel(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          const Text('🕵️', style: TextStyle(fontSize: 24)),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${j.failures.length} ${j.failures.length == 1 ? "post didn't" : "posts didn't"} name a place',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Text(
                                  'Tap Dig on one to search its comments and the web.',
                                  style: TextStyle(
                                    color: theme.hintColor,
                                    fontSize: TextSize.small,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          AnimatedRotation(
                            turns: _showFailures ? 0.5 : 0,
                            duration: const Duration(milliseconds: 200),
                            child: const Icon(Icons.expand_more_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: _showFailures
                        ? Column(
                            children: [
                              for (final f in j.failures.take(60))
                                _FailureRow(
                                  f: f,
                                  digging: _digging.contains(f.id),
                                  onDig: () => _dig(f),
                                ),
                            ],
                          )
                        : const SizedBox(width: double.infinity),
                  ),
                ],
                const SizedBox(height: 24),
                if (j.running)
                  SoftButton(
                    label: 'Stop import',
                    icon: Icons.stop_rounded,
                    height: 50,
                    onTap: _stop,
                  )
                else ...[
                  if (j.paused)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: SoftButton(
                        label: j.allowance > 0
                            ? 'Continue with the next ${math.min(j.staged, j.allowance)}'
                            : 'Continue tomorrow',
                        icon: Icons.play_arrow_rounded,
                        height: 50,
                        onTap: j.allowance > 0 ? _continue : null,
                      ),
                    ),
                  if (j.places > 0)
                    MainButton(
                      label: 'See them on the map',
                      icon: Icons.map_rounded,
                      onTap: () {
                        Haptics.pop();
                        _app.showOnMap(j.recent);
                        Navigator.of(context).popUntil((r) => r.isFirst);
                      },
                    ),
                ],
              ],
            ),
    );
  }
}

/// A big progress ring with the count in the middle; it spins softly while waiting for the first result.
class _Ring extends StatefulWidget {
  final ImportJob job;
  const _Ring({required this.job});
  @override
  State<_Ring> createState() => _RingState();
}

class _RingState extends State<_Ring> with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final j = widget.job;
    final track = Theme.of(
      context,
    ).colorScheme.outlineVariant.withValues(alpha: 0.5);
    return RepaintBoundary(
      child: SizedBox(
        width: 190,
        height: 190,
        child: TweenAnimationBuilder<double>(
          tween: Tween(
            end: j.running ? j.progress : (j.paused ? j.progress : 1),
          ),
          duration: const Duration(milliseconds: 700),
          curve: Curves.easeOutCubic,
          builder: (_, v, _) => AnimatedBuilder(
            animation: _spin,
            builder: (_, _) => CustomPaint(
              painter: _RingPainter(
                value: v,
                track: track,
                spin: j.running ? _spin.value : null,
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (j.running || j.paused)
                      CountUp(
                        value: j.read,
                        style: display(TextSize.hero, weight: FontWeight.w800),
                        text: (n) => '$n',
                      )
                    else
                      const Text('🎉', style: TextStyle(fontSize: 52)),
                    Text(
                      j.running || j.paused ? 'of ${j.inRun} read' : 'all done',
                      style: TextStyle(
                        color: Theme.of(context).hintColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double value;
  final Color track;
  final double? spin;
  _RingPainter({required this.value, required this.track, this.spin});

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 14.0;
    final rect = Offset.zero & size;
    final r = rect.deflate(stroke / 2);
    canvas.drawArc(
      r,
      0,
      math.pi * 2,
      false,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke,
    );
    final sweep = math.max(0.02, value) * math.pi * 2;
    final paint = Paint()
      ..color = brand
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = stroke;
    canvas.drawArc(r, -math.pi / 2, sweep, false, paint);
    if (spin != null) {
      // a comet running round the track while posts are being read
      final a = -math.pi / 2 + spin! * math.pi * 2;
      final c = r.center + Offset(math.cos(a), math.sin(a)) * (r.width / 2);
      canvas.drawCircle(
        c,
        stroke * 0.42,
        Paint()..color = Colors.white.withValues(alpha: 0.9),
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter o) =>
      o.value != value || o.spin != spin || o.track != track;
}

class _StatTile extends StatelessWidget {
  final int value;
  final String label;
  final Color color;
  const _StatTile({
    required this.value,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) => Expanded(
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        children: [
          CountUp(
            value: value,
            style: display(
              TextSize.heading,
              weight: FontWeight.w800,
              color: color,
            ),
            text: (n) => '$n',
          ),
          const SizedBox(height: 2),
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: TextSize.small,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).hintColor,
            ),
          ),
        ],
      ),
    ),
  );
}

class _FailureRow extends StatelessWidget {
  final ImportFailure f;
  final bool digging;
  final VoidCallback onDig;
  const _FailureRow({
    required this.f,
    required this.digging,
    required this.onDig,
  });

  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    final canDig =
        f.kind == 'instagram' ||
        f.kind == 'tiktok' ||
        f.kind == 'youtube' ||
        f.kind == 'web';
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              width: 48,
              height: 48,
              child: f.thumbnailUrl.isNotEmpty
                  ? Image.network(
                      f.thumbnailUrl,
                      fit: BoxFit.cover,
                      cacheWidth: thumbDecodeWidth(context, 48),
                      errorBuilder: (_, _, _) =>
                          Container(color: hint.withValues(alpha: 0.15)),
                    )
                  : Container(
                      color: hint.withValues(alpha: 0.12),
                      child: Icon(
                        Icons.image_not_supported_rounded,
                        color: hint,
                        size: 20,
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Pressable(
              scale: 0.99,
              onTap: f.url.startsWith('http')
                  ? () => openUrl(context, f.url)
                  : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    f.author.isNotEmpty
                        ? '@${f.author}'
                        : (f.title.isNotEmpty ? f.title : 'A saved post'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: TextSize.body,
                    ),
                  ),
                  Text(
                    f.error,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: hint,
                      fontSize: TextSize.small,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (canDig)
            digging
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: brand,
                    ),
                  )
                : TextButton(onPressed: onDig, child: const Text('Dig')),
        ],
      ),
    );
  }
}

/// Where an import came from, as a mint stamp with that source's icon.
class _KindStamp extends StatelessWidget {
  final String kind;
  final double size;
  const _KindStamp({required this.kind, required this.size});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final deep = dark ? brand : brandDeep;
    return Stamp(
      size: size,
      tilt: -3,
      color: Color.alphaBlend(
        brand.withValues(alpha: dark ? 0.22 : 0.13),
        theme.colorScheme.surface,
      ),
      frame: deep.withValues(alpha: 0.35),
      child: Icon(
        switch (kind) {
          'instagram' => Icons.photo_camera_rounded,
          'google' => Icons.map_rounded,
          'screenshots' => Icons.image_rounded,
          'links' => Icons.link_rounded,
          'done' => Icons.check_rounded,
          _ => Icons.inventory_2_rounded,
        },
        size: size * 0.46,
        color: deep,
      ),
    );
  }
}
