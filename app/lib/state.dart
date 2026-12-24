import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;

import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'config.dart';
import 'haptics.dart';
import 'map_tiles.dart';
import 'models.dart';
import 'offline.dart';
import 'photos.dart';
import 'saves.dart';
import 'share_inbox.dart';
import 'toaster.dart';

/// Android emulator reaches the Mac's localhost at 10.0.2.2.
const defaultServer = String.fromEnvironment(
  'SPOTLIST_SERVER',
  defaultValue: 'http://10.0.2.2:8787',
);

/// The first hosted server, retired when Spotlist moved Railway accounts. A copy of it saved in settings is ignored.
const _oldRailwayServer = 'https://server-production-330c3ce2.up.railway.app';

enum SaveFilter { all, toTry, liked, visited }

class AppState extends ChangeNotifier {
  late SharedPreferences _prefs;
  late Api api;

  bool ready = false;
  Me? me;
  List<Place> places = [];

  /// Places taken off the screen whose Undo window is still open, or whose delete hasn't reached the server yet.
  /// Reloads must not bring them back. Kept on the phone too, so closing the app can't undo a removal.
  final Set<int> _pendingRemoval = {};

  /// There is something real to show: a first load worked, or this phone remembers the last one.
  bool loaded = false;

  /// The server can't be reached: what's on screen is this phone's own copy.
  bool offline = false;
  Timer? _reconnect;

  /// Goes up each time someone signs out, so screens that remember things (Ask) know to start afresh.
  int session = 0;

  List<Place> _withoutPending(List<Place> list) => _pendingRemoval.isEmpty
      ? list
      : list.where((x) => !_pendingRemoval.contains(x.id)).toList();
  List<CountryGroup> countries = [];
  List<Collection> collections = [];

  /// Places the map should zoom to next (set after "See on map"); the map clears it once shown.
  List<Place>? focusRequest;
  void showOnMap(List<Place> ps) {
    focusRequest = ps;
    notifyListeners();
  }

  List<LinkSource> links = [];

  /// Recent imports of old saves; while one is running it is polled and new pins appear as they are found.
  List<ImportJob> imports = [];
  ImportJob? get activeImport => imports.where((i) => i.running).firstOrNull;
  Timer? _importPoll;
  int _importTicks = 0;

  /// An import finished while the app was open (main shows a notice unless its screen is showing).
  void Function(ImportJob job)? onImportFinished;
  int? watchingImport;
  List<Place> nearbyNow = [];

  /// Friends, requests both ways, my add-me code and what friends have been saving lately.
  FriendsInfo friendsInfo = FriendsInfo();
  List<FeedGroup> feed = [];

  /// Group votes I started, newest first.
  List<Poll> polls = [];
  bool friendsLoaded = false;
  String? friendsError; // why they couldn't be loaded, when nothing has been
  int get friendRequests => friendsInfo.incoming.length;
  String get friendLink =>
      friendsInfo.code.isEmpty ? '' : '${api.baseUrl}/f/${friendsInfo.code}';
  ThemeMode themeMode = ThemeMode.system;
  SaveFilter filter = SaveFilter.all;
  String? loadError;

  /// Links being processed right now, polled until done.
  final Map<int, LinkSource> pending = {};

  /// The link the add-link screen is watching: that screen celebrates it itself.
  int? watching;

  /// A link finished while nobody was watching (the person left the add-link screen): main shows a notice.
  void Function(LinkSource s)? onBackgroundSettled;
  Timer? _poll;

  bool get signedIn => api.token != null;
  String get server => api.baseUrl;

