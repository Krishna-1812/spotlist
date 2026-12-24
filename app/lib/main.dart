import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'haptics.dart';
import 'map_kit.dart';
import 'models.dart';
import 'screens/add_link.dart';
import 'screens/collections.dart';
import 'screens/friends.dart';
import 'screens/home.dart';
import 'screens/import.dart';
import 'screens/onboarding.dart';
import 'screens/safety.dart';
import 'share_inbox.dart';
import 'state.dart';
import 'theme.dart';
import 'toaster.dart';
import 'ui.dart';

final navKey = GlobalKey<NavigatorState>();
final messengerKey = GlobalKey<ScaffoldMessengerState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Every screen is laid out for a phone held upright.
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  // shown with the rest under You, Open-source licences
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'Plus Jakarta Sans',
      'Bricolage Grotesque',
    ], await rootBundle.loadString('assets/google_fonts/OFL.txt'));
  });
  final state = AppState();
  await Future.wait([
    state.init(),
    // only the first launch of a version has work to do here; never keep anyone waiting for it
    prepareMapKit().timeout(const Duration(seconds: 2), onTimeout: () {}),
  ]);
  runApp(
    ChangeNotifierProvider.value(value: state, child: const SpotlistApp()),
  );
}

class SpotlistApp extends StatefulWidget {
  const SpotlistApp({super.key});
  @override
  State<SpotlistApp> createState() => _SpotlistAppState();
}

class _SpotlistAppState extends State<SpotlistApp> with WidgetsBindingObserver {
  StreamSubscription? _shareSub;
  StreamSubscription? _linkSub;
  String? _queuedShare;
  String? _queuedInvite; // a spotlist://join link that arrived before sign-up
  String? _queuedFriend; // an add-me code that arrived before sign-up
  String?
  _lastLinkText; // app_links can report the launch link twice (initial + stream)
  DateTime _lastLinkAt = DateTime(0);

