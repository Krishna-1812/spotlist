import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'map_tiles.dart';
import 'models.dart';
import 'offline.dart';

class ApiException implements Exception {
  final int status;
  final String message;
  ApiException(this.status, this.message);
  @override
  String toString() => message;

  /// Turns a failed request into a sentence a person can act on.
  factory ApiException.from(Object error) {
    if (error is ApiException) return error;
    if (error is TimeoutException) {
      return ApiException(
        0,
        'Spotlist is taking longer than usual. Try again in a moment.',
      );
    }
    if (error is SocketException ||
        error is http.ClientException ||
        error is HandshakeException) {
      return ApiException(
        0,
        "You're offline. Check your connection and try again.",
      );
    }
    return ApiException(-1, "That didn't load. Try again in a moment.");
  }

  /// Builds the message for an error response, preferring the server's own words.
  factory ApiException.response(int status, String body) {
    Object? data;
    try {
      data = body.isEmpty ? null : jsonDecode(body);
    } catch (_) {}
    final detail = data is Map ? data['detail'] : null;
    if (detail is String && detail.isNotEmpty && detail != 'Not found') {
      return ApiException(status, detail);
    }
    if (detail is List)
      return ApiException(
        status,
        'Some of that needs another look. Check it and try again.',
      );
    return ApiException(status, switch (status) {
      401 => 'You were signed out. Open Spotlist again to carry on.',
      403 => "That isn't yours to change.",
      404 || 410 => "This isn't here anymore. It may have been deleted.",
      413 => 'That file is too big. Try a smaller one.',
      429 => "You've done that a lot today. Try again a little later.",
      >= 500 => 'Spotlist is having a moment. Try again in a minute.',
      _ => "That didn't work. Try again in a moment.",
    });
  }
}

/// The message to show for any error, never a raw exception.
String friendlyError(Object error) => ApiException.from(error).message;

/// Thin REST client for the Spotlist backend.
class Api {
  String baseUrl;
  String? token;
  final http.Client _http;
  final OfflineCopy offline;

  /// Told after every request whether the server could be reached.
  void Function(bool reached)? onReach;

