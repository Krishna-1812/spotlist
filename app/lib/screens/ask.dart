import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../api.dart';
import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'place_sheet.dart';
import 'safety.dart';

/// One turn of the conversation.
class ChatTurn {
  final bool mine;
  int? id; // the server's number for it, once it is saved
  String text;
  String status; // "Searching the web" while the answer is being looked up
  String error;
  bool streaming, voice, stopped;
  bool stored =
      false; // the server has kept the question (so "try again" can answer it again)
  List<Place> places; // saved places the answer points to
  List<ChatFile> files; // photos and PDFs attached to a question
  List<String> followups; // questions worth tapping next
  ChatTurn.mine(this.text, {this.files = const [], this.voice = false})
    : mine = true,
      status = '',
      error = '',
      streaming = false,
      stopped = false,
      places = const [],
      followups = const [];
  ChatTurn.answer()
    : mine = false,
      text = '',
      status = '',
      error = '',
      streaming = true,
      voice = false,
      stopped = false,
      places = const [],
      files = const [],
      followups = const [];
  ChatTurn.from(ChatMessage m)
    : id = m.id,
      mine = m.mine,
      text = m.text,
      status = '',
      error = '',
      streaming = false,
      voice = m.voice,
      stopped = m.stopped,
      places = m.places,
      files = m.files,
      followups = m.followups,
      stored = true;
}

/// The open chat lasts while the app is open, so leaving Ask and coming back keeps it. Every chat is also
/// saved on the server and can be reopened from the history.
class _Session {
  int owner = -1; // the sign-in this chat belongs to
  int? id;
  String title = '';
  final turns = <ChatTurn>[];
  void clear() {
    id = null;
    title = '';
    turns.clear();
  }
}

final _session = _Session();

/// Pictures picked on this phone, kept so a just-sent photo shows at once instead of downloading back.
final Map<int, Uint8List> _localPictures = {};

/// A photo or PDF picked for the next question, while it uploads.
class _Pending {
  final String name;
  final Uint8List? picture;
  final bool pdf;
  ChatFile? file;
  String error = '';
  _Pending(this.name, {this.picture, this.pdf = false});
  bool get uploading => file == null && error.isEmpty;
}

/// The answer as plain words, for copying, sharing and reading aloud.
String plainAnswer(String text) => text
    .replaceAllMapped(RegExp(r'\[\[\d+\|([^\]\n]{1,120})\]\]'), (m) => m[1]!)
    .replaceAll('**', '')
    .replaceAll('• ', '')
    .trim();

/// Ask Spotlist: questions about your own saves, by text, voice, photo or PDF, answered with tappable places.
class AskScreen extends StatefulWidget {
  final double? lat,
      lng; // where the person is looking, for "near me" questions
  final String? question; // ask this straight away, in a new chat
  const AskScreen({super.key, this.lat, this.lng, this.question});
  @override
  State<AskScreen> createState() => _AskScreenState();
}