  Timer? _inboxCheck;
  bool _inboxBannerUp = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduleInboxCheck();
    context.read<AppState>().onBackgroundSettled = _onBackgroundSettled;
    context.read<AppState>().onImportFinished = _onImportFinished;
    // A link shared from another app while Spotlist is running...
    _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen(
      _onShared,
      onError: (_) {},
    );
    // ...or the one that launched it.
    ReceiveSharingIntent.instance.getInitialMedia().then((files) {
      _onShared(files);
      ReceiveSharingIntent.instance.reset();
    });
    // iPhone: the share extension opens spotlist://share?text=<what was shared>.
    final links = AppLinks();
    _linkSub = links.uriLinkStream.listen(_onLink, onError: (_) {});
    links.getInitialLink().then((u) {
      if (u != null) _onLink(u);
    });
  }

  void _onLink(Uri uri) {
    // The link came straight through, so the copy the share extension left on the clipboard is dealt with.
    ShareInbox.markHandled();
    _hideInboxBanner();
    if (uri.host == 'share') _adoptKey(uri.queryParameters['key']);
    _onSharedText(uri.toString());
  }

  /// iPhone: the share sheet's key, handed over with the link the first time, so the next share saves by itself.
  Future<void> _adoptKey(String? key) async {
    if (key == null || !await ShareInbox.leftSomething() || !mounted) return;
    await context.read<AppState>().adoptShareKey(key);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final app = context.read<AppState>();
    if (state == AppLifecycleState.resumed) {
      _scheduleInboxCheck();
      app.refreshIfStale();
    } else if (state == AppLifecycleState.paused) {
      app.settleRemovals(); // anything just removed is final now
    }
  }

  /// The same link twice within a moment is one share reported twice. Later, it is someone sharing it again.
  bool _justHandled(String text) {
    final now = DateTime.now();
    final again =
        text == _lastLinkText &&
        now.difference(_lastLinkAt) < const Duration(seconds: 4);
    _lastLinkText = text;
    _lastLinkAt = now;
    return again;
  }

  /// iPhone: if the share sheet couldn't open Spotlist, offer to save the link it left behind. Waits a moment so a
  /// link that is arriving the normal way gets here first and cancels this.
  void _scheduleInboxCheck() {
    _inboxCheck?.cancel();
    _inboxCheck = Timer(const Duration(milliseconds: 1500), () async {
      if (!mounted || _inboxBannerUp || !context.read<AppState>().signedIn)
        return;
      if (!await ShareInbox.hasNew() || !mounted) return;
      _inboxBannerUp = true;
      messengerKey.currentState?.showMaterialBanner(
        MaterialBanner(
          leading: Container(
            width: 40,
            height: 40,
            decoration: const BoxDecoration(
              color: brand,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.ios_share_rounded,
              color: Colors.white,
              size: 20,
            ),
          ),
          content: const Text(
            'Save the link you just shared?',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          actions: [
            TextButton(
              onPressed: () {
                ShareInbox.markHandled();
                _hideInboxBanner();
              },
              child: const Text('Not now'),
            ),
            FilledButton(
              onPressed: () async {
                _hideInboxBanner();
                final (text, key) = await ShareInbox.take();
                if (!mounted) return;
                if (key != null) {
                  unawaited(context.read<AppState>().adoptShareKey(key));
                }
                if (text == null) {
                  Toasts.show(
                    "Couldn't read the link. Tap the + and paste it there.",
                    kind: ToastKind.bad,
                  );
                } else {
                  _onSharedText(text);
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      );
    });
  }

  /// A link left to finish in the background is done: say so with a feel and a way to see it.
  void _onBackgroundSettled(LinkSource s) {
    if (s.failed || s.places.isEmpty) {
      Haptics.warning();
      final whose = s.author.isNotEmpty ? "@${s.author}'s post" : 'a link';
      Toasts.show(
        s.retrying
            ? "Couldn't read $whose just now. Spotlist will keep trying."
            : "Couldn't find a place in $whose.",
        kind: s.retrying ? ToastKind.plain : ToastKind.bad,
        action: s.retrying ? null : 'Look',
        onAction: () => navKey.currentState?.push(
          MaterialPageRoute(builder: (_) => const AddLinkScreen()),
        ),
      );
      return;
    }
    Haptics.celebrate();
    final n = s.places.length;
    Toasts.show(
      n == 1 ? 'Pinned ${s.places.first.name}' : 'Pinned $n places',
      kind: ToastKind.good,
      action: 'See',
      onAction: () {
        final app = context.read<AppState>();
        navKey.currentState?.popUntil((r) => r.isFirst);
        app.showOnMap(s.places);
      },
    );
  }

  /// An import of old saves finished while its screen wasn't showing.
  void _onImportFinished(ImportJob j) {
    Haptics.celebrate();
    Toasts.show(
      j.places == 0
          ? '${j.label}: finished, no new places'
          : '${j.label}: ${j.places} ${j.places == 1 ? 'place' : 'places'} pinned',
      kind: ToastKind.good,
      action: 'Open',
      onAction: () {
        final nav = navKey.currentState;
        if (nav == null) return;
        nav.popUntil((r) => r.isFirst);
        nav.push(
          MaterialPageRoute(builder: (_) => ImportProgressScreen(id: j.id)),
        );
      },
    );
  }

  void _hideInboxBanner() {
    if (!_inboxBannerUp) return;
    _inboxBannerUp = false;
    messengerKey.currentState?.hideCurrentMaterialBanner();
  }

  /// A spotlist://share?text=... link can arrive through app_links and, on Android, through the share plugin too
  /// (it reports the opening link as shared text), so unwrap it here and handle each shared text only once.
  void _onSharedText(String raw) {
    var text = raw.trim();
    if (text.startsWith('spotlist:')) {
      final uri = Uri.tryParse(text);
      if (uri == null) return;
      if (uri.host == 'friend') {
        // "Add <name> on Spotlist" on someone's add-me page
        if (_justHandled(text)) return;
        final code = friendCodeFrom(text);
        if (code != null) _openFriendCode(code);
        return;
      }
      if (uri.host == 'join') {
        // "Open in Spotlist" on a list's invite page
        if (_justHandled(text)) return;
        _openInvite(text);
        return;
      }
      if (uri.host != 'share') return;
      text = (uri.queryParameters['text'] ?? '').trim();
      if (text.isEmpty) return;
    }
    if (text.isEmpty || _justHandled(text)) return;
    _openShared(text);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _inboxCheck?.cancel();
    _shareSub?.cancel();
    _linkSub?.cancel();
    super.dispose();
  }

  void _onShared(List<SharedMediaFile> files) {
    final text = files
        .where(
          (f) =>
              f.type == SharedMediaType.text || f.type == SharedMediaType.url,
        )
        .map((f) => f.path)
        .join('\n')
        .trim();
    _onSharedText(text);
  }

  void _openShared(String text) {
    if (text.isEmpty) return;
    final s = context.read<AppState>();
    // someone's add-me link shared into Spotlist: add them rather than reading it as a place
    if (text.startsWith('${s.api.baseUrl}/f/') && !text.contains(' ')) {
      final code = friendCodeFrom(text);
      if (code != null) return _openFriendCode(code);
    }
    if (!s.signedIn) {
      _queuedShare = text; // handle after onboarding
      return;
    }
    _openAddLink(text);
  }

  void _openFriendCode(String code) {
    if (!context.read<AppState>().signedIn) {
      _queuedFriend = code;
      return;
    }
    afterFrame(() {
      final ctx = navKey.currentContext;
      if (ctx != null) addFriendFromLink(ctx, code);
    });
  }

  void _openInvite(String link) {
    if (!context.read<AppState>().signedIn) {
      _queuedInvite = link; // join once they've signed up
      return;
    }
    afterFrame(() {
      final ctx = navKey.currentContext;
      if (ctx != null) joinWithInvite(ctx, link);
    });
  }

  void _openAddLink(String text) {
    afterFrame(() {
      final app = context.read<AppState>();
      navKey.currentState
          ?.push(
            MaterialPageRoute(builder: (_) => AddLinkScreen(initialText: text)),
          )
          .then((r) async {
            if (r is LinkSource && r.places.isNotEmpty) {
              await app.refreshPlaces().catchError((_) {});
              app.showOnMap(r.places);
            }
          });
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    if (s.signedIn && _queuedInvite != null) {
      final l = _queuedInvite!;
      _queuedInvite = null;
      _openInvite(l);
    }
    if (s.signedIn && _queuedFriend != null) {
      final c = _queuedFriend!;
      _queuedFriend = null;
      _openFriendCode(c);
    }
    if (s.signedIn && _queuedShare != null) {
      final t = _queuedShare!;
      _queuedShare = null;
      _openAddLink(t);
    }
    return MaterialApp(
      title: 'Spotlist',
      navigatorKey: navKey,
      scaffoldMessengerKey: messengerKey,
      debugShowCheckedModeBanner: false,
      // Spotlist writes British English ("favourite", "licences"), so system pages should too.
      locale: const Locale('en', 'GB'),
      supportedLocales: const [Locale('en', 'GB'), Locale('en', 'US')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: s.themeMode,
      // Screens without an app bar (welcome, sign-in, splash) set no status bar style, and Android then draws
      // white icons on the light background. This default follows the theme; app bars and screens that set
      // their own style (Home, Recap) still win, because the innermost one counts.
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: Theme.of(context).brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: ReaderScaler.of(MediaQuery.textScalerOf(context)),
          ),
          child: ToastHost(
            key: Toasts.host,
            // over every page, so nothing (a shared link, an invite) gets around it
            child: Stack(
              children: [
                ExcludeSemantics(
                  excluding: s.mustAgree,
                  child: ExcludeFocus(
                    excluding: s.mustAgree,
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
                if (s.mustAgree) const Positioned.fill(child: TermsGate()),
              ],
            ),
          ),
        ),
      ),
      home: !s.ready
          ? const _Splash()
          : s.signedIn && s.suspended != null
          ? const SuspendedScreen()
          : s.signedIn
          ? const HomeScreen()
          : const OnboardingScreen(),
    );
  }
}

/// While the app reads its saved state (a blink): the pin on its mint stamp.
class _Splash extends StatelessWidget {
  const _Splash();
  @override
  Widget build(BuildContext context) => const Scaffold(
    body: Center(
      child: Stamp(
        size: 92,
        tilt: -5,
        color: brand,
        frame: Color(0x73FFFFFF),
        child: Icon(Icons.location_on_rounded, color: Colors.white, size: 46),
      ),
    ),
  );
}