  Api(this.baseUrl, {this.token, http.Client? client, OfflineCopy? offline})
    : _http =
          client ??
          // Idle connections are let go after 10 s, well before the server closes its side (75 s), so a request
          // doesn't go out on a connection that is already dead.
          IOClient(HttpClient()..idleTimeout = const Duration(seconds: 10)),
      offline = offline ?? OfflineCopy();

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (token != null) 'Authorization': 'Bearer $token',
  };

  /// Requests that can be sent twice without making two of anything.
  static const _safeToRepeat = {'GET', 'HEAD', 'PUT', 'PATCH'};

  static bool _dropped(Object e) =>
      e is http.ClientException || e is SocketException || e is HttpException;

  Uri _u(String path, [Map<String, dynamic>? q]) {
    final query = q?.map((k, v) => MapEntry(k, v.toString()))
      ?..removeWhere((k, v) => v.isEmpty || v == 'null');
    return Uri.parse(
      '$baseUrl$path',
    ).replace(queryParameters: (query == null || query.isEmpty) ? null : query);
  }

  Future<dynamic> _send(
    String method,
    String path, {
    Object? body,
    Map<String, dynamic>? query,
  }) async {
    final uri = _u(path, query);
    final asked = token;
    final keep = method == 'GET' && !uri.hasQuery && OfflineCopy.keeps(path);
    late http.Response res;
    for (var attempt = 0; ; attempt++) {
      final req = http.Request(method, uri)..headers.addAll(_headers);
      if (body != null) req.body = jsonEncode(body);
      try {
        res = await _http
            .send(req)
            .then(http.Response.fromStream)
            .timeout(
              // a read we have a copy of doesn't make anyone wait long for a dead connection
              Duration(seconds: keep ? 12 : 30),
            );
        break;
      } catch (e) {
        // A connection kept from an earlier request can turn out to be closed by the other end ("Connection
        // closed before full header was received"). That isn't the person being offline, so a request that is
        // safe to send twice goes again on a fresh connection before anything is said about it.
        if (attempt < 2 && _safeToRepeat.contains(method) && _dropped(e)) {
          continue;
        }
        final problem = ApiException.from(e);
        if (problem.status == 0) onReach?.call(false);
        final copy = keep && problem.status == 0
            ? await offline.read(path)
            : null;
        if (copy != null && token == asked) return jsonDecode(copy);
        throw problem;
      }
    }
    onReach?.call(true);
    if (res.statusCode == 204) return null;
    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode >= 400) {
      if (keep && (res.statusCode == 404 || res.statusCode == 410)) {
        await offline.forget(path);
      }
      throw ApiException.response(res.statusCode, text);
    }
    try {
      final data = text.isEmpty ? null : jsonDecode(text);
      // only for the account that asked: a slow answer must not outlive a sign-out
      if (keep && token != null && token == asked) offline.write(path, text);
      return data;
    } on FormatException {
      throw ApiException(-1, "That didn't load. Try again in a moment.");
    }
  }

  /// What this phone remembers of [path] from last time, or null.
  Future<dynamic> remembered(String path) async {
    final copy = await offline.read(path);
    try {
      return copy == null ? null : jsonDecode(copy);
    } on FormatException {
      return null;
    }
  }

  // auth & profile
  /// [agreed]: they ticked that they're old enough and accept the terms.
  Future<String> register(String displayName, {bool agreed = false}) async =>
      (await _send(
            'POST',
            '/api/auth/register',
            body: {'display_name': displayName, 'accept_terms': agreed},
          ))['token']
          as String;
  Future<String> login(
    String username,
    String password, {
    String device = '',
  }) async =>
      (await _send(
            'POST',
            '/api/auth/login',
            body: {
              'username': username,
              'password': password,
              'device': device,
            },
          ))['token']
          as String;
  Future<void> signOutHere() => _send('POST', '/api/auth/signout');

  /// Lets the iPhone share sheet, which can't read this app's sign-in, add links to this account with its own key.
  Future<void> setShareKey(String key) =>
      _send('PUT', '/api/me/share-key', body: {'key': key});

  /// What the sign-in page can offer right now (Google, emailed codes).
  Future<AuthOptions> authOptions() async =>
      AuthOptions.fromJson(await _send('GET', '/api/auth/options'));

  /// A new account with an email and password. Returns the session token.
  Future<String> signUpWithEmail(
    String name,
    String email,
    String password, {
    String device = '',
    bool agreed = false,
  }) async =>
      (await _send(
            'POST',
            '/api/auth/signup',
            body: {
              'accept_terms': agreed,
              'display_name': name,
              'email': email,
              'password': password,
              'device': device,
            },
          ))['token']
          as String;

  /// Signs in with a Google ID token, or adds Google to this account when signed in.
  Future<Map<String, dynamic>> google(
    String idToken, {
    String device = '',
  }) async =>
      (await _send(
            'POST',
            '/api/auth/google',
            body: {'id_token': idToken, 'device': device},
          ))
          as Map<String, dynamic>;
  Future<void> forgotPassword(String email) =>
      _send('POST', '/api/auth/password/forgot', body: {'email': email});
  Future<String> resetPassword(
    String email,
    String code,
    String password, {
    String device = '',
  }) async =>
      (await _send(
            'POST',
            '/api/auth/password/reset',
            body: {
              'email': email,
              'code': code,
              'password': password,
              'device': device,
            },
          ))['token']
          as String;
  Future<void> sendEmailCode() => _send('POST', '/api/me/email/code');
  Future<void> verifyEmail(String code) =>
      _send('POST', '/api/me/email/verify', body: {'code': code});
  Future<void> setPassword(
    String password, {
    String? current,
    String? username,
    String? email,
  }) => _send(
    'POST',
    '/api/me/password',
    body: {
      'password': password,
      if (current != null) 'current_password': current,
      if (username != null) 'username': username,
      if (email != null) 'email': email,
    },
  );
  Future<Me> me() async => Me.fromJson(await _send('GET', '/api/me'));
  Future<void> updateMe({
    String? displayName,
    String? username,
    bool? autoLists,
    String? shareMode,
  }) => _send(
    'PATCH',
    '/api/me',
    body: {
      if (displayName != null) 'display_name': displayName,
      if (username != null) 'username': username,
      if (autoLists != null) 'auto_lists': autoLists,
      if (shareMode != null) 'share_mode': shareMode,
    },
  );
  Future<bool> usernameAvailable(String u) async =>
      (await _send(
        'GET',
        '/api/usernames/${Uri.encodeComponent(u)}',
      ))['available'] ==
      true;
  Future<void> deleteAccount() => _send('DELETE', '/api/me');

  // safety
  Future<Me> acceptTerms() async =>
      Me.fromJson(await _send('POST', '/api/me/terms'));
  Future<List<PersonRef>> blocked() async => [
    for (final p in await _send('GET', '/api/blocks') as List)
      PersonRef.fromJson(Map<String, dynamic>.from(p)),
  ];
  Future<void> block(int userId) => _send('PUT', '/api/blocks/$userId');
  Future<void> unblock(int userId) => _send('DELETE', '/api/blocks/$userId');
  Future<void> report(String kind, int id, String reason, String note) => _send(
    'POST',
    '/api/reports',
    body: {'kind': kind, 'id': id, 'reason': reason, 'note': note},
  );
  Future<Map<String, dynamic>> health() async =>
      (await _send('GET', '/api/health')) as Map<String, dynamic>;

  // links
  Future<LinkSource> addLink(String url, {String text = ''}) async =>
      LinkSource.fromJson(
        await _send('POST', '/api/links', body: {'url': url, 'text': text}),
      );
  Future<LinkSource> link(int id) async =>
      LinkSource.fromJson(await _send('GET', '/api/links/$id'));
  Future<List<LinkSource>> links() async =>
      ((await _send('GET', '/api/links')) as List)
          .map((e) => LinkSource.fromJson(e))
          .toList();
  Future<void> deleteLink(int id) => _send('DELETE', '/api/links/$id');

  // places
  Future<List<Place>> places({
    String q = '',
    bool? liked,
    bool? visited,
    String city = '',
  }) async =>
      ((await _send(
                'GET',
                '/api/places',
                query: {
                  'q': q,
                  'liked': liked,
                  'visited': visited,
                  'city': city,
                },
              ))
              as List)
          .map((e) => Place.fromJson(e))
          .toList();
  Future<Place> place(int id) async =>
      Place.fromJson(await _send('GET', '/api/places/$id'));
  Future<Place> updatePlace(
    int id, {
    bool? liked,
    bool? visited,
    String? note,
    bool sure = false,
  }) async => Place.fromJson(
    await _send(
      'PATCH',
      '/api/places/$id',
      body: {
        if (liked != null) 'liked': liked,
        if (visited != null) 'visited': visited,
        if (note != null) 'note': note,
        if (sure) 'unsure': false,
      },
    ),
  );
  Future<void> deletePlace(int id) => _send('DELETE', '/api/places/$id');

  /// Moves a save to the right spot on the map, keeping its name, note and everything else.
  Future<Place> relocatePlace(int id, SearchHit hit) async => Place.fromJson(
    await _send(
      'POST',
      '/api/places/$id/relocate',
      body: {...hit.toSaveJson(), 'name': ''},
    ),
  );
  Future<List<CountryGroup>> cities() async =>
      ((await _send('GET', '/api/places/cities')) as List)
          .map((e) => CountryGroup.fromJson(e))
          .toList();
  Future<List<Place>> nearby(
    double lat,
    double lng, {
    double radiusM = 1500,
  }) async =>
      ((await _send(
                'GET',
                '/api/places/nearby',
                query: {'lat': lat, 'lng': lng, 'radius_m': radiusM},
              ))
              as List)
          .map((e) => Place.fromJson(e))
          .toList();
  Future<List<SearchHit>> searchNew(
    String q, {
    double? lat,
    double? lng,
  }) async =>
      ((await _send(
                'GET',
                '/api/places/search',
                query: {'q': q, 'lat': lat, 'lng': lng},
              ))
              as List)
          .map((e) => SearchHit.fromJson(e))
          .toList();
  Future<Place> savePlace(SearchHit hit) async => Place.fromJson(
    await _send('POST', '/api/places', body: hit.toSaveJson()),
  );

  /// What the map says about a spot: the name of what stands there, if anything, and where it is.
  Future<({String name, String address, String city})> placeAt(
    double lat,
    double lng,
  ) async {
    final j = await _send(
      'GET',
      '/api/places/at',
      query: {'lat': '$lat', 'lng': '$lng'},
    );
    String s(String k) => (j[k] as String?) ?? '';
    return (name: s('name'), address: s('address'), city: s('city'));
  }

  /// A place someone pinned themself. The server finds out which city it is in.
  Future<Place> saveOwnPlace({
    required String name,
    required double lat,
    required double lng,
    required String type,
    String note = '',
  }) async => Place.fromJson(
    await _send(
      'POST',
      '/api/places',
      body: {
        'name': name,
        'lat': lat,
        'lng': lng,
        'type': type,
        'note': note,
        'provider': 'own',
      },
    ),
  );

  /// Everything saved, as a file: [format] is csv (spreadsheets) or kml (Google Earth, Google My Maps).
  Future<Uint8List> exportPlaces(String format) =>
      _file('/api/me/export', {'format': format});

  // collections
  Future<List<Collection>> collections() async =>
      ((await _send('GET', '/api/collections')) as List)
          .map((e) => Collection.fromJson(e))
          .toList();
  Future<Collection> collection(int id) async =>
      Collection.fromJson(await _send('GET', '/api/collections/$id'));
  Future<Collection> createCollection(String title, {String? emoji}) async =>
      Collection.fromJson(
        await _send(
          'POST',
          '/api/collections',
          body: {'title': title, 'emoji': emoji},
        ),
      );
  Future<Collection> updateCollection(
    int id, {
    String? title,
    String? emoji,
    bool? friendsVisible,
  }) async => Collection.fromJson(
    await _send(
      'PATCH',
      '/api/collections/$id',
      body: {
        if (title != null) 'title': title,
        if (emoji != null) 'emoji': emoji,
        if (friendsVisible != null) 'friends_visible': friendsVisible,
      },
    ),
  );

  /// Plans a list as a trip, or changes its plan. [rev] is the plan this one was made from: if somebody else changed
  /// it meanwhile, the server says so (409) instead of losing their change.
  Future<Collection> savePlan(
    int id, {
    required int days,
    DateTime? start,
    required List<List<int>> stops,
    int? rev,
  }) async => Collection.fromJson(
    await _send(
      'PUT',
      '/api/collections/$id/plan',
      body: {
        'days': days,
        'start': start?.toIso8601String().substring(0, 10),
        'stops': [
          for (final (i, day) in stops.indexed)
            for (final p in day) {'place_id': p, 'day': i + 1},
        ],
        'rev': ?rev,
      },
    ),
  );
  Future<Collection> clearPlan(int id) async =>
      Collection.fromJson(await _send('DELETE', '/api/collections/$id/plan'));
  Future<void> deleteCollection(int id) =>
      _send('DELETE', '/api/collections/$id');
  Future<int> addToCollection(int id, List<int> placeIds) async =>
      (await _send(
            'POST',
            '/api/collections/$id/items',
            body: {'place_ids': placeIds},
          ))['added']
          as int;
  Future<void> removeFromCollection(int id, int placeId) =>
      _send('DELETE', '/api/collections/$id/items/$placeId');
  Future<Collection> joinCollection(String code) async => Collection.fromJson(
    await _send('POST', '/api/collections/join/${Uri.encodeComponent(code)}'),
  );
  Future<void> leaveCollection(int id) =>
      _send('POST', '/api/collections/$id/leave');
  Future<void> removeMember(int id, int userId) =>
      _send('DELETE', '/api/collections/$id/members/$userId');

  /// Makes a new invite link; the old one stops working.
  Future<Collection> resetInvite(int id) async => Collection.fromJson(
    await _send('POST', '/api/collections/$id/invite/reset'),
  );

  // imports (old saves from Instagram, Google Maps, screenshots, pasted links)
  /// Upload an export file as the raw body. [onSent] reports bytes sent so far.
  Future<ImportJob> importFile(
    String name,
    Stream<List<int>> bytes,
    int length, {
    void Function(int sent)? onSent,
  }) async {
    final req =
        http.StreamedRequest('POST', _u('/api/imports/file', {'name': name}))
          ..headers.addAll({
            ..._headers,
            'Content-Type': 'application/octet-stream',
          })
          ..contentLength = length;
    var sent = 0;
    bytes.listen(
      (chunk) {
        req.sink.add(chunk);
        sent += chunk.length;
        onSent?.call(sent);
      },
      onDone: req.sink.close,
      onError: (Object e) => req.sink.close(),
      cancelOnError: true,
    );
    return ImportJob.fromJson(
      await _finish(_http.send(req), const Duration(minutes: 10)),
    );
  }

  Future<ImportJob> importScreenshot(Uint8List bytes) async {
    final req = http.Request('POST', _u('/api/imports/screenshots'))
      ..headers.addAll({
        ..._headers,
        'Content-Type': 'application/octet-stream',
      })
      ..bodyBytes = bytes;
    return ImportJob.fromJson(
      await _finish(_http.send(req), const Duration(minutes: 2)),
    );
  }

  Future<ImportJob> importLinks(String text) async => ImportJob.fromJson(
    await _send('POST', '/api/imports/links', body: {'text': text}),
  );
  Future<List<ImportJob>> imports() async =>
      ((await _send('GET', '/api/imports')) as List)
          .map((e) => ImportJob.fromJson(e))
          .toList();
  Future<ImportJob> importJob(int id) async =>
      ImportJob.fromJson(await _send('GET', '/api/imports/$id'));
  Future<ImportJob> startImport(int id) async =>
      ImportJob.fromJson(await _send('POST', '/api/imports/$id/start'));
  Future<ImportJob> cancelImport(int id) async =>
      ImportJob.fromJson(await _send('POST', '/api/imports/$id/cancel'));
  Future<void> digImportItem(int sourceId) =>
      _send('POST', '/api/imports/items/$sourceId/dig');

  /// A streamed request's response, decoded like [_send]'s.
  // friends
  Future<FriendsInfo> friends() async =>
      FriendsInfo.fromJson(await _send('GET', '/api/friends'));
  Future<String> requestFriend(String username) async =>
      (await _send(
            'POST',
            '/api/friends/request',
            body: {'username': username},
          ))['status']
          as String;
  Future<({Friend friend, bool already})> addFriendByCode(String code) async {
    final j = await _send(
      'POST',
      '/api/friends/code/${Uri.encodeComponent(code)}',
    );
    return (
      friend: Friend.fromJson(j['person']),
      already: j['already'] == true,
    );
  }

  Future<String> resetFriendCode() async =>
      (await _send('POST', '/api/friends/code/reset'))['code'] as String;
  Future<void> acceptFriend(int id) => _send('POST', '/api/friends/$id/accept');
  Future<void> removeFriend(int id) => _send('DELETE', '/api/friends/$id');
  Future<FriendMap> friendMap(int id) async =>
      FriendMap.fromJson(await _send('GET', '/api/friends/$id/places'));

  /// Today's rating, hours, phone and website for a Google place. Empty for other places.
  Future<LiveDetails> placeLive(int id) async =>
      LiveDetails.fromJson(await _send('GET', '/api/places/$id/live'));

  /// Another provider's map tiles, when the server has them to give; null for Spotlist's own map.
  Future<MapTiles?> mapTiles() async {
    final j = await _send('GET', '/api/config');
    return j is Map ? MapTiles.fromJson(j['map']) : null;
  }

  Future<List<FeedGroup>> feed() async =>
      ((await _send('GET', '/api/feed')) as List)
          .map((e) => FeedGroup.fromJson(e))
          .toList();
  Future<Place> copyPlace(int id) async =>
      Place.fromJson(await _send('POST', '/api/places/$id/copy'));

  // ratings and the year recap
  Future<Place> ratePlace(int id, String verdict, int position) async =>
      Place.fromJson(
        await _send(
          'POST',
          '/api/places/$id/rate',
          body: {'verdict': verdict, 'position': position},
        ),
      );
  Future<Recap> recap(int year) async => Recap.fromJson(
    await _send(
      'GET',
      '/api/recap',
      query: {
        'year': '$year',
        'tz': '${DateTime.now().timeZoneOffset.inMinutes}',
      },
    ),
  );
  Future<Uint8List> recapCard(int year) => _file('/api/recap/card.jpg', {
    'year': '$year',
    'tz': '${DateTime.now().timeZoneOffset.inMinutes}',
  });

  Future<Uint8List> _file(String path, Map<String, String> query) async {
    final u = _u(path, query);
    late http.Response res;
    try {
      res = await _http
          .get(u, headers: _headers)
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      throw ApiException.from(e);
    }
    if (res.statusCode >= 400) throw ApiException.response(res.statusCode, '');
    return res.bodyBytes;
  }

  // group votes
  Future<Poll> createPoll(String title, List<int> placeIds) async =>
      Poll.fromJson(
        await _send(
          'POST',
          '/api/polls',
          body: {'title': title, 'place_ids': placeIds},
        ),
      );
  Future<List<Poll>> polls() async =>
      ((await _send('GET', '/api/polls')) as List)
          .map((e) => Poll.fromJson(e))
          .toList();
  Future<Poll> poll(int id) async =>
      Poll.fromJson(await _send('GET', '/api/polls/$id'));
  Future<Poll> votePoll(int id, List<int> choices) async => Poll.fromJson(
    await _send('POST', '/api/polls/$id/vote', body: {'choices': choices}),
  );
  Future<Poll> closePoll(int id) async =>
      Poll.fromJson(await _send('POST', '/api/polls/$id/close'));
  Future<void> deletePoll(int id) => _send('DELETE', '/api/polls/$id');

  Future<dynamic> _finish(
    Future<http.StreamedResponse> sending,
    Duration timeout,
  ) async {
    late http.Response res;
    try {
      res = await http.Response.fromStream(await sending.timeout(timeout));
    } catch (e) {
      throw ApiException.from(e);
    }
    final text = utf8.decode(res.bodyBytes, allowMalformed: true);
    if (res.statusCode >= 400)
      throw ApiException.response(res.statusCode, text);
    try {
      return text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      throw ApiException(-1, "That didn't load. Try again in a moment.");
    }
  }

  // Ask Spotlist
  /// The public page an invite link opens (it carries the preview card chat apps show).
  String inviteUrl(String code) => '$baseUrl/i/${Uri.encodeComponent(code)}';

  /// Ask about your saves inside a saved chat (a new chat when [chatId] is null). Streams events from the
  /// server: {t: chat|status|delta|done|error, ...}. With [regenerate] the chat's last question is answered again.
  Stream<Map<String, dynamic>> ask({
    int? chatId,
    String text = '',
    List<int> fileIds = const [],
    bool voice = false,
    bool regenerate = false,
    double? lat,
    double? lng,
  }) async* {
    final req = http.Request('POST', _u('/api/ask'))
      ..headers.addAll({..._headers, 'Accept': 'text/event-stream'})
      ..body = jsonEncode({
        'chat_id': ?chatId,
        'text': text,
        'file_ids': fileIds,
        'voice': voice,
        'regenerate': regenerate,
        if (lat != null && lng != null) 'lat': lat,
        if (lat != null && lng != null) 'lng': lng,
      });
    late http.StreamedResponse res;
    try {
      res = await _http.send(req).timeout(const Duration(seconds: 40));
    } catch (e) {
      throw ApiException.from(e);
    }
    if (res.statusCode >= 400) {
      throw ApiException.response(
        res.statusCode,
        await res.stream.bytesToString(),
      );
    }
    final lines = res.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .timeout(const Duration(seconds: 90));
    await for (final line in lines) {
      if (!line.startsWith('data: ')) continue;
      final ev = jsonDecode(line.substring(6));
      if (ev is Map<String, dynamic>) yield ev;
    }
  }

  /// Attach a photo or PDF to the next question.
  Future<ChatFile> chatFile(String name, Uint8List bytes) async {
    final req = http.Request('POST', _u('/api/chat/files', {'name': name}))
      ..headers.addAll({
        ..._headers,
        'Content-Type': 'application/octet-stream',
      })
      ..bodyBytes = bytes;
    return ChatFile.fromJson(
      await _finish(_http.send(req), const Duration(minutes: 2)),
    );
  }

  Future<List<ChatSummary>> chats({String q = ''}) async =>
      ((await _send('GET', '/api/chats', query: {'q': q})) as List)
          .map((e) => ChatSummary.fromJson(e))
          .toList();
  Future<ChatThread> chat(int id) async =>
      ChatThread.fromJson(await _send('GET', '/api/chats/$id'));
  Future<void> editChat(int id, {String? title, bool? pinned}) => _send(
    'PATCH',
    '/api/chats/$id',
    body: {'title': ?title, 'pinned': ?pinned},
  );
  Future<void> deleteChat(int id) => _send('DELETE', '/api/chats/$id');
  Future<void> deleteAllChats() => _send('DELETE', '/api/chats');

  /// A server path such as /m/abc.jpg as a full address.
  String full(String path) => path.startsWith('http') ? path : '$baseUrl$path';
}

/// What the server can offer on the sign-in page.
class AuthOptions {
  final String googleWebClientId, googleIosClientId;
  final bool emailCodes; // password reset and email confirmation by code
  const AuthOptions({
    this.googleWebClientId = '',
    this.googleIosClientId = '',
    this.emailCodes = false,
  });
  factory AuthOptions.fromJson(Map<String, dynamic> j) {
    final g = (j['google'] as Map?) ?? const {};
    return AuthOptions(
      googleWebClientId: (g['web_client_id'] as String?) ?? '',
      googleIosClientId: (g['ios_client_id'] as String?) ?? '',
      emailCodes: j['email_codes'] == true,
    );
  }
}