  List<Place> get visiblePlaces => switch (filter) {
    SaveFilter.all => places,
    SaveFilter.toTry => places.where((p) => !p.visited).toList(),
    SaveFilter.liked => places.where((p) => p.liked).toList(),
    SaveFilter.visited => places.where((p) => p.visited).toList(),
  };

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    var saved = _prefs.getString('server');
    // the server moved Railway accounts (2026-12-14)
    if (saved == _oldRailwayServer) saved = null;
    final offlineCopy = OfflineCopy();
    await offlineCopy.open();
    api = Api(
      saved ?? defaultServer,
      token: _prefs.getString('token'),
      offline: offlineCopy,
    )..onReach = _reached;
    KeptPhoto.base = api.baseUrl;
    // Android's share sheet saves links by itself and reads the address here (ShareWorker.kt)
    await _prefs.setString(_shareServerKey, api.baseUrl);
    themeMode = ThemeMode.values[_prefs.getInt('theme') ?? 0];
    await Haptics.load(_prefs);
    _rememberedTiles();
    if (signedIn) {
      _pendingRemoval.addAll(
        (_prefs.getStringList(_removalsKey) ?? []).map(int.parse),
      );
      await _loadRemembered();
    }
    ready = true;
    notifyListeners();
    // The app is already on screen: catching up happens behind it.
    if (signedIn) {
      unawaited(refreshAll());
      unawaited(_sendShareKey());
      unawaited(_fetchTiles());
    }
  }

  static const _tilesKey = 'map_tiles';

  /// Maps open the way they last looked, so a launch doesn't start on one map and jump to another.
  void _rememberedTiles() {
    final saved = _prefs.getString(_tilesKey);
    if (saved == null || !signedIn) return;
    try {
      mapTiles.value = MapTiles.fromJson(jsonDecode(saved));
    } catch (_) {
      // an unreadable copy: Spotlist's own map until the server answers
    }
  }

  /// Whether the server has another provider's map to show. Asked at launch and after signing in: a paid
  /// provider's tiles are only given to signed-in people.
  Future<void> _fetchTiles() async {
    final was = session;
    try {
      final t = await api.mapTiles();
      if (!_stillIn(was)) return;
      mapTiles.value = t;
      t == null
          ? await _prefs.remove(_tilesKey)
          : await _prefs.setString(_tilesKey, jsonEncode(t.toJson()));
    } catch (_) {
      // an older server, or no connection: the map stays as it is
    }
  }

  /// Tests: an app that is already signed in, talking to [api].
  @visibleForTesting
  Future<void> startWith(Api api, SharedPreferences prefs) async {
    _prefs = prefs;
    this.api = api..onReach = _reached;
    ready = true;
  }

  /// Fills the app from what this phone kept last time, without touching the network.
  Future<void> _loadRemembered() async {
    try {
      final r = await Future.wait([
        api.remembered('/api/me'),
        api.remembered('/api/places'),
        api.remembered('/api/places/cities'),
        api.remembered('/api/collections'),
        api.remembered('/api/links'),
        api.remembered('/api/polls'),
        api.remembered('/api/friends'),
        api.remembered('/api/feed'),
      ]);
      if (r[0] == null || r[1] == null) return;
      List<T> list<T>(Object? j, T Function(Map<String, dynamic>) f) => [
        for (final e in (j as List? ?? const [])) f(e as Map<String, dynamic>),
      ];
      me = Me.fromJson(r[0] as Map<String, dynamic>);
      places = _withoutPending(list(r[1], Place.fromJson));
      countries = list(r[2], CountryGroup.fromJson);
      collections = list(r[3], Collection.fromJson);
      links = list(r[4], LinkSource.fromJson);
      polls = list(r[5], Poll.fromJson);
      loaded = true;
      if (r[6] != null && r[7] != null) {
        friendsInfo = FriendsInfo.fromJson(r[6] as Map<String, dynamic>);
        feed = list(r[7], FeedGroup.fromJson);
        friendsLoaded = true;
      }
    } catch (_) {
      // a copy from an older version that no longer reads: the network will fill in
    }
  }

  /// Every request reports here. Losing the server starts a quiet retry; getting it back catches up.
  void _reached(bool ok) {
    if (ok) {
      _reconnect?.cancel();
      _reconnect = null;
      if (!offline) return;
      offline = false;
      notifyListeners();
      scheduleMicrotask(refreshAll);
      return;
    }
    if (!offline) {
      offline = true;
      notifyListeners();
    }
    _reconnect ??= Timer.periodic(const Duration(seconds: 15), (_) {
      if (signedIn) api.me().then((_) {}, onError: (_) {});
    });
  }

  Future<void> setServer(String url) async {
    api.baseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    KeptPhoto.base = api.baseUrl;
    await _prefs.setString('server', api.baseUrl);
    await _prefs.setString(_shareServerKey, api.baseUrl);
    notifyListeners();
  }

  static const _shareServerKey = 'share_server';
  static const _shareKeyKey = 'share_key';

  /// iPhone: a key the share sheet handed over itself, because it couldn't use the one it shares with the app.
  /// Kept on this phone, and only used when there is no shared one (see [_sendShareKey]).
  Future<void> adoptShareKey(String key) async {
    key = key.trim();
    if (key.length < 16 || key.length > 100) return;
    await _prefs.setString(_shareKeyKey, key);
    await _sendShareKey();
  }

  /// iPhone: tells the server which key the share sheet saves links with, so sharing works without ever opening
  /// Spotlist. Sent at every start and after every sign-in, since the server lets go of it when the sign-in that set
  /// it up ends.
  Future<void> _sendShareKey() async {
    if (!signedIn) return;
    final kept = _prefs.getString(_shareKeyKey);
    final key = await ShareInbox.key(seed: kept) ?? kept;
    if (key == null || !signedIn) return;
    try {
      await api.setShareKey(key);
    } catch (_) {
      // Not this time: the next start sends it again.
    }
  }

  bool get haptics => Haptics.enabled;
  Future<void> setHaptics(bool on) async {
    await Haptics.setEnabled(_prefs, on);
    notifyListeners();
  }

  Future<void> setTheme(ThemeMode m) async {
    themeMode = m;
    await _prefs.setInt('theme', m.index);
    notifyListeners();
  }

  Future<void> signUp(
    String displayName,
    String username, {
    bool agreed = false,
  }) async {
    final token = await api.register(displayName, agreed: agreed);
    api.token = token;
    try {
      if (username.isNotEmpty) await api.updateMe(username: username);
    } catch (e) {
      api.token = null;
      rethrow;
    }
    await _prefs.setString('token', token);
    unawaited(_sendShareKey());
    unawaited(_fetchTiles());
    await refreshAll();
  }

  /// A gentle reminder on the home screen to set a password, once there's something worth keeping.
  bool get showPasswordNudge {
    final m = me;
    if (m == null || m.canSignInElsewhere || m.saves < 3) return false;
    return DateTime.now().millisecondsSinceEpoch >=
        (_prefs.getInt('password_nudge_until') ?? 0);
  }

  /// Saves shown as a page of stamps (the default) or as a list.
  bool get album => _prefs.getBool('album') ?? true;
  void setAlbum(bool on) {
    _prefs.setBool('album', on);
    notifyListeners();
  }

  /// The order the saves are in, kept on this phone.
  SaveSort get sort =>
      SaveSort.values.asNameMap()[_prefs.getString('sort')] ?? SaveSort.newest;
  void setSort(SaveSort by) {
    _prefs.setString('sort', by.name);
    notifyListeners();
  }

  /// "3 of your saves are nearby" has been seen.
  final Set<int> _nearbySeen = {};
  void dismissNearby() {
    _nearbySeen.addAll(nearbyNow.map((p) => p.id));
    nearbyNow = [];
    notifyListeners();
  }

  /// Hides the reminder for a week.
  Future<void> snoozePasswordNudge() async {
    await _prefs.setInt(
      'password_nudge_until',
      DateTime.now().add(const Duration(days: 7)).millisecondsSinceEpoch,
    );
    notifyListeners();
  }

  /// Signs in to an account that has a password, from a new phone or after signing out.
  Future<void> signIn(String username, String password) async =>
      _useToken(await api.login(username, password, device: _deviceLabel()));

  /// Sets the password (and the username, if there isn't one yet). Changing it signs out every other phone.
  Future<void> setPassword(
    String password, {
    String? current,
    String? username,
    String? email,
  }) async {
    await api.setPassword(
      password,
      current: current,
      username: username,
      email: email,
    );
    me = await api.me();
    notifyListeners();
  }

  Future<void> _useToken(String token) async {
    api.token = token;
    await _prefs.setString('token', token);
    unawaited(_sendShareKey());
    unawaited(_fetchTiles());
    await refreshAll();
  }

  /// What the sign-in page can offer; asked once per launch, and again after a failure.
  AuthOptions? authOptions;
  Future<AuthOptions> loadAuthOptions() async {
    final known = authOptions;
    if (known != null) return known;
    try {
      authOptions = await api.authOptions();
      notifyListeners();
    } catch (_) {
      return const AuthOptions();
    }
    return authOptions!;
  }

  /// A new account with an email and password.
  Future<void> signUpWithEmail(
    String name,
    String email,
    String password, {
    bool agreed = false,
  }) async => _useToken(
    await api.signUpWithEmail(
      name,
      email,
      password,
      device: _deviceLabel(),
      agreed: agreed,
    ),
  );

  /// Signed in to an account that hasn't said yes to the terms as they are today. Not asked while offline, when
  /// the answer couldn't be sent and the saves on this phone should still open.
  bool get mustAgree => signedIn && !offline && me?.agreed == false;

  Future<void> acceptTerms() async {
    me = await api.acceptTerms();
    notifyListeners();
  }

  /// Why this account can't be used any more, in the server's words. Null for everyone else.
  String? suspended;

  /// Blocks someone. They leave the friends list and the shared lists at once.
  Future<void> block(int userId) async {
    await api.block(userId);
    refreshFriends().catchError((_) {});
    refreshCollections().catchError((_) {});
  }

  Future<void> resetPassword(
    String email,
    String code,
    String password,
  ) async => _useToken(
    await api.resetPassword(email, code, password, device: _deviceLabel()),
  );

  Future<void> confirmEmail(String code) async {
    await api.verifyEmail(code);
    me = await api.me();
    notifyListeners();
  }

  /// Google can be offered on this phone: the server has a client ID for it, and on iPhone the app was built
  /// with the matching URL scheme.
  bool get googleReady {
    final o = authOptions;
    if (o == null || o.googleWebClientId.isEmpty || kIsWeb) return false;
    if (Platform.isIOS) {
      return iosGoogleClientId.isNotEmpty &&
          o.googleIosClientId == iosGoogleClientId;
    }
    return Platform.isAndroid;
  }

  bool _googleStarted = false;

  /// Google's own account picker, then signs in (or, when already signed in, adds Google to this account).
  /// Returns what the server said: created, linked, password_off. Null when the person backed out.
  Future<Map<String, dynamic>?> continueWithGoogle() async {
    final o = await loadAuthOptions();
    if (!googleReady) {
      throw ApiException(
        -1,
        'Google sign-in opens soon. Use your email for now.',
      );
    }
    final g = GoogleSignIn.instance;
    if (!_googleStarted) {
      await g.initialize(
        clientId: Platform.isIOS ? iosGoogleClientId : null,
        serverClientId: o.googleWebClientId,
      );
      _googleStarted = true;
    }
    final GoogleSignInAccount account;
    try {
      account = await g.authenticate(scopeHint: const ['email', 'profile']);
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled ||
          e.code == GoogleSignInExceptionCode.interrupted) {
        return null;
      }
      throw ApiException(
        -1,
        "Google sign-in didn't open. Try again in a moment.",
      );
    }
    final idToken = account.authentication.idToken;
    if (idToken == null) {
      throw ApiException(-1, "Google didn't send back who you are. Try again.");
    }
    final res = await api.google(idToken, device: _deviceLabel());
    // Google remembers the choice; signing out of it here means the picker shows next time.
    unawaited(g.signOut().catchError((_) {}));
    if (res['linked'] == true) {
      me = await api.me();
      notifyListeners();
    } else {
      await _useToken(res['token'] as String);
    }
    return res;
  }

  static String _deviceLabel() {
    if (kIsWeb) return 'web';
    if (Platform.isIOS) return 'iPhone';
    if (Platform.isAndroid) return 'Android';
    return Platform.operatingSystem;
  }

  /// Deletes the account on the server, then forgets it on this phone.
  Future<void> deleteAccount() async {
    await api.deleteAccount();
    await signOut(remote: false);
  }

  /// Forgets the account on this phone. [remote] also ends this phone's session on the server, so the old
  /// token stops working; it's skipped after the account was deleted.
  Future<void> signOut({bool remote = true}) async {
    if (remote && api.token != null) {
      try {
        await api.signOutHere().timeout(const Duration(seconds: 6));
      } catch (_) {
        // Offline is fine: this phone forgets the token either way.
      }
    }
    api.token = null;
    session++;
    Toasts.hide();
    await _prefs.remove('token');
    await _prefs.remove(_removalsKey);
    await _prefs.remove(_tilesKey);
    mapTiles.value = null;
    here = null;
    await api.offline.clear();
    unawaited(KeptPhoto.forgetAll());
    _reconnect?.cancel();
    _reconnect = null;
    _poll?.cancel();
    _poll = null;
    _importPoll?.cancel();
    _importPoll = null;
    offline = false;
    loaded = false;
    loadError = null;
    suspended = null;
    me = null;
    places = [];
    _pendingRemoval.clear();
    pending.clear();
    watching = null;
    nearbyNow = [];
    _nearbySeen.clear();
    focusRequest = null;
    filter = SaveFilter.all;
    countries = [];
    collections = [];
    links = [];
    imports = [];
    friendsInfo = FriendsInfo();
    feed = [];
    polls = [];
    friendsLoaded = false;
    friendsError = null;
    notifyListeners();
  }

  DateTime _lastRefresh = DateTime.fromMillisecondsSinceEpoch(0);

  /// Coming back to the app: catch up quietly if it has been a while, so requests and friends' saves are current.
  Future<void> refreshIfStale() async {
    if (!signedIn) return;
    // nothing loaded, or cut off last time: always worth another go
    final stale =
        DateTime.now().difference(_lastRefresh) >= const Duration(minutes: 1);
    if (me == null || offline || loadError != null || stale) {
      await refreshAll();
      return;
    }
    // Back within the minute, perhaps from sharing a reel without leaving Instagram: one light look for links
    // saved meanwhile, and the full refresh only if there are any.
    final was = session;
    try {
      final now = await api.links();
      if (!_stillIn(was)) return;
      final known = {for (final l in links) l.id};
      if (now.any((l) => !known.contains(l.id))) await refreshAll();
    } catch (_) {
      // the next look will catch up
    }
  }

  /// The account every answer below belongs to: one that arrives after signing out is dropped.
  bool _stillIn(int was) => signedIn && session == was;

  Future<void> refreshAll() async {
    _lastRefresh = DateTime.now();
    final was = session;
    if (authOptions == null) unawaited(loadAuthOptions());
    unawaited(_sendRemovals());
    try {
      final results = await Future.wait([
        api.me(),
        api.places(),
        api.cities(),
        api.collections(),
        api.links(),
      ]);
      if (!_stillIn(was)) return;
      suspended = null;
      me = results[0] as Me;
      places = _withoutPending(results[1] as List<Place>);
      countries = results[2] as List<CountryGroup>;
      collections = results[3] as List<Collection>;
      links = results[4] as List<LinkSource>;
      for (final l in links.where((l) => l.processing)) {
        pending[l.id] = l;
      }
      loadError = null;
      loaded = true;
      _ensurePolling();
      refreshImports().catchError((_) {});
      refreshFriends().catchError((_) {});
      refreshPolls().catchError((_) {});
    } on ApiException catch (e) {
      if (!_stillIn(was)) return;
      if (e.status == 401) {
        await signOut(remote: false); // the server already ended this session
        Toasts.show('You were signed out. Sign in again to carry on.');
        return;
      }
      // these are all this person's own things: only a suspended account is refused them
      if (e.status == 403) suspended = e.message;
      loadError = e.message;
    }
    notifyListeners();
  }

  Future<void> refreshPlaces() async {
    final was = session;
    final r = await Future.wait([api.places(), api.cities(), api.me()]);
    if (!_stillIn(was)) return;
    loaded = true;
    places = _withoutPending(r[0] as List<Place>);
    countries = r[1] as List<CountryGroup>;
    me = r[2] as Me;
    notifyListeners();
  }

  Future<void> refreshCollections() async {
    final was = session;
    final fresh = await api.collections();
    if (!_stillIn(was)) return;
    collections = fresh;
    notifyListeners();
  }

  void setFilter(SaveFilter f) {
    filter = f;
    notifyListeners();
  }

  // ---------------------------------------------------------------- links
  Future<LinkSource> addLink(String url, {String text = ''}) async {
    final s = await api.addLink(url, text: text);
    if (s.processing) {
      pending[s.id] = s;
      _ensurePolling();
    }
    links = [s, ...links.where((l) => l.id != s.id)];
    notifyListeners();
    return s;
  }

  /// Links that gave nothing: ones Spotlist is still trying by itself, and ones that need the person.
  List<LinkSource> get stuckLinks =>
      links.where((l) => l.failed && l.places.isEmpty).toList();

  /// Forget a link that never became a place. It goes from the screen at once and comes back if that didn't work.
  Future<void> dropLink(LinkSource l) async {
    final was = links;
    links = links.where((x) => x.id != l.id).toList();
    notifyListeners();
    try {
      await api.deleteLink(l.id);
    } catch (e) {
      if (links.every((x) => x.id != l.id)) links = was;
      notifyListeners();
      rethrow;
    }
  }

  /// Wait for a link to finish processing (used by the add-link screen). A dropped request along the way isn't a
  /// failed link: the server is still reading, so this keeps asking for a couple of minutes before giving up.
  Future<LinkSource> waitFor(
    int id, {
    void Function(LinkSource)? onProgress,
  }) async {
    DateTime? lostSince;
    while (true) {
      try {
        final s = await api.link(id);
        lostSince = null;
        if (!s.processing) {
          _settle(s);
          return s;
        }
        onProgress?.call(s);
      } on ApiException catch (e) {
        final passing = e.status == 0 || e.status >= 500 || e.status == 429;
        lostSince ??= DateTime.now();
        if (!passing ||
            DateTime.now().difference(lostSince) > const Duration(minutes: 2)) {
          rethrow;
        }
      }
      await Future.delayed(const Duration(milliseconds: 1200));
    }
  }

  void _ensurePolling() {
    if (pending.isEmpty || _poll != null) return;
    _poll = Timer.periodic(const Duration(seconds: 3), (_) async {
      for (final id in pending.keys.toList()) {
        try {
          final s = await api.link(id);
          if (!s.processing) _settle(s);
        } on ApiException catch (e) {
          if (e.status == 404 || e.status == 410) {
            pending.remove(id); // deleted meanwhile
            notifyListeners();
          }
        } catch (_) {}
      }
      if (pending.isEmpty) {
        _poll?.cancel();
        _poll = null;
      }
    });
  }

  void _settle(LinkSource s) {
    final wasPending = pending.remove(s.id) != null;
    links = links.map((l) => l.id == s.id ? s : l).toList();
    if (wasPending || s.status == 'done') {
      refreshPlaces().catchError((_) {});
    }
    if (s.list != null) {
      refreshCollections().catchError((_) {}); // it may have made a new list
    }
    if (wasPending && s.id != watching) onBackgroundSettled?.call(s);
    notifyListeners();
  }

  /// Sort new saves into lists automatically (on by default).
  Future<void> setAutoLists(bool on) async {
    await api.updateMe(autoLists: on);
    await _quietly(() async => me = await api.me());
    notifyListeners();
  }

  // ---------------------------------------------------------------- friends
  Future<void> refreshFriends() async {
    final was = session;
    if (friendsError != null) {
      friendsError = null;
      notifyListeners();
    }
    try {
      final r = await Future.wait([api.friends(), api.feed()]);
      if (!_stillIn(was)) return;
      friendsInfo = r[0] as FriendsInfo;
      feed = r[1] as List<FeedGroup>;
      friendsLoaded = true;
    } catch (e) {
      if (_stillIn(was) && !friendsLoaded) friendsError = friendlyError(e);
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> refreshPolls() async {
    polls = await api.polls();
    notifyListeners();
  }

  Future<void> setShareMode(String mode) async {
    await api.updateMe(shareMode: mode);
    await _quietly(() async {
      me = await api.me();
      await refreshFriends();
    });
  }

  // ---------------------------------------------------------------- imports
  Future<void> refreshImports() async {
    final before = {for (final i in imports) i.id: i};
    final was = session;
    final fresh = await api.imports();
    if (!_stillIn(was)) return;
    imports = fresh;
    for (final i in imports) {
      final was = before[i.id];
      if (was != null && was.running && !i.running) {
        refreshAll();
        if (i.id != watchingImport) onImportFinished?.call(i);
      }
    }
    if (activeImport != null) _ensureImportPolling();
    notifyListeners();
  }

  /// Track an import that just started (the import screens call this).
  void trackImport(ImportJob job) {
    imports = [job, ...imports.where((i) => i.id != job.id)];
    if (job.running) _ensureImportPolling();
    notifyListeners();
  }

  void _ensureImportPolling() {
    if (_importPoll != null) return;
    _importTicks = 0;
    _importPoll = Timer.periodic(const Duration(seconds: 4), (_) async {
      _importTicks++;
      try {
        await refreshImports();
        // new pins appear on the map as they are found, without reloading everything every few seconds
        if (_importTicks % 3 == 0) await refreshPlaces();
      } catch (_) {}
      if (activeImport == null) {
        _importPoll?.cancel();
        _importPoll = null;
      }
    });
  }

  /// What was asked for has been done; only the catching-up afterwards may fail, and that is not an error to show.
  Future<void> _quietly(Future<void> Function() refresh) async {
    try {
      await refresh();
    } catch (_) {}
  }

  // ---------------------------------------------------------------- places
  void _replacePlace(Place p) {
    places = places.map((x) => x.id == p.id ? p : x).toList();
    notifyListeners();
  }

  /// Flips at once everywhere (map, lists, cards); the server catches up, and a failure puts it back.
  Future<Place> _flip(Place p, {bool? liked, bool? visited}) async {
    final before = places.where((x) => x.id == p.id).firstOrNull;
    if (before != null) {
      _replacePlace(before.copyWith(liked: liked, visited: visited));
    }
    try {
      final u = await api.updatePlace(p.id, liked: liked, visited: visited);
      _replacePlace(u);
      return u;
    } catch (_) {
      if (before != null) _replacePlace(before);
      rethrow;
    }
  }

  Future<Place> toggleLiked(Place p) => _flip(p, liked: !p.liked);

  Future<Place> toggleVisited(Place p) async {
    final u = await _flip(p, visited: !p.visited);
    unawaited(_quietly(() async => me = await api.me()));
    return u;
  }

  List<Place>? _scoredFor;
  Map<int, double> _scores = {};

  /// 0-10 scores of rated places, worked out from the verdicts and their order (recomputed when places change).
  Map<int, double> get scores {
    if (!identical(_scoredFor, places)) {
      _scores = computeScores(places);
      _scoredFor = places;
    }
    return _scores;
  }

  /// Rate a place I've been to; other places' order can move too, so the whole list is reloaded.
  Future<Place> ratePlace(Place p, String verdict, int position) async {
    final u = await api.ratePlace(p.id, verdict, position);
    _replacePlace(u);
    await _quietly(refreshPlaces);
    return u;
  }

  Future<Place> saveNote(Place p, String note) async {
    final u = await api.updatePlace(p.id, note: note);
    _replacePlace(u);
    return u;
  }

  /// "Yes, that's the right spot": the best-guess note goes for good.
  Future<Place> confirmPin(Place p) async {
    final u = await api.updatePlace(p.id, sure: true);
    _replacePlace(u);
    return u;
  }

  /// Moves a save to the right spot, found by searching the map.
  Future<Place> relocatePlace(Place p, SearchHit to) async {
    final u = await api.relocatePlace(p.id, to);
    _replacePlace(u);
    unawaited(_quietly(refreshPlaces));
    return u;
  }

  static const _removalsKey = 'pending_removals';
  final Set<int> _undoable = {}; // the Undo message is still up

  Future<void> _rememberRemovals() => _prefs.setStringList(_removalsKey, [
    for (final id in _pendingRemoval) '$id',
  ]);

  /// Takes a place off the map at once, with a few seconds to change your mind. After that (or as soon as the app
  /// is put away) the delete goes to the server; if it can't get through, it's kept and sent later.
  void removePlaceWithUndo(Place p) {
    final at = places.indexWhere((x) => x.id == p.id);
    final gone = at < 0 ? null : places[at];
    _pendingRemoval.add(p.id);
    _undoable.add(p.id);
    unawaited(_rememberRemovals());
    places = places.where((x) => x.id != p.id).toList();
    notifyListeners();
    Toasts.show(
      'Removed ${p.name}',
      action: 'Undo',
      onAction: () {
        _pendingRemoval.remove(p.id);
        _undoable.remove(p.id);
        unawaited(_rememberRemovals());
        Haptics.pop();
        if (gone != null && !places.any((x) => x.id == p.id)) {
          places = [...places]..insert(at.clamp(0, places.length), gone);
          notifyListeners();
        }
      },
      onGone: () {
        _undoable.remove(p.id);
        unawaited(_sendRemovals());
      },
    );
  }

  /// The app is being put away: whatever was removed is final now.
  Future<void> settleRemovals() {
    _undoable.clear();
    return _sendRemovals();
  }

  Future<void> _sendRemovals() async {
    final due = _pendingRemoval.difference(_undoable).toList();
    if (due.isEmpty || !signedIn) return;
    var sent = false;
    for (final id in due) {
      try {
        await api.deletePlace(id);
      } on ApiException catch (e) {
        // already gone counts as done; no signal means later; anything else brings the place back
        if (e.status == 0 || e.status >= 500 || e.status == 429) continue;
        if (e.status != 404 && e.status != 410) {
          Toasts.show(
            "That place couldn't be removed. Try again.",
            kind: ToastKind.bad,
          );
        }
      }
      _pendingRemoval.remove(id);
      sent = true;
    }
    if (!sent) return;
    await _rememberRemovals();
    await _quietly(refreshPlaces);
    await _quietly(refreshCollections);
  }

  Future<Place> saveSearchHit(SearchHit h) async {
    final p = await api.savePlace(h);
    if (!places.any((x) => x.id == p.id)) places = [p, ...places];
    notifyListeners();
    unawaited(_quietly(refreshPlaces));
    return p;
  }

  /// A place they pinned themself (see screens/own_place.dart).
  Future<Place> saveOwnPlace({
    required String name,
    required double lat,
    required double lng,
    required String type,
    String note = '',
  }) async {
    final p = await api.saveOwnPlace(
      name: name,
      lat: lat,
      lng: lng,
      type: type,
      note: note,
    );
    if (!places.any((x) => x.id == p.id)) places = [p, ...places];
    notifyListeners();
    unawaited(_quietly(refreshPlaces));
    return p;
  }

  /// Where this phone last said it was, for telling what "open now" means. Never kept.
  (double, double)? here;

  Future<void> checkNearby(double lat, double lng) async {
    here = (lat, lng);
    try {
      final near = await api.nearby(lat, lng);
      // once waved away, the same places don't come knocking again
      nearbyNow = near.any((p) => !_nearbySeen.contains(p.id)) ? near : [];
      notifyListeners();
    } catch (_) {}
  }

  // ---------------------------------------------------------------- collections
  Future<Collection> createCollection(String title, String emoji) async {
    final c = await api.createCollection(
      title,
      emoji: emoji.isEmpty ? null : emoji,
    );
    // The list exists now: show it at once and fetch the full set quietly. A slow or failed refresh must not
    // turn a list that was made into an error, which would invite a second tap and a duplicate.
    collections = [c, ...collections.where((x) => x.id != c.id)];
    notifyListeners();
    refreshCollections().catchError((_) {});
    return c;
  }

  Future<void> addToCollection(int cid, List<int> placeIds) async {
    await api.addToCollection(cid, placeIds);
    await _quietly(refreshCollections);
  }

  @override
  void dispose() {
    _poll?.cancel();
    _importPoll?.cancel();
    _reconnect?.cancel();
    super.dispose();
  }
}