class _AskScreenState extends State<AskScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  final _pending = <_Pending>[];
  StreamSubscription<Map<String, dynamic>>? _sub;
  bool _loadingChat = false;
  List<ChatSummary> _recent = const [];

  // voice
  final _stt = SpeechToText();
  bool _sttReady = false, _listening = false;
  String _heard = '';
  final _levels = ValueNotifier<double>(0);
  double
  _lo = 0,
  _hi =
      1; // the quietest and loudest sound so far, to scale the waveform to this phone
  DateTime _listenStart = DateTime.now();

  // reading answers aloud
  final _tts = FlutterTts();
  ChatTurn? _speaking;

  List<ChatTurn> get _turns => _session.turns;
  bool get _busy => _turns.isNotEmpty && _turns.last.streaming;
  bool get _uploading => _pending.any((p) => p.uploading);

  @override
  void initState() {
    super.initState();
    _input.addListener(() => setState(() {}));
    // someone else signed in on this phone: the last person's chat is not theirs to see
    final signIn = context.read<AppState>().session;
    if (_session.owner != signIn) {
      _session
        ..clear()
        ..owner = signIn;
      _localPictures.clear();
    }
    _setUpVoiceOut();
    final q = widget.question?.trim() ?? '';
    if (q.isNotEmpty) {
      _session.clear();
      afterFrame(() => _send(q));
    } else if (_turns.isNotEmpty) {
      _jumpToBottom();
    }
    _loadRecent();
  }

  @override
  void dispose() {
    _sub?.cancel();
    if (_busy) {
      _turns.last
        ..streaming = false
        ..stopped =
            true; // stopped by leaving; the server keeps what had arrived
    }
    if (_listening) _stt.cancel();
    _tts.stop();
    _levels.dispose();
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _setUpVoiceOut() async {
    _tts.setCompletionHandler(() {
      if (mounted) setState(() => _speaking = null);
    });
    _tts.setCancelHandler(() {
      if (mounted) setState(() => _speaking = null);
    });
    _tts.setErrorHandler((_) {
      if (mounted) setState(() => _speaking = null);
    });
    try {
      await _tts.setSpeechRate(Platform.isIOS ? 0.52 : 0.95);
      if (Platform.isIOS) {
        await _tts.setSharedInstance(true);
        await _tts.setIosAudioCategory(IosTextToSpeechAudioCategory.playback, [
          IosTextToSpeechAudioCategoryOptions.duckOthers,
          IosTextToSpeechAudioCategoryOptions.allowBluetooth,
          IosTextToSpeechAudioCategoryOptions.defaultToSpeaker,
        ], IosTextToSpeechAudioMode.spokenAudio);
      }
    } catch (_) {} // reading aloud is a nicety; the chat works without it
  }

  Future<void> _loadRecent() async {
    try {
      final r = await context.read<AppState>().api.chats();
      if (mounted) setState(() => _recent = r);
    } catch (_) {}
  }

  void _toBottom() {
    afterFrame(() {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  // the list builds lazily, so its end is only an estimate until the last
  // items are laid out: keep jumping until the end stops moving
  void _jumpToBottom([int tries = 6]) {
    afterFrame(() {
      if (!mounted || !_scroll.hasClients) return;
      final end = _scroll.position.maxScrollExtent;
      _scroll.jumpTo(end);
      if (tries <= 1) return;
      afterFrame(() {
        if (!mounted || !_scroll.hasClients) return;
        if (_scroll.position.maxScrollExtent != end) _jumpToBottom(tries - 1);
      });
    });
  }

  // ------------------------------------------------------------------ asking
  Future<void> _send(String q, {bool voice = false}) async {
    q = q.trim();
    final ready = [
      for (final p in _pending)
        if (p.file != null) p,
    ];
    if ((q.isEmpty && ready.isEmpty) || _busy || _uploading) return;
    Haptics.tap();
    _input.clear();
    for (final p in ready) {
      if (p.picture != null) _localPictures[p.file!.id] = p.picture!;
    }
    final files = [for (final p in ready) p.file!];
    final answer = ChatTurn.answer();
    setState(() {
      _pending.clear();
      _turns
        ..add(ChatTurn.mine(q, files: files, voice: voice))
        ..add(answer);
    });
    _toBottom();
    _listen(
      context.read<AppState>().api.ask(
        chatId: _session.id,
        text: q,
        fileIds: [for (final f in files) f.id],
        voice: voice,
        lat: widget.lat,
        lng: widget.lng,
      ),
      answer,
      speak: voice,
    );
  }

  /// Answer the chat's last question again: after an error, or to get a different answer.
  void _again() {
    if (_busy || _turns.length < 2) return;
    final last = _turns.last;
    final question = _turns[_turns.length - 2];
    if (_session.id == null || !(last.stored || question.stored)) {
      // the question never reached the server: send it again as it was
      setState(() => _turns.removeRange(_turns.length - 2, _turns.length));
      final restore = [
        for (final f in question.files)
          _Pending(f.name, picture: _localPictures[f.id], pdf: !f.isImage)
            ..file = f,
      ];
      _pending.addAll(restore);
      _send(question.text, voice: question.voice);
      return;
    }
    Haptics.tap();
    _tts.stop();
    final answer = ChatTurn.answer()..stored = true;
    setState(() {
      if (!last.mine) _turns.removeLast();
      _turns.add(answer);
    });
    _toBottom();
    _listen(
      context.read<AppState>().api.ask(
        chatId: _session.id,
        regenerate: true,
        lat: widget.lat,
        lng: widget.lng,
      ),
      answer,
    );
  }

  void _listen(
    Stream<Map<String, dynamic>> events,
    ChatTurn answer, {
    bool speak = false,
  }) {
    var first = true;
    void fail(String msg) {
      if (!mounted) return;
      Haptics.error();
      setState(() {
        answer.error = msg;
        answer.streaming = false;
        answer.status = '';
      });
    }

    _sub = events.listen(
      (ev) {
        if (!mounted) return;
        switch (ev['t']) {
          case 'chat':
            setState(() {
              _session.id = ev['id'] as int?;
              _session.title = '${ev['title'] ?? ''}';
              answer.stored = true;
              if (_turns.length >= 2) _turns[_turns.length - 2].stored = true;
            });
          case 'status':
            setState(() => answer.status = '${ev['text'] ?? ''}');
          case 'delta':
            if (first) {
              first = false;
              Haptics.pop();
            }
            setState(() {
              answer.status = '';
              answer.text += '${ev['text'] ?? ''}';
            });
            _toBottom();
          case 'done':
            Haptics.success();
            setState(() {
              if (ev['text'] is String) answer.text = ev['text'] as String;
              answer.id = ev['id'] as int?;
              answer.places = ((ev['places'] as List?) ?? [])
                  .map((e) => Place.fromJson(Map<String, dynamic>.from(e)))
                  .toList();
              answer.followups = ((ev['followups'] as List?) ?? [])
                  .cast<String>();
              answer.streaming = false;
            });
            _toBottom();
            _loadRecent();
            if (speak) _speak(answer);
          case 'error':
            fail(
              '${ev['message'] ?? "That answer didn't come through. Try asking again."}',
            );
        }
      },
      onError: (e) => fail(
        e is ApiException
            ? e.message
            : 'The answer stopped halfway. Check your connection and try again.',
      ),
      onDone: () {
        if (mounted && answer.streaming) {
          setState(() => answer.streaming = false);
          if (answer.text.isEmpty && answer.error.isEmpty) {
            fail('No answer came back. Try again.');
          }
        }
      },
    );
  }

  void _stop() {
    if (!_busy) return;
    _sub?.cancel();
    Haptics.thud();
    setState(() {
      _turns.last
        ..streaming = false
        ..stopped = true
        ..status = '';
    });
  }

  void _newChat() {
    _sub?.cancel();
    _tts.stop();
    Haptics.thud();
    setState(() {
      _session.clear();
      _pending.clear();
    });
    _loadRecent();
  }

  Future<void> _openChat(int id) async {
    if (id == _session.id && !_busy) return;
    _sub?.cancel();
    _tts.stop();
    setState(() => _loadingChat = true);
    try {
      final t = await context.read<AppState>().api.chat(id);
      if (!mounted) return;
      setState(() {
        _session
          ..clear()
          ..id = t.id
          ..title = t.title
          ..turns.addAll(t.messages.map(ChatTurn.from));
        _pending.clear();
      });
      _jumpToBottom();
    } catch (e) {
      if (mounted) toast(context, friendlyError(e), kind: ToastKind.bad);
    } finally {
      if (mounted) setState(() => _loadingChat = false);
    }
  }

  Future<void> _history() async {
    Haptics.tap();
    FocusScope.of(context).unfocus();
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: false,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _HistorySheet(
        current: _session.id,
        onGone: (ids) {
          if (_session.id == null || !ids.contains(_session.id)) return;
          if (mounted) setState(_session.clear);
        },
      ),
    );
    _loadRecent();
    if (picked != null) _openChat(picked);
  }

  Future<void> _rename() async {
    final id = _session.id;
    if (id == null) return;
    final name = await askChatName(context, _session.title);
    if (name == null || !mounted) return;
    final api = context.read<AppState>().api;
    final ok = await guard(context, () async {
      await api.editChat(id, title: name);
      return true;
    });
    if (ok == true && mounted) setState(() => _session.title = name);
  }

  // ------------------------------------------------------------------ attachments
  Future<void> _attach() async {
    Haptics.tap();
    FocusScope.of(context).unfocus();
    if (_pending.length >= 4) {
      toast(context, 'Up to 4 photos or PDFs per question');
      return;
    }
    final how = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (_) => const _AttachSheet(),
    );
    if (how == null || !mounted) return;
    final room = 4 - _pending.length;
    try {
      if (how == 'photos') {
        final picked = await ImagePicker().pickMultiImage(
          limit: math.max(2, room),
          maxWidth: 1800,
          imageQuality: 86,
        );
        for (final x in picked.take(room)) {
          _upload(x.name, await x.readAsBytes(), picture: true);
        }
      } else if (how == 'camera') {
        final x = await ImagePicker().pickImage(
          source: ImageSource.camera,
          maxWidth: 1800,
          imageQuality: 86,
        );
        if (x != null) _upload('Photo', await x.readAsBytes(), picture: true);
      } else {
        final res = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: const [
            'pdf',
            'jpg',
            'jpeg',
            'png',
            'webp',
            'heic',
          ],
          allowMultiple: true,
          withData: true,
        );
        for (final f in (res?.files ?? const <PlatformFile>[]).take(room)) {
          final bytes =
              f.bytes ??
              (f.path == null ? null : await File(f.path!).readAsBytes());
          if (bytes == null) continue;
          final pdf = f.name.toLowerCase().endsWith('.pdf');
          _upload(f.name, bytes, picture: !pdf);
        }
      }
    } on PlatformException {
      if (mounted) {
        toast(
          context,
          how == 'camera'
              ? 'Allow the camera for Spotlist in Settings to take a photo'
              : 'Allow Spotlist to see your photos in Settings',
        );
      }
    }
  }

  Future<void> _upload(
    String name,
    Uint8List bytes, {
    required bool picture,
  }) async {
    if (!mounted) return;
    final p = _Pending(name, picture: picture ? bytes : null, pdf: !picture);
    setState(() => _pending.add(p));
    try {
      final f = await context.read<AppState>().api.chatFile(name, bytes);
      if (!mounted) return;
      Haptics.tick();
      setState(() => p.file = f);
    } catch (e) {
      if (!mounted) return;
      Haptics.error();
      setState(() => p.error = friendlyError(e));
      toast(context, p.error, kind: ToastKind.bad);
    }
  }

  // ------------------------------------------------------------------ voice in
  Future<void> _startVoice() async {
    if (_busy || _listening) return;
    Haptics.tap();
    FocusScope.of(context).unfocus();
    _tts.stop();
    if (!_sttReady) {
      try {
        _sttReady = await _stt.initialize(
          onError: _onVoiceError,
          onStatus: _onVoiceStatus,
        );
      } catch (_) {
        _sttReady = false;
      }
    }
    if (!mounted) return;
    if (!_sttReady) {
      toast(
        context,
        "Spotlist can't hear you yet. Allow the microphone and speech recognition for Spotlist in Settings.",
      );
      return;
    }
    setState(() {
      _listening = true;
      _heard = '';
      _lo = 0;
      _hi = 1;
      _listenStart = DateTime.now();
    });
    _levels.value = 0;
    try {
      await _stt.listen(
        onResult: _onSpeech,
        onSoundLevelChange: _onLevel,
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          listenMode: ListenMode.dictation,
          listenFor: const Duration(seconds: 60),
          pauseFor: const Duration(seconds: 3),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _listening = false);
    }
  }

  void _onLevel(double l) {
    // phones report loudness on different scales: stretch it to what this one has given so far
    if (l < _lo) _lo = l;
    if (l > _hi) _hi = l;
    final v = ((l - _lo) / (_hi - _lo)).clamp(0.0, 1.0);
    _levels.value = _levels.value * 0.45 + v * 0.55;
  }

  void _onSpeech(SpeechRecognitionResult r) {
    if (!mounted || !_listening) return;
    setState(() => _heard = r.recognizedWords);
    if (r.finalResult) _finishVoice(send: true);
  }

  void _onVoiceStatus(String status) {
    if (!mounted || !_listening) return;
    if (status == SpeechToText.doneStatus ||
        status == SpeechToText.notListeningStatus) {
      // it stopped on its own (a pause): send what was heard, if anything
      Future.delayed(const Duration(milliseconds: 350), () {
        if (!mounted || !_listening) return;
        final heard = _heard.trim().isNotEmpty;
        _finishVoice(send: heard);
        if (!heard) {
          toast(context, "I didn't hear anything. Tap the mic and try again.");
        }
      });
    }
  }

  void _onVoiceError(SpeechRecognitionError e) {
    if (!mounted || !_listening) return;
    final heard = _heard.trim();
    if (heard.isNotEmpty) {
      _finishVoice(send: true);
      return;
    }
    setState(() => _listening = false);
    Haptics.warning();
    toast(
      context,
      e.errorMsg.contains('permission')
          ? 'Allow the microphone and speech recognition for Spotlist in Settings'
          : "I didn't catch that. Tap the mic and try again.",
    );
  }

  Future<void> _finishVoice({required bool send}) async {
    if (!_listening) return;
    final words = _heard.trim();
    setState(() => _listening = false);
    try {
      if (send) {
        await _stt.stop();
      } else {
        Haptics.tap();
        await _stt.cancel();
      }
    } catch (_) {}
    if (send && words.isNotEmpty) _send(words, voice: true);
  }

  // ------------------------------------------------------------------ voice out, copy, share, lists
  Future<void> _speak(ChatTurn t) async {
    if (_speaking == t) {
      await _tts.stop();
      if (mounted) setState(() => _speaking = null);
      return;
    }
    Haptics.tap();
    await _tts.stop();
    if (!mounted) return;
    setState(() => _speaking = t);
    try {
      await _tts.speak(plainAnswer(t.text));
    } catch (_) {
      if (mounted) setState(() => _speaking = null);
    }
  }

  void _copy(ChatTurn t) {
    Haptics.tick();
    Clipboard.setData(ClipboardData(text: plainAnswer(t.text)));
    toast(context, 'Copied', kind: ToastKind.good);
  }

  Future<void> _share(ChatTurn t, BuildContext from) async {
    Haptics.tap();
    final box = from.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        text: plainAnswer(t.text),
        sharePositionOrigin: box == null || !box.hasSize
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }

  Future<void> _makeList(ChatTurn t) async {
    final s = context.read<AppState>();
    final title = await askChatName(
      context,
      _session.title.isEmpty
          ? 'From Ask Spotlist'
          : _session.title.trim().replaceAll(RegExp(r'[?!.]+$'), ''),
      heading: 'Make a list',
      action: 'Make list',
      hint: '${t.places.length} places go in it',
    );
    if (title == null || !mounted) return;
    final made = await guard(context, () async {
      final c = await s.api.createCollection(title, emoji: '🧭');
      await s.api.addToCollection(c.id, [for (final p in t.places) p.id]);
      return c;
    });
    if (made == null || !mounted) return;
    Haptics.success();
    toast(
      context,
      'Made "$title" with ${t.places.length} places',
      kind: ToastKind.good,
    );
    s.refreshCollections().catchError((_) {});
  }

  void _open(int id) {
    Haptics.tap();
    FocusScope.of(context).unfocus();
    showPlaceSheet(context, id);
  }

  void _viewPicture(ChatFile f) {
    Haptics.tap();
    final api = context.read<AppState>().api;
    final local = _localPictures[f.id];
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.92),
      builder: (_) => GestureDetector(
        onTap: () => Navigator.pop(context),
        child: SafeArea(
          child: Stack(
            children: [
              Positioned.fill(
                child: InteractiveViewer(
                  maxScale: 5,
                  child: Center(
                    child: Hero(
                      tag: 'chatfile${f.id}',
                      child: local != null
                          ? Image.memory(local)
                          : Image.network(
                              api.full(f.url),
                              loadingBuilder: (_, child, p) => p == null
                                  ? child
                                  : const CircularProgressIndicator(
                                      color: Colors.white,
                                    ),
                              errorBuilder: (_, _, _) => const Text(
                                "Couldn't load this picture.",
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: IconButton.filledTonal(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ suggestions
  /// Questions worth asking, picked from what they've actually saved.
  List<String> _suggestions(AppState s) {
    final ps = s.places;
    if (ps.isEmpty) {
      return [
        'How do I save places from Instagram?',
        'What can you help me with?',
      ];
    }
    final out = <String>[];
    String? topCity(bool Function(Place) f) {
      final counts = <String, int>{};
      for (final p in ps.where(f)) {
        if (p.city.isNotEmpty) counts[p.city] = (counts[p.city] ?? 0) + 1;
      }
      if (counts.isEmpty) return null;
      return (counts.entries.toList()..sort((a, b) => b.value - a.value))
          .first
          .key;
    }

    bool eats(Place p) =>
        const {'restaurant', 'food', 'cafe', 'bar'}.contains(p.type);
    final foodCity = topCity(eats);
    if (foodCity != null) out.add('Where should I eat in $foodCity?');
    if (ps.any((p) => p.type == 'nature' || p.type == 'activity')) {
      out.add('Tell me about the treks and outdoor spots I saved');
    }
    final city = topCity((_) => true);
    if (city != null) out.add('Plan a perfect day in $city from my saves');
    if (ps.any((p) => p.liked && !p.visited)) {
      out.add("What have I liked but not been to yet?");
    }
    out.add('What did I save most recently?');
    return out.take(4).toList();
  }

  // ------------------------------------------------------------------ layout
  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final keyboard = MediaQuery.of(context).viewInsets.bottom;
    return Scaffold(
      body: Stack(
        children: [
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                _topBar(theme),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: _loadingChat
                        ? const Center(
                            key: ValueKey('loading'),
                            child: AskSpark(size: 44, spinning: true),
                          )
                        : _turns.isEmpty
                        ? KeyedSubtree(
                            key: const ValueKey('empty'),
                            child: _empty(s, theme, dark),
                          )
                        : ListView.builder(
                            key: ValueKey('chat${_session.id}'),
                            controller: _scroll,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.fromLTRB(14, 8, 14, 16),
                            itemCount: _turns.length,
                            itemBuilder: (_, i) => _turn(i, theme, dark),
                          ),
                  ),
                ),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 240),
                  switchInCurve: Curves.easeOutCubic,
                  transitionBuilder: (child, a) => FadeTransition(
                    opacity: a,
                    child: SizeTransition(
                      sizeFactor: a,
                      axisAlignment: 1,
                      child: child,
                    ),
                  ),
                  child: _listening
                      ? _voicePanel(theme, dark, keyboard)
                      : _composer(theme, dark, keyboard),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _topBar(ThemeData theme) {
    final titled = _session.id != null && _session.title.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 8, 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.pop(context),
          ),
          AskSpark(size: 30, spinning: _busy),
          const SizedBox(width: 10),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: titled ? _rename : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (titled)
                    Text(
                      _session.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: display(18, weight: FontWeight.w800),
                    )
                  else
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Ask Spotlist',
                        style: display(22, weight: FontWeight.w800),
                      ),
                    ),
                  if (titled)
                    Text(
                      'Ask Spotlist · saved',
                      style: TextStyle(
                        color: theme.hintColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                ],
              ),
            ),
          ),
          _TopButton(
            tooltip: 'Your chats',
            icon: Icons.history_rounded,
            onTap: _history,
          ),
          const SizedBox(width: 6),
          _TopButton(
            tooltip: 'New chat',
            icon: Icons.edit_note_rounded,
            onTap: _turns.isEmpty && _pending.isEmpty ? null : _newChat,
          ),
        ],
      ),
    );
  }

  Widget _empty(AppState s, ThemeData theme, bool dark) {
    final n = s.places.length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        // a compass stamp, stuck on crooked, bobbing gently
        Center(
          child: Floaty(
            lift: 6,
            child: paperStamp(
              '🧭',
              size: 92,
              ink: brandDeep,
              tilt: -6,
              elevation: 4,
            ),
          ),
        ),
        const SizedBox(height: 18),
        FadeSlideIn(
          child: Text(
            'ASK YOUR MAP',
            textAlign: TextAlign.center,
            style: tagStyle(context, color: theme.colorScheme.primary),
          ),
        ),
        const SizedBox(height: 8),
        FadeSlideIn(
          index: 1,
          child: Text(
            bigText(context)
                ? 'Ask anything about your saves'
                : 'Ask anything about\nyour saves',
            textAlign: TextAlign.center,
            style: display(30, weight: FontWeight.w800),
          ),
        ),
        const SizedBox(height: 10),
        FadeSlideIn(
          index: 2,
          child: Text(
            n == 0
                ? 'Save a few reels first, then ask me to find them, compare them or plan a day out.'
                : 'I know ${n == 1 ? 'your saved place' : 'all $n of your places'}, what each post said and where it was found.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: theme.hintColor,
              height: 1.45,
              fontSize: 15,
            ),
          ),
        ),
        const SizedBox(height: 22),
        FadeSlideIn(
          index: 3,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _WayTile(
                    icon: Icons.mic_rounded,
                    title: 'Say it',
                    sub: 'Ask out loud',
                    tone: brandDeep,
                    onTap: _startVoice,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _WayTile(
                    icon: Icons.photo_library_rounded,
                    title: 'Show it',
                    sub: 'Photo or PDF',
                    tone: const Color(0xFFD7735A),
                    onTap: _attach,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _WayTile(
                    icon: Icons.history_rounded,
                    title: 'Pick up',
                    sub: _recent.isEmpty
                        ? 'Your chats'
                        : '${_recent.length} saved chat${_recent.length == 1 ? '' : 's'}',
                    tone: const Color(0xFF7D7BB8),
                    onTap: _history,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),
        FadeSlideIn(
          index: 4,
          child: Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 10),
            child: Text(
              'TRY ASKING',
              style: TextStyle(
                color: theme.hintColor,
                fontSize: 12,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.1,
              ),
            ),
          ),
        ),
        for (final (i, q) in _suggestions(s).indexed)
          FadeSlideIn(
            index: 5 + i,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: Pressable(
                onTap: () => _send(q),
                child: Panel(
                  radius: BorderRadius.circular(18),
                  padding: const EdgeInsets.fromLTRB(16, 13, 14, 13),
                  child: Row(
                    children: [
                      Icon(
                        Icons.chat_bubble_outline_rounded,
                        color: theme.colorScheme.primary,
                        size: 18,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          q,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.north_east_rounded,
                        size: 17,
                        color: theme.hintColor,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (_recent.isNotEmpty) ...[
          const SizedBox(height: 16),
          FadeSlideIn(
            index: 9,
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(
                    'RECENT CHATS',
                    style: TextStyle(
                      color: theme.hintColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.1,
                    ),
                  ),
                ),
                const Spacer(),
                TextButton(onPressed: _history, child: const Text('See all')),
              ],
            ),
          ),
          for (final (i, c) in _recent.take(3).indexed)
            FadeSlideIn(
              index: 10 + i,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _ChatRow(chat: c, onTap: () => _openChat(c.id)),
              ),
            ),
        ],
      ],
    );
  }

  Widget _turn(int i, ThemeData theme, bool dark) {
    final t = _turns[i];
    final last = i == _turns.length - 1;
    if (t.mine) return _question(t);
    final card = dark ? midnightCard : paperCard;
    final done = !t.streaming && t.error.isEmpty;
    return FadeSlideIn(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 6, 20, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: AskSpark(size: 28, spinning: t.streaming),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: AnimatedSize(
                    duration: const Duration(milliseconds: 200),
                    alignment: Alignment.topLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: card,
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(6),
                          topRight: Radius.circular(22),
                          bottomLeft: Radius.circular(22),
                          bottomRight: Radius.circular(22),
                        ),
                        border: t.error.isNotEmpty
                            ? Border.all(color: rose.withValues(alpha: 0.5))
                            : Border.all(
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: dark ? 0.06 : 0.04,
                                ),
                              ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: dark ? 0.3 : 0.07,
                            ),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: _answerBody(t, theme, last),
                    ),
                  ),
                ),
              ],
            ),
            if (t.places.isNotEmpty) ...[
              const SizedBox(height: 10),
              SizedBox(
                height: 52 + wordsRoom(context, 40),
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(left: 36),
                  itemCount: t.places.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (_, i) => FadeSlideIn(
                    index: i,
                    child: _PlaceCard(
                      place: t.places[i],
                      onTap: () => _open(t.places[i].id),
                    ),
                  ),
                ),
              ),
            ],
            if (done && t.text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 30, top: 6),
                child: _actions(t, last, theme),
              ),
            if (done && last && t.followups.isNotEmpty) ...[
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(left: 36),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (k, q) in t.followups.indexed)
                      FadeSlideIn(
                        index: k + 1,
                        child: _FollowChip(text: q, onTap: () => _send(q)),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _report(ChatTurn t) async {
    // One that was stopped halfway is saved without telling us its number: look it up by where it stands.
    if (t.id == null) {
      final chat = await guard(
        context,
        () => context.read<AppState>().api.chat(_session.id!),
      );
      if (chat == null || !mounted) return;
      final fromEnd = _turns.length - _turns.indexOf(t);
      final at = chat.messages.length - fromEnd;
      if (at < 0 || chat.messages[at].mine) {
        toast(context, "This answer wasn't kept, so there's nothing to report");
        return;
      }
      t.id = chat.messages[at].id;
      if (t.id == null) return;
    }
    await showReport(context, Reported.answer, t.id!, what: 'this answer');
  }

  Widget _actions(ChatTurn t, bool last, ThemeData theme) {
    final speaking = _speaking == t;
    return Wrap(
      spacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _ActionIcon(
          icon: Icons.copy_rounded,
          tooltip: 'Copy',
          onTap: () => _copy(t),
        ),
        Builder(
          builder: (bc) => _ActionIcon(
            icon: Icons.ios_share_rounded,
            tooltip: 'Share',
            onTap: () => _share(t, bc),
          ),
        ),
        _ActionIcon(
          icon: speaking ? Icons.stop_circle_rounded : Icons.volume_up_rounded,
          tooltip: speaking ? 'Stop reading' : 'Read aloud',
          active: speaking,
          onTap: () => _speak(t),
        ),
        if (last)
          _ActionIcon(
            icon: Icons.refresh_rounded,
            tooltip: 'Answer again',
            onTap: _busy ? null : _again,
          ),
        if (_session.id != null)
          _ActionIcon(
            icon: Icons.outlined_flag_rounded,
            tooltip: 'Report this answer',
            onTap: _busy ? null : () => _report(t),
          ),
        if (t.places.length >= 2)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Pressable(
              onTap: () => _makeList(t),
              child: Container(
                constraints: const BoxConstraints(minHeight: 40),
                padding: const EdgeInsets.fromLTRB(11, 6, 14, 6),
                decoration: BoxDecoration(
                  color: brand.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.playlist_add_rounded,
                      size: 17,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Make a list',
                      style: TextStyle(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _question(ChatTurn t) {
    return Align(
      alignment: Alignment.centerRight,
      child: FadeSlideIn(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(48, 6, 0, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (t.files.isNotEmpty)
                Padding(
                  padding: EdgeInsets.only(bottom: t.text.isEmpty ? 0 : 6),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final f in t.files)
                        f.isImage
                            ? _SentPicture(
                                file: f,
                                local: _localPictures[f.id],
                                big: t.files.length == 1,
                                onTap: () => _viewPicture(f),
                              )
                            : _SentPdf(file: f),
                    ],
                  ),
                ),
              if (t.text.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: brandDeep,
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(22),
                      topRight: Radius.circular(22),
                      bottomLeft: Radius.circular(22),
                      bottomRight: Radius.circular(6),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.10),
                        blurRadius: 14,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        if (t.voice)
                          const WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Padding(
                              padding: EdgeInsets.only(right: 6),
                              child: Icon(
                                Icons.graphic_eq_rounded,
                                size: 16,
                                color: Colors.white70,
                              ),
                            ),
                          ),
                        TextSpan(text: t.text),
                      ],
                    ),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 15.5,
                      height: 1.35,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _answerBody(ChatTurn t, ThemeData theme, bool last) {
    if (t.error.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (t.text.isNotEmpty) ...[
            _Rich(text: t.text, onPlace: _open),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              const Icon(Icons.error_outline_rounded, color: rose, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  t.error,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          if (last) ...[
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: _busy ? null : _again,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Try again'),
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 44),
                padding: EdgeInsets.zero,
              ),
            ),
          ],
        ],
      );
    }
    if (t.text.isEmpty && t.stopped) {
      return Text(
        'You stopped this answer.',
        style: TextStyle(color: theme.hintColor, fontWeight: FontWeight.w600),
      );
    }
    if (t.text.isEmpty) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const _Dots(),
          if (t.status.isNotEmpty) ...[
            const SizedBox(width: 10),
            Icon(
              Icons.travel_explore_rounded,
              size: 16,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                '${t.status}…',
                style: TextStyle(
                  color: theme.hintColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Rich(text: t.text, onPlace: _open, cursor: t.streaming),
        if (t.stopped && !t.streaming)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Stopped here',
              style: TextStyle(
                color: theme.hintColor,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
      ],
    );
  }

  Widget _composer(ThemeData theme, bool dark, double keyboard) {
    final typed = _input.text.trim().isNotEmpty;
    final ready = _pending.any((p) => p.file != null);
    final canSend = (typed || ready) && !_busy && !_uploading;
    final Widget trailing;
    if (_busy) {
      trailing = _RoundButton(
        key: const ValueKey('stop'),
        tooltip: 'Stop',
        onTap: _stop,
        filled: true,
        child: Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: inkOn(actionColor(context)),
            borderRadius: BorderRadius.circular(3.5),
          ),
        ),
      );
    } else if (typed || _pending.isNotEmpty) {
      trailing = _RoundButton(
        key: const ValueKey('send'),
        tooltip: 'Send',
        onTap: canSend ? () => _send(_input.text) : null,
        filled: canSend,
        child: _uploading
            ? const Padding(
                padding: EdgeInsets.all(13),
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  color: brand,
                ),
              )
            : Icon(
                Icons.arrow_upward_rounded,
                color: canSend ? inkOn(actionColor(context)) : theme.hintColor,
              ),
      );
    } else {
      trailing = _RoundButton(
        key: const ValueKey('mic'),
        tooltip: 'Ask out loud',
        onTap: _startVoice,
        filled: true,
        child: Icon(Icons.mic_rounded, color: inkOn(actionColor(context))),
      );
    }
    return Padding(
      key: const ValueKey('composer'),
      padding: EdgeInsets.fromLTRB(
        12,
        6,
        12,
        10 + (keyboard > 0 ? 0 : MediaQuery.of(context).padding.bottom),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            child: _pending.isEmpty
                ? const SizedBox(width: double.infinity)
                : SizedBox(
                    height: 86,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
                      itemCount: _pending.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 10),
                      itemBuilder: (_, i) => _PendingTile(
                        p: _pending[i],
                        onRemove: () {
                          Haptics.tick();
                          setState(() => _pending.removeAt(i));
                        },
                      ),
                    ),
                  ),
          ),
          Panel(
            radius: BorderRadius.circular(30),
            padding: const EdgeInsets.fromLTRB(5, 5, 5, 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _RoundButton(
                  tooltip: 'Attach a photo or PDF',
                  onTap: _busy ? null : _attach,
                  child: Icon(
                    Icons.add_rounded,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.8),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _input,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: 5,
                    maxLength: 1500,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (v) => _send(v),
                    decoration: InputDecoration(
                      hintText: _pending.isNotEmpty
                          ? 'Ask about this…'
                          : 'Ask about your saves…',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      counterText: '',
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 13),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  transitionBuilder: (c, a) =>
                      ScaleTransition(scale: a, child: c),
                  child: trailing,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _voicePanel(ThemeData theme, bool dark, double keyboard) {
    return Padding(
      key: const ValueKey('voice'),
      padding: EdgeInsets.fromLTRB(
        12,
        6,
        12,
        10 + (keyboard > 0 ? 0 : MediaQuery.of(context).padding.bottom),
      ),
      child: Panel(
        radius: BorderRadius.circular(30),
        padding: const EdgeInsets.fromLTRB(18, 16, 14, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const _LiveDot(),
                const SizedBox(width: 8),
                Text(
                  'Listening',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.85),
                  ),
                ),
                const Spacer(),
                _Elapsed(since: _listenStart),
              ],
            ),
            const SizedBox(height: 10),
            AnimatedSize(
              duration: const Duration(milliseconds: 160),
              alignment: Alignment.topLeft,
              child: Text(
                _heard.isEmpty ? 'Ask about your saves…' : _heard,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 18,
                  height: 1.35,
                  fontWeight: FontWeight.w700,
                  color: _heard.isEmpty ? theme.hintColor : null,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                _RoundButton(
                  tooltip: 'Cancel',
                  onTap: () => _finishVoice(send: false),
                  child: Icon(
                    Icons.close_rounded,
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.8),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(height: 46, child: _Waveform(level: _levels)),
                ),
                const SizedBox(width: 12),
                _RoundButton(
                  tooltip: 'Send',
                  onTap: _heard.trim().isEmpty
                      ? null
                      : () => _finishVoice(send: true),
                  filled: _heard.trim().isNotEmpty,
                  child: Icon(
                    Icons.arrow_upward_rounded,
                    color: _heard.trim().isNotEmpty
                        ? inkOn(actionColor(context))
                        : theme.hintColor,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Ask for a chat's (or a new list's) name. Returns null when cancelled.
Future<String?> askChatName(
  BuildContext context,
  String current, {
  String heading = 'Rename chat',
  String action = 'Save',
  String? hint,
}) async {
  final c = TextEditingController(text: current);
  final out = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(heading),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: c,
            autofocus: true,
            maxLength: 60,
            textCapitalization: TextCapitalization.sentences,
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
          if (hint != null)
            Text(hint, style: TextStyle(color: Theme.of(ctx).hintColor)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, c.text),
          child: Text(action),
        ),
      ],
    ),
  );
  final t = out?.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
  return (t == null || t.isEmpty) ? null : t;
}

// ------------------------------------------------------------------ pieces
class _TopButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;
  const _TopButton({required this.tooltip, required this.icon, this.onTap});
  @override
  Widget build(BuildContext context) {
    final on = Theme.of(context).colorScheme.onSurface;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Pressable(
        onTap: onTap,
        label: tooltip,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: onTap == null ? 0.35 : 1,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: on.withValues(alpha: 0.06),
              border: Border.all(color: on.withValues(alpha: 0.08)),
            ),
            child: Icon(icon, size: 21, color: on.withValues(alpha: 0.85)),
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  final String tooltip;
  final VoidCallback? onTap;
  final bool filled;
  final Widget child;
  const _RoundButton({
    super.key,
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.filled = false,
  });
  @override
  Widget build(BuildContext context) {
    final on = Theme.of(context).colorScheme.onSurface;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Pressable(
        onTap: onTap,
        label: tooltip,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          width: 46,
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: filled ? actionColor(context) : on.withValues(alpha: 0.07),
            shape: BoxShape.circle,
            boxShadow: filled
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.14),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// One of the three ways to ask, on the empty screen.
class _WayTile extends StatelessWidget {
  final IconData icon;
  final String title, sub;
  final Color tone;
  final VoidCallback onTap;
  const _WayTile({
    required this.icon,
    required this.title,
    required this.sub,
    required this.tone,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    child: Panel(
      radius: BorderRadius.circular(20),
      padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // each way in is a little stamp in its own ink
          Stamp(
            size: 40,
            color: tone,
            frame: Colors.white.withValues(alpha: 0.55),
            child: Icon(icon, color: Colors.white, size: 20),
          ),
          const SizedBox(height: 10),
          WholeWords(
            child: Text(title, style: display(16, weight: FontWeight.w800)),
          ),
          const SizedBox(height: 2),
          // shrink rather than cut off on narrow phones ("Photo or P…" on a 360 dp Android)
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              sub,
              maxLines: 1,
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _ActionIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;
  const _ActionIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });
  @override
  Widget build(BuildContext context) {
    final hint = Theme.of(context).hintColor;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Pressable(
        onTap: onTap,
        label: tooltip,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active ? brand.withValues(alpha: 0.15) : Colors.transparent,
          ),
          child: Icon(
            icon,
            size: 18,
            color: active
                ? Theme.of(context).colorScheme.primary
                : (onTap == null ? hint.withValues(alpha: 0.4) : hint),
          ),
        ),
      ),
    );
  }
}

class _FollowChip extends StatelessWidget {
  final String text;
  final VoidCallback onTap;
  const _FollowChip({required this.text, required this.onTap});
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Pressable(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 42),
        padding: const EdgeInsets.fromLTRB(11, 8, 14, 8),
        decoration: BoxDecoration(
          color: dark
              ? Colors.white.withValues(alpha: 0.05)
              : Colors.white.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: brand.withValues(alpha: dark ? 0.45 : 0.35),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.subdirectory_arrow_right_rounded,
              size: 16,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                text,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A photo or PDF waiting to go with the next question.
class _PendingTile extends StatelessWidget {
  final _Pending p;
  final VoidCallback onRemove;
  const _PendingTile({required this.p, required this.onRemove});
  @override
  Widget build(BuildContext context) {
    final Widget face = p.picture != null
        ? Image.memory(p.picture!, fit: BoxFit.cover, width: 72, height: 72)
        : Container(
            width: 72,
            height: 72,
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
            decoration: const BoxDecoration(color: Color(0xFFD7735A)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.picture_as_pdf_rounded,
                  color: Colors.white,
                  size: 22,
                ),
                const Spacer(),
                WholeWords(
                  child: Text(
                    p.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10.5,
                      height: 1.15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          );
    return SizedBox(
      width: 80,
      height: 80,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            bottom: 0,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Stack(
                children: [
                  face,
                  if (p.uploading || p.error.isNotEmpty)
                    Container(
                      width: 72,
                      height: 72,
                      color: Colors.black.withValues(alpha: 0.45),
                      alignment: Alignment.center,
                      child: p.uploading
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.4,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.error_rounded,
                              color: Colors.white,
                            ),
                    ),
                ],
              ),
            ),
          ),
          Positioned(
            right: -8,
            top: -8,
            child: Pressable(
              onTap: onRemove,
              label: 'Remove ${p.name}',
              child: Container(
                width: 24,
                height: 24,
                margin: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.75),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                child: const Icon(
                  Icons.close_rounded,
                  size: 14,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SentPicture extends StatelessWidget {
  final ChatFile file;
  final Uint8List? local;
  final bool big;
  final VoidCallback onTap;
  const _SentPicture({
    required this.file,
    required this.local,
    required this.big,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) {
    final api = context.read<AppState>().api;
    final w = big ? 210.0 : 120.0;
    final ratio = file.width > 0 && file.height > 0
        ? (file.height / file.width).clamp(0.6, 1.4)
        : 1.0;
    final h = big ? w * ratio : w;
    return Pressable(
      onTap: onTap,
      child: Hero(
        tag: 'chatfile${file.id}',
        child: Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.18),
                blurRadius: 12,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: local != null
              ? Image.memory(local!, fit: BoxFit.cover)
              : Image.network(
                  api.full(file.url),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(
                    color: Theme.of(context).hintColor.withValues(alpha: 0.15),
                    child: const Icon(Icons.broken_image_rounded),
                  ),
                ),
        ),
      ),
    );
  }
}

class _SentPdf extends StatelessWidget {
  final ChatFile file;
  const _SentPdf({required this.file});
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final kb = (file.size / 1024).round();
    final size = kb >= 1024 ? '${(kb / 1024).toStringAsFixed(1)} MB' : '$kb KB';
    return Container(
      constraints: const BoxConstraints(maxWidth: 240),
      padding: const EdgeInsets.fromLTRB(10, 10, 14, 10),
      decoration: BoxDecoration(
        color: dark ? midnightCard : paperCard,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: Theme.of(context).hintColor.withValues(alpha: 0.15),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: const Color(0xFFD7735A),
            ),
            child: const Icon(
              Icons.picture_as_pdf_rounded,
              color: Colors.white,
              size: 21,
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                Text(
                  [
                    'PDF',
                    if (file.pages > 0)
                      '${file.pages} page${file.pages == 1 ? '' : 's'}',
                    size,
                  ].join(' · '),
                  style: TextStyle(
                    color: Theme.of(context).hintColor,
                    fontSize: 12.5,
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

/// Choose where an attachment comes from.
class _AttachSheet extends StatelessWidget {
  const _AttachSheet();
  @override
  Widget build(BuildContext context) {
    Widget row(
      String key,
      IconData icon,
      String title,
      String sub,
      Color tone,
    ) => Pressable(
      onTap: () => Navigator.pop(context, key),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(15),
                color: tone,
              ),
              child: Icon(icon, color: Colors.white),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  WholeWords(
                    child: Text(
                      title,
                      style: display(17, weight: FontWeight.w800),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    sub,
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      fontSize: 13.5,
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
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Panel(
          radius: BorderRadius.circular(28),
          padding: const EdgeInsets.fromLTRB(20, 12, 16, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4.5,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: Theme.of(context).hintColor.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Text(
                'Show Spotlist something',
                style: display(21, weight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                'A screenshot of a post, a menu, a sign or a whole trip plan. Ask about it and Spotlist connects it to your saves.',
                style: TextStyle(
                  color: Theme.of(context).hintColor,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 10),
              row(
                'photos',
                Icons.photo_library_rounded,
                'Photos',
                'Screenshots and pictures, up to 4',
                const Color(0xFFD7735A),
              ),
              row(
                'camera',
                Icons.photo_camera_rounded,
                'Take a photo',
                'A menu, a sign, where you are',
                const Color(0xFF5A8DB8),
              ),
              row(
                'files',
                Icons.description_rounded,
                'PDF or file',
                'Itineraries, bookings, guides',
                const Color(0xFF7D7BB8),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The red dot that says the mic is on.
class _LiveDot extends StatefulWidget {
  const _LiveDot();
  @override
  State<_LiveDot> createState() => _LiveDotState();
}

class _LiveDotState extends State<_LiveDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, _) => Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: rose,
        boxShadow: [
          BoxShadow(
            color: rose.withValues(alpha: 0.5 * (1 - _c.value)),
            blurRadius: 0,
            spreadRadius: 6 * _c.value,
          ),
        ],
      ),
    ),
  );
}

class _Elapsed extends StatefulWidget {
  final DateTime since;
  const _Elapsed({required this.since});
  @override
  State<_Elapsed> createState() => _ElapsedState();
}

class _ElapsedState extends State<_Elapsed> {
  late final Timer _t = Timer.periodic(
    const Duration(milliseconds: 500),
    (_) => setState(() {}),
  );
  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = DateTime.now().difference(widget.since).inSeconds;
    return Text(
      '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}',
      style: TextStyle(
        color: Theme.of(context).hintColor,
        fontWeight: FontWeight.w700,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }
}

/// Bars that rise with your voice and breathe gently while you think.
class _Waveform extends StatefulWidget {
  final ValueNotifier<double> level;
  const _Waveform({required this.level});
  @override
  State<_Waveform> createState() => _WaveformState();
}

class _WaveformState extends State<_Waveform>
    with SingleTickerProviderStateMixin {
  static const _n = 26;
  final _bars = List<double>.filled(_n, 0);
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 1))
        ..addListener(_tick)
        ..repeat();
  var _frame = 0;

  void _tick() {
    if (++_frame % 3 != 0) return; // about 20 steps a second
    setState(() {
      for (var i = 0; i < _n - 1; i++) {
        _bars[i] = _bars[i + 1];
      }
      _bars[_n - 1] = widget.level.value;
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _WavePainter(
      bars: _bars,
      phase: _c.value,
      reduce: MediaQuery.of(context).disableAnimations,
      color: Theme.of(context).colorScheme.primary,
    ),
  );
}

class _WavePainter extends CustomPainter {
  final List<double> bars;
  final double phase;
  final bool reduce;
  final Color color;
  _WavePainter({
    required this.bars,
    required this.phase,
    required this.reduce,
    required this.color,
  });
  @override
  void paint(Canvas canvas, Size size) {
    final n = bars.length;
    final gap = size.width / n;
    final w = math.min(4.0, gap * 0.55);
    final mid = size.height / 2;
    final paint = Paint();
    for (var i = 0; i < n; i++) {
      final breathe = reduce
          ? 0.0
          : 0.10 + 0.08 * math.sin((phase * 2 * math.pi) + i * 0.55);
      final v = math.max(bars[i], breathe);
      final h = math.max(w, v * size.height * 0.95);
      final x = gap * i + (gap - w) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, mid - h / 2, w, h),
          Radius.circular(w / 2),
        ),
        paint..color = color.withValues(alpha: 0.35 + 0.65 * (i / n)),
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => true;
}

/// A saved chat in a list.
class _ChatRow extends StatelessWidget {
  final ChatSummary chat;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool current;
  const _ChatRow({
    required this.chat,
    required this.onTap,
    this.onLongPress,
    this.current = false,
  });
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final g = nameColor(chat.title);
    return Pressable(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Panel(
        radius: BorderRadius.circular(18),
        padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: g,
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(
                chat.files > 0
                    ? Icons.photo_rounded
                    : Icons.chat_bubble_rounded,
                color: Colors.white,
                size: 19,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (chat.pinned)
                        const Padding(
                          padding: EdgeInsets.only(right: 4),
                          child: Icon(
                            Icons.push_pin_rounded,
                            size: 14,
                            color: brand,
                          ),
                        ),
                      Expanded(
                        child: Text(
                          chat.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _when(chat.updated),
                        style: TextStyle(color: theme.hintColor, fontSize: 12),
                      ),
                    ],
                  ),
                  if (chat.preview.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      chat.preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: theme.hintColor, fontSize: 13),
                    ),
                  ],
                ],
              ),
            ),
            if (current)
              const Padding(
                padding: EdgeInsets.only(left: 8),
                child: Icon(
                  Icons.radio_button_checked_rounded,
                  color: brand,
                  size: 18,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

String _when(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final ago = today.difference(day).inDays;
  if (ago == 0) {
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'am' : 'pm'}';
  }
  if (ago == 1) return 'Yesterday';
  if (ago < 7) {
    return const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d.weekday -
        1];
  }
  const m = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${d.day} ${m[d.month - 1]}';
}

String _group(DateTime d) {
  final now = DateTime.now();
  final ago = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(d.year, d.month, d.day)).inDays;
  if (ago <= 0) return 'Today';
  if (ago == 1) return 'Yesterday';
  if (ago < 7) return 'This week';
  if (ago < 31) return 'This month';
  return 'Earlier';
}

/// Every saved chat: search, open, rename, pin, delete.
class _HistorySheet extends StatefulWidget {
  final int? current;
  final void Function(Set<int> ids) onGone; // chats deleted here
  const _HistorySheet({required this.current, required this.onGone});
  @override
  State<_HistorySheet> createState() => _HistorySheetState();
}

class _HistorySheetState extends State<_HistorySheet> {
  final _q = TextEditingController();
  List<ChatSummary>? _chats;
  String _error = '';
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await context.read<AppState>().api.chats(q: _q.text);
      if (mounted) {
        setState(() {
          _chats = r;
          _error = '';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  void _search(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 280), _load);
  }

  Future<void> _menu(ChatSummary c) async {
    Haptics.select();
    final api = context.read<AppState>().api;
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Panel(
            radius: BorderRadius.circular(26),
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
                  child: Text(
                    c.title,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: display(17, weight: FontWeight.w800),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.edit_rounded),
                  title: const Text('Rename'),
                  onTap: () => Navigator.pop(ctx, 'rename'),
                ),
                ListTile(
                  leading: Icon(
                    c.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
                  ),
                  title: Text(c.pinned ? 'Unpin' : 'Pin to the top'),
                  onTap: () => Navigator.pop(ctx, 'pin'),
                ),
                ListTile(
                  leading: Icon(Icons.delete_rounded, color: dangerInk(ctx)),
                  title: Text(
                    'Delete',
                    style: TextStyle(color: dangerInk(ctx)),
                  ),
                  onTap: () => Navigator.pop(ctx, 'delete'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || pick == null) return;
    if (pick == 'rename') {
      final name = await askChatName(context, c.title);
      if (name == null || !mounted) return;
      await guard(context, () => api.editChat(c.id, title: name));
    } else if (pick == 'pin') {
      await guard(context, () => api.editChat(c.id, pinned: !c.pinned));
    } else if (pick == 'delete') {
      if (await _sureDelete(c)) await _delete(c);
      return;
    }
    _load();
  }

  /// One chat is gone for good once deleted, so ask first (a stray swipe is easy).
  Future<bool> _sureDelete(ChatSummary c) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this chat?'),
        content: Text(
          '"${c.title.isEmpty ? 'Untitled chat' : c.title}" and any photos or PDFs in it are deleted for good. Your saved places stay.',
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
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return sure == true && mounted;
  }

  Future<void> _delete(ChatSummary c) async {
    final api = context.read<AppState>().api;
    setState(() => _chats = [...?_chats]..removeWhere((x) => x.id == c.id));
    Haptics.thud();
    final ok = await guard(context, () async {
      await api.deleteChat(c.id);
      return true;
    });
    if (ok == true) {
      widget.onGone({c.id});
    } else {
      _load();
    }
  }

  Future<void> _deleteAll() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete every chat?'),
        content: const Text(
          'All your Ask Spotlist chats and the photos and PDFs in them are deleted for good. Your saved places stay.',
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
            child: const Text('Delete all'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final api = context.read<AppState>().api;
    final ids = {for (final c in _chats ?? const <ChatSummary>[]) c.id};
    final ok = await guard(context, () async {
      await api.deleteAllChats();
      return true;
    });
    if (ok == true) {
      Haptics.thud();
      widget.onGone(ids.isEmpty ? {?widget.current} : ids);
      if (mounted) setState(() => _chats = []);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final chats = _chats;
    final rows = <Widget>[];
    if (chats != null) {
      String? last;
      for (final (i, c) in chats.indexed) {
        final g = c.pinned ? 'Pinned' : _group(c.updated);
        if (g != last) {
          rows.add(
            Padding(
              padding: EdgeInsets.fromLTRB(6, rows.isEmpty ? 4 : 16, 6, 8),
              child: Text(
                g.toUpperCase(),
                style: TextStyle(
                  color: theme.hintColor,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.1,
                ),
              ),
            ),
          );
          last = g;
        }
        rows.add(
          FadeSlideIn(
            index: math.min(i, 8),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Dismissible(
                key: ValueKey('chat${c.id}'),
                direction: DismissDirection.endToStart,
                confirmDismiss: (_) => _sureDelete(c),
                onDismissed: (_) => _delete(c),
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 22),
                  decoration: BoxDecoration(
                    color: const Color(0xFFC02F3A),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.delete_rounded, color: Colors.white),
                      SizedBox(width: 6),
                      Text(
                        'Delete',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
                child: _ChatRow(
                  chat: c,
                  current: c.id == widget.current,
                  onTap: () => Navigator.pop(context, c.id),
                  onLongPress: () => _menu(c),
                ),
              ),
            ),
          ),
        );
      }
    }
    return DraggableScrollableSheet(
      initialChildSize: 0.86,
      minChildSize: 0.5,
      maxChildSize: 0.96,
      expand: false,
      builder: (_, scroll) => Container(
        decoration: BoxDecoration(
          color: dark ? midnight : paper,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 30),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4.5,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: theme.hintColor.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
                Row(
                  children: [
                    const AskSpark(size: 30),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Your chats',
                        style: display(26, weight: FontWeight.w800),
                      ),
                    ),
                    if ((chats ?? const []).isNotEmpty && _q.text.isEmpty)
                      TextButton(
                        onPressed: _deleteAll,
                        style: TextButton.styleFrom(foregroundColor: danger),
                        child: const Text('Delete all'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Kept until you delete them. Hold a chat to rename or pin it, swipe left to delete.',
                  style: TextStyle(
                    color: theme.hintColor,
                    fontSize: 13.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 14),
                Panel(
                  radius: BorderRadius.circular(18),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: TextField(
                    controller: _q,
                    onChanged: _search,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      icon: Icon(Icons.search_rounded, color: theme.hintColor),
                      hintText: 'Search your chats',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      suffixIcon: _q.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () {
                                _q.clear();
                                _load();
                              },
                            ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (_error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error, textAlign: TextAlign.center),
                  )
                else if (chats == null)
                  const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: AskSpark(size: 40, spinning: true)),
                  )
                else if (chats.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 30, 20, 20),
                    child: Column(
                      children: [
                        Icon(
                          _q.text.isEmpty
                              ? Icons.forum_rounded
                              : Icons.search_off_rounded,
                          size: 44,
                          color: theme.hintColor.withValues(alpha: 0.6),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _q.text.isEmpty
                              ? 'No chats yet'
                              : 'Nothing matches "${_q.text}"',
                          style: display(19, weight: FontWeight.w800),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _q.text.isEmpty
                              ? 'Everything you ask is kept here so you can pick it up later.'
                              : 'Search looks through chat names, questions and answers.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: theme.hintColor),
                        ),
                      ],
                    ),
                  )
                else
                  ...rows,
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// What of a streaming answer is shown so far (see [_Rich]).
@visibleForTesting
String answerShown(String text) => _Rich.visible(text);

/// The answer's text: **bold**, and [[id|Name]] as tappable place chips. While streaming, an unfinished chip or
/// bold marker at the end is held back until it completes, so nothing flickers in as raw brackets.
class _Rich extends StatelessWidget {
  final String text;
  final void Function(int id) onPlace;
  final bool cursor;
  const _Rich({required this.text, required this.onPlace, this.cursor = false});

  static final _token = RegExp(
    r'\[\[(\d+)\|([^\]\n]{1,120})\]\]|\*\*(.+?)\*\*',
  );

  static String visible(String t) {
    final open = t.lastIndexOf('[[');
    if (open >= 0 && !t.substring(open).contains(']]'))
      t = t.substring(0, open);
    if ('**'.allMatches(t).length.isOdd)
      t = t.substring(0, t.lastIndexOf('**'));
    return t;
  }

  @override
  Widget build(BuildContext context) {
    final base = DefaultTextStyle.of(
      context,
    ).style.copyWith(fontSize: 15.5, height: 1.45);
    final t = visible(text);
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _token.allMatches(t)) {
      if (m.start > at) spans.add(TextSpan(text: t.substring(at, m.start)));
      if (m.group(1) != null) {
        final id = int.parse(m.group(1)!);
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _PlaceChip(
              name: m.group(2)!.trim(),
              onTap: () => onPlace(id),
            ),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: m.group(3),
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        );
      }
      at = m.end;
    }
    if (at < t.length) spans.add(TextSpan(text: t.substring(at)));
    if (cursor) {
      spans.add(
        const WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: _Cursor(),
        ),
      );
    }
    return Text.rich(TextSpan(style: base, children: spans));
  }
}

class _PlaceChip extends StatelessWidget {
  final String name;
  final VoidCallback onTap;
  const _PlaceChip({required this.name, required this.onTap});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 1),
    child: Pressable(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(6, 3, 10, 3),
        decoration: BoxDecoration(
          color: brand.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: brand.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.place_rounded,
              size: 15,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 3),
            Flexible(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w800,
                  fontSize: 14.5,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A saved place the answer pointed to.
class _PlaceCard extends StatelessWidget {
  final Place place;
  final VoidCallback onTap;
  const _PlaceCard({required this.place, required this.onTap});
  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    child: Panel(
      radius: BorderRadius.circular(20),
      padding: const EdgeInsets.all(10),
      child: SizedBox(
        width: 210,
        child: Row(
          children: [
            PlaceStamp(place, size: 54, tilt: stampTilt(place.id, max: 4)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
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
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (place.liked)
                        const Icon(
                          Icons.favorite_rounded,
                          size: 13,
                          color: rose,
                        ),
                      if (place.visited)
                        const Icon(
                          Icons.check_circle_rounded,
                          size: 13,
                          color: leaf,
                        ),
                      if (place.liked || place.visited)
                        const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          place.line,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Theme.of(context).hintColor,
                            fontSize: 12.5,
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
      ),
    ),
  );
}

/// The Ask Spotlist mark: a mint compass. Its needle turns while an answer is coming.
class AskSpark extends StatefulWidget {
  final double size;
  final bool glow, spinning;
  const AskSpark({
    super.key,
    required this.size,
    this.glow = false,
    this.spinning = false,
  });
  @override
  State<AskSpark> createState() => _AskSparkState();
}

class _AskSparkState extends State<AskSpark>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  );

  @override
  void initState() {
    super.initState();
    if (widget.spinning) _c.repeat();
  }

  @override
  void didUpdateWidget(AskSpark old) {
    super.didUpdateWidget(old);
    if (widget.spinning) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return AnimatedBuilder(
      animation: _c,
      builder: (_, _) {
        final t = _c.value * 2 * math.pi;
        return Container(
          width: s,
          height: s,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: brandDeep,
            boxShadow: widget.glow
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          // the compass needle turns while an answer is on its way
          child: Transform.rotate(
            angle: widget.spinning && !calm(context) ? t : 0,
            child: Icon(
              Icons.explore_rounded,
              color: Colors.white,
              size: s * 0.52,
            ),
          ),
        );
      },
    );
  }
}

/// Three dots bouncing while the answer is being thought up.
class _Dots extends StatefulWidget {
  const _Dots();
  @override
  State<_Dots> createState() => _DotsState();
}

class _DotsState extends State<_Dots> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 22,
    child: AnimatedBuilder(
      animation: _c,
      builder: (_, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Transform.translate(
              offset: Offset(
                0,
                -5 * math.max(0, math.sin((_c.value - i * 0.15) * 2 * math.pi)),
              ),
              child: Container(
                width: 8,
                height: 8,
                margin: const EdgeInsets.symmetric(horizontal: 2.5),
                decoration: BoxDecoration(
                  color: Color.lerp(brand, aqua, i / 2),
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// A soft blinking caret at the end of a streaming answer.
class _Cursor extends StatefulWidget {
  const _Cursor();
  @override
  State<_Cursor> createState() => _CursorState();
}

class _CursorState extends State<_Cursor> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _c,
    child: Container(
      width: 8,
      height: 16,
      margin: const EdgeInsets.only(left: 2),
      decoration: BoxDecoration(
        color: brand,
        borderRadius: BorderRadius.circular(3),
      ),
    ),
  );
}
