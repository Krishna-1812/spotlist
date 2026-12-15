import 'package:flutter/widgets.dart';

// Data shapes returned by the Spotlist API.

const placeTypes = <String, String>{
  'restaurant': 'Restaurant',
  'cafe': 'Cafe',
  'bar': 'Bar',
  'food': 'Food',
  'attraction': 'Attraction',
  'nature': 'Nature',
  'shopping': 'Shopping',
  'accommodation': 'Stay',
  'event': 'Event',
  'activity': 'Activity',
  'other': 'Place',
};

const placeEmoji = <String, String>{
  'restaurant': '🍽️',
  'cafe': '☕',
  'bar': '🍸',
  'food': '🥐',
  'attraction': '🏛️',
  'nature': '🌿',
  'shopping': '🛍️',
  'accommodation': '🛏️',
  'event': '🎟️',
  'activity': '🎯',
  'other': '📍',
};

String _s(dynamic v) => v == null ? '' : v.toString();

/// Where a saved place's details came from (the caption, a comment, the web...).
class Evidence {
  final String via, author, quote, url, note, pinnedAt;
  final bool isCreator, approximate;
  const Evidence({
    this.via = '',
    this.author = '',
    this.quote = '',
    this.url = '',
    this.note = '',
    this.pinnedAt = '',
    this.isCreator = false,
    this.approximate = false,
  });
  factory Evidence.fromJson(dynamic j) {
    final m = (j as Map?)?.cast<String, dynamic>() ?? const {};
    return Evidence(
      via: _s(m['via']),
      author: _s(m['author']),
      quote: _s(m['quote']),
      url: _s(m['url']),
      note: _s(m['note']),
      pinnedAt: _s(m['pinned_at']),
      isCreator: m['is_creator'] == true,
      approximate: m['approximate'] == true,
    );
  }

  /// Worth showing: the place came from somewhere other than the post's own words.
  bool get isDugUp => via == 'comment' || via == 'web';
  String get headline => switch (via) {
    'comment' =>
      isCreator
          ? "From the creator's reply in the comments"
          : 'From @$author in the comments',
    'web' => 'Found by searching the web',
    'pasted' => 'From what you typed',
    _ => '',
  };
}

/// One finished step of reading a link, e.g. {step: comments, count: 40, found: 1}.
class CheckedStep {
  final String step, error;
  final int? count, found;
  CheckedStep(this.step, this.error, this.count, this.found);
  factory CheckedStep.fromJson(dynamic j) {
    final m = (j as Map).cast<String, dynamic>();
    return CheckedStep(
      _s(m['step']),
      _s(m['error']),
      m['count'] as int?,
      m['found'] as int?,
    );
  }
}

/// What Google says about a place right now: rating, opening hours, phone and website. The app asks each time
/// the place is opened and never keeps it (Google's terms).
class LiveDetails {
  final double? rating;
  final int? ratingCount;
  final String website, phone;
  final List<String> openingHours;
  const LiveDetails({
    this.rating,
    this.ratingCount,
    this.website = '',
    this.phone = '',
    this.openingHours = const [],
  });

  static const none = LiveDetails();

  factory LiveDetails.fromJson(Object? j) {
    if (j is! Map) return none;
    String https(Object? u) =>
        u is String && (u.startsWith('https://') || u.startsWith('http://'))
        ? u
        : '';
    return LiveDetails(
      rating: (j['rating'] as num?)?.toDouble(),
      ratingCount: (j['rating_count'] as num?)?.toInt(),
      website: https(j['website']),
      phone: _s(j['phone']),
      openingHours: ((j['opening_hours'] as List?) ?? []).map(_s).toList(),
    );
  }

  bool get isEmpty =>
      rating == null &&
      website.isEmpty &&
      phone.isEmpty &&
      openingHours.isEmpty;
}

class Place {
  final int id;
  final String name, type, address, city, country, countryCode;
  final double? lat, lng;
  final double? rating;
  final int? ratingCount;
  final String website, phone, mapsUrl, summary, note;

  /// Where the place's match came from: 'google' or 'osm' ('' for older saves).
  final String provider;
  final List<String> openingHours, recommended;
  final String priceHint;
  final bool liked, visited;
  final String verdict; // loved | fine | meh once rated, else ''
  final double?
  rank; // order among places with the same verdict (higher is better)
  final double? visitedAt; // epoch seconds
  final double? createdAt; // when it was saved, epoch seconds
  final int? distanceM;
  final List<SourceRef> sources;
  final List<CollectionRef> collections;
  final bool mine;
  final Evidence evidence; // set when the place comes inside a link result
  final List<FriendSave> friends; // friends who saved this same place
  final PersonRef? owner; // set when it is someone else's save (a friend's)
  final int?
  myCopy; // my own save of this same place, when looking at a friend's
  final bool alsoMine; // in a friend's map: I saved it too

  /// Where the save first came from: the kind of link (instagram, tiktok, youtube, google_maps, web,
  /// screenshot) and who posted it. '' when unknown (an older server, or a place saved by hand).
  final String sourceKind, sourceAuthor;

  Place({
    required this.id,
    required this.name,
    required this.type,
    this.address = '',
    this.city = '',
    this.country = '',
    this.countryCode = '',
    this.lat,
    this.lng,
    this.rating,
    this.ratingCount,
    this.website = '',
    this.phone = '',
    this.mapsUrl = '',
    this.summary = '',
    this.note = '',
    this.provider = '',
    this.openingHours = const [],
    this.recommended = const [],
    this.priceHint = '',
    this.liked = false,
    this.visited = false,
    this.verdict = '',
    this.rank,
    this.visitedAt,
    this.createdAt,
    this.distanceM,
    this.sources = const [],
    this.collections = const [],
    this.mine = true,
    this.evidence = const Evidence(),
    this.friends = const [],
    this.owner,
    this.myCopy,
    this.alsoMine = false,
    this.sourceKind = '',
    this.sourceAuthor = '',
  });

  factory Place.fromJson(Map<String, dynamic> j) {
    final details = (j['details'] as Map?)?.cast<String, dynamic>() ?? {};
    final sources = ((j['sources'] as List?) ?? [])
        .map((e) => SourceRef.fromJson(e))
        .toList();
    String first(String key, String Function(SourceRef) of) {
      final v = _s(j[key]);
      return v.isNotEmpty || sources.isEmpty ? v : of(sources.first);
    }

    return Place(
      id: j['id'] as int,
      name: _s(j['name']),
      type: placeTypes.containsKey(j['type']) ? j['type'] as String : 'other',
      address: _s(j['address']),
      city: _s(j['city']),
      country: _s(j['country']),
      countryCode: _s(j['country_code']),
      lat: (j['lat'] as num?)?.toDouble(),
      lng: (j['lng'] as num?)?.toDouble(),
      rating: (j['rating'] as num?)?.toDouble(),
      ratingCount: j['rating_count'] as int?,
      website: _s(j['website']),
      phone: _s(j['phone']),
      mapsUrl: _s(j['maps_url']),
      summary: _s(j['summary']),
      note: _s(j['note']),
      provider: _s(j['provider']),
      openingHours: ((j['opening_hours'] as List?) ?? []).map(_s).toList(),
      recommended: ((details['recommended'] as List?) ?? []).map(_s).toList(),
      priceHint: _s(details['price_hint']),
      liked: j['liked'] == true,
      visited: j['visited'] == true,
      verdict: _s(j['verdict']),
      rank: (j['rank'] as num?)?.toDouble(),
      visitedAt: (j['visited_at'] as num?)?.toDouble(),
      createdAt: (j['created_at'] as num?)?.toDouble(),
      distanceM: j['distance_m'] as int?,
      sources: sources,
      sourceKind: first('source_kind', (s) => s.kind),
      sourceAuthor: first('source_author', (s) => s.author),
      collections: ((j['collections'] as List?) ?? [])
          .map((e) => CollectionRef.fromJson(e))
          .toList(),
      mine: j['mine'] != false,
      evidence: Evidence.fromJson(j['evidence']),
      friends: ((j['friends'] as List?) ?? [])
          .map((e) => FriendSave.fromJson(e))
          .toList(),
      owner: j['owner'] is Map ? PersonRef.fromJson(j['owner']) : null,
      myCopy: j['my_copy'] as int?,
      alsoMine: j['also_mine'] == true,
    );
  }

  /// This place with what Google says about it right now laid over what was saved.
  Place withLive(LiveDetails l) => Place(
    id: id,
    name: name,
    type: type,
    address: address,
    city: city,
    country: country,
    countryCode: countryCode,
    lat: lat,
    lng: lng,
    rating: l.rating ?? rating,
    ratingCount: l.rating != null ? l.ratingCount : ratingCount,
    website: l.website.isNotEmpty ? l.website : website,
    phone: l.phone.isNotEmpty ? l.phone : phone,
    mapsUrl: mapsUrl,
    summary: summary,
    note: note,
    provider: provider,
    openingHours: l.openingHours.isNotEmpty ? l.openingHours : openingHours,
    recommended: recommended,
    priceHint: priceHint,
    liked: liked,
    visited: visited,
    verdict: verdict,
    rank: rank,
    visitedAt: visitedAt,
    createdAt: createdAt,
    distanceM: distanceM,
    sources: sources,
    collections: collections,
    mine: mine,
    evidence: evidence,
    friends: friends,
    owner: owner,
    myCopy: myCopy,
    alsoMine: alsoMine,
    sourceKind: sourceKind,
    sourceAuthor: sourceAuthor,
  );

  /// Who posted what it was saved from, as people know them ("@blrfood", "Bangalore Food Walks").
  String get creator => creatorName(sourceKind, sourceAuthor);

  /// Came from a video post (a reel, a TikTok, a YouTube video).
  bool get fromVideo =>
      const {'instagram', 'tiktok', 'youtube'}.contains(sourceKind);

  /// The line that brings a save back to mind in a list: your own note, else who posted it and what to try
  /// there (or, failing that, why it was saved).
  String get memory {
    if (note.isNotEmpty) return '“$note”';
    final what = recommended.isNotEmpty
        ? recommended.take(2).join(', ')
        : summary
              .split(RegExp(r'(?<=[.!?])\s'))
              .first
              .replaceAll(RegExp(r'[.]$'), '');
    final line = [
      if (creator.isNotEmpty) creator,
      if (what.isNotEmpty) what,
    ].join(' · ');
    return line.isNotEmpty
        ? line
        : [typeLabel, if (city.isNotEmpty) city].join(' · ');
  }

  String get emoji => placeEmoji[type] ?? '📍';
  String get typeLabel => placeTypes[type] ?? 'Place';
  String get where => [city, country].where((s) => s.isNotEmpty).join(', ');
  bool get hasLocation => lat != null && lng != null;
}

class SourceRef {
  final int id;
  final String url, kind, title, author, thumbnailUrl;
  final Evidence evidence;
  SourceRef(
    this.id,
    this.url,
    this.kind,
    this.title,
    this.author,
    this.thumbnailUrl,
    this.evidence,
  );
  String get creator => creatorName(kind, author);

  /// "Instagram", "TikTok", "YouTube", "Google Maps", a website's name, or "Your screenshot".
  String get label => sourceLabel(kind, url);

  factory SourceRef.fromJson(Map<String, dynamic> j) => SourceRef(
    j['id'] as int,
    _s(j['url']),
    _s(j['kind']),
    _s(j['title']),
    _s(j['author']),
    _s(j['thumbnail_url']),
    Evidence.fromJson(j['evidence']),
  );
}

/// An Instagram author is a username, shown with its @; TikTok and YouTube give a display name, shown as it is.
String creatorName(String kind, String author) {
  final a = author.trim();
  if (a.isEmpty) return '';
  return kind == 'instagram' && !a.startsWith('@') ? '@$a' : a;
}

String sourceLabel(String kind, String url) => switch (kind) {
  'instagram' => 'Instagram',
  'tiktok' => 'TikTok',
  'youtube' => 'YouTube',
  'google_maps' || 'maps' => 'Google Maps',
  'screenshot' => 'Your screenshot',
  _ => switch (Uri.tryParse(url)?.host ?? '') {
    '' => 'The web',
    final host => host.replaceFirst(RegExp(r'^(www|m)\.'), ''),
  },
};

class CollectionRef {
  final int id;
  final String title, emoji;
  CollectionRef(this.id, this.title, this.emoji);
  factory CollectionRef.fromJson(Map<String, dynamic> j) =>
      CollectionRef(j['id'] as int, _s(j['title']), _s(j['emoji']));
}

class LinkSource {
  final int id;
  final String url,
      kind,
      status,
      title,
      caption,
      author,
      thumbnailUrl,
      summary,
      error;
  final String stage; // while processing: caption | comments | web
  final List<CheckedStep> checked;
  final List<Place> places;
  final bool alreadySaved;
  final CollectionRef? list; // the list Spotlist filed this save into, if any

  LinkSource({
    required this.id,
    required this.url,
    required this.kind,
    required this.status,
    this.title = '',
    this.caption = '',
    this.author = '',
    this.thumbnailUrl = '',
    this.summary = '',
    this.error = '',
    this.stage = '',
    this.checked = const [],
    this.places = const [],
    this.alreadySaved = false,
    this.list,
  });

  factory LinkSource.fromJson(Map<String, dynamic> j) => LinkSource(
    id: j['id'] as int,
    url: _s(j['url']),
    kind: _s(j['kind']),
    status: _s(j['status']),
    title: _s(j['title']),
    caption: _s(j['caption']),
    author: _s(j['author']),
    thumbnailUrl: _s(j['thumbnail_url']),
    summary: _s(j['summary']),
    error: _s(j['error']),
    stage: _s(j['stage']),
    checked: ((j['checked'] as List?) ?? []).map(CheckedStep.fromJson).toList(),
    places: ((j['places'] as List?) ?? [])
        .map((e) => Place.fromJson(e))
        .toList(),
    alreadySaved: j['already_saved'] == true,
    list: j['list'] is Map
        ? CollectionRef.fromJson(Map<String, dynamic>.from(j['list']))
        : null,
  );

  bool get processing => status == 'processing';
  bool get failed => status == 'failed';
  String get kindLabel =>
      const {
        'instagram': 'Instagram',
        'tiktok': 'TikTok',
        'youtube': 'YouTube',
        'google_maps': 'Google Maps',
      }[kind] ??
      'Web';
}

class Member {
  final int id;
  final String displayName, username, role;
  Member(this.id, this.displayName, this.username, this.role);
  factory Member.fromJson(Map<String, dynamic> j) => Member(
    j['id'] as int,
    _s(j['display_name']),
    _s(j['username']),
    _s(j['role']),
  );
}

class Collection {
  final int id;
  final String title, emoji, role, inviteCode;
  final bool isPublic, auto, friendsVisible;
  final int count;
  final List<Member> members;
  final List<String> cities;
  final List<Place> items;

  /// How many cities its places are in, and where they are (newest first) for the card's small map.
  final int cityCount;
  final List<ListPin> pins;

  Collection({
    required this.id,
    required this.title,
    this.emoji = '',
    this.role = '',
    this.inviteCode = '',
    this.isPublic = false,
    this.auto = false,
    this.friendsVisible = true,
    this.count = 0,
    this.members = const [],
    this.cities = const [],
    this.items = const [],
    this.cityCount = 0,
    this.pins = const [],
  });

  factory Collection.fromJson(Map<String, dynamic> j) => Collection(
    id: j['id'] as int,
    title: _s(j['title']),
    emoji: _s(j['emoji']),
    role: _s(j['role']),
    inviteCode: _s(j['invite_code']),
    isPublic: j['is_public'] == true,
    auto: j['auto'] == true,
    friendsVisible: j['friends_visible'] != false,
    count: (j['count'] as int?) ?? 0,
    members: ((j['members'] as List?) ?? [])
        .map((e) => Member.fromJson(e))
        .toList(),
    cities: ((j['cities'] as List?) ?? []).map(_s).toList(),
    items: ((j['items'] as List?) ?? []).map((e) => Place.fromJson(e)).toList(),
    cityCount: (j['city_count'] as int?) ?? 0,
    pins: [
      for (final p in (j['pins'] as List?) ?? const [])
        if (p is List && p.length >= 3 && p[0] is num && p[1] is num)
          ListPin((p[0] as num).toDouble(), (p[1] as num).toDouble(), _s(p[2])),
    ],
  );

  bool get isOwner => role == 'owner';

  /// Where the list is, in words: "Lisbon", "Lisbon and Porto", or "5 cities".
  String get where {
    final n = cityCount > 0 ? cityCount : cities.length;
    if (n == 0 || cities.isEmpty) return '';
    if (n == 1) return cities.first;
    if (n == 2 && cities.length >= 2) return '${cities[0]} and ${cities[1]}';
    return '$n cities';
  }

  String get displayEmoji => emoji.isEmpty ? '🗺️' : emoji;
}

class ListPin {
  final double lat, lng;
  final String type;
  const ListPin(this.lat, this.lng, this.type);
}

class CityGroup {
  final String city;
  final int count;
  final double? lat, lng;
  CityGroup(this.city, this.count, this.lat, this.lng);
}

class CountryGroup {
  final String country, countryCode;
  final int count;
  final List<CityGroup> cities;
  CountryGroup(this.country, this.countryCode, this.count, this.cities);

  factory CountryGroup.fromJson(Map<String, dynamic> j) => CountryGroup(
    _s(j['country']),
    _s(j['country_code']),
    (j['count'] as int?) ?? 0,
    ((j['cities'] as List?) ?? [])
        .map(
          (c) => CityGroup(
            _s(c['city']),
            (c['count'] as int?) ?? 0,
            (c['lat'] as num?)?.toDouble(),
            (c['lng'] as num?)?.toDouble(),
          ),
        )
        .toList(),
  );

  String get flag {
    if (countryCode.length != 2) return '🌍';
    final cc = countryCode.toUpperCase();
    return String.fromCharCodes(cc.codeUnits.map((c) => 0x1F1E6 + c - 65));
  }
}

class Me {
  final int id;
  final String displayName, username;
  final int saves, cities, countries, visited;
  final bool autoLists; // file new saves into lists automatically
  final String shareMode; // what friends see: all | lists | none
  final bool shareChosen; // the person picked shareMode themselves
  final bool hasPassword; // can sign in on another phone
  final String email; // signs in with the password; '' when none
  final bool emailVerified; // a code or Google proved the inbox
  final bool google; // can continue with Google
  Me(
    this.id,
    this.displayName,
    this.username,
    this.saves,
    this.cities,
    this.countries,
    this.visited, {
    this.autoLists = true,
    this.shareMode = 'all',
    this.shareChosen = false,
    this.hasPassword = false,
    this.email = '',
    this.emailVerified = false,
    this.google = false,
  });

  /// Can get back into this account from another phone.
  bool get canSignInElsewhere => hasPassword || google;
  factory Me.fromJson(Map<String, dynamic> j) {
    final s = (j['stats'] as Map?) ?? {};
    return Me(
      j['id'] as int,
      _s(j['display_name']),
      _s(j['username']),
      (s['n'] as int?) ?? 0,
      (s['cities'] as int?) ?? 0,
      (s['countries'] as int?) ?? 0,
      (s['visited'] as int?) ?? 0,
      autoLists: j['auto_lists'] != false,
      shareMode: _s(j['share_mode']).isEmpty ? 'all' : _s(j['share_mode']),
      shareChosen: j['share_chosen'] == true,
      hasPassword: j['has_password'] == true,
      email: _s(j['email']),
      emailVerified: j['email_verified'] == true,
      google: j['google'] == true,
    );
  }
}

class SearchHit {
  final String name,
      address,
      city,
      country,
      countryCode,
      provider,
      providerId,
      primaryType;
  final double lat, lng;
  SearchHit(
    this.name,
    this.address,
    this.city,
    this.country,
    this.countryCode,
    this.provider,
    this.providerId,
    this.primaryType,
    this.lat,
    this.lng,
  );
  factory SearchHit.fromJson(Map<String, dynamic> j) => SearchHit(
    _s(j['name']),
    _s(j['address']),
    _s(j['city']),
    _s(j['country']),
    _s(j['country_code']),
    _s(j['provider']),
    _s(j['provider_id']),
    _s(j['primary_type']),
    (j['lat'] as num).toDouble(),
    (j['lng'] as num).toDouble(),
  );
  Map<String, dynamic> toSaveJson() => {
    'name': name,
    'lat': lat,
    'lng': lng,
    'address': address,
    'city': city,
    'country': country,
    'country_code': countryCode,
    'provider': provider,
    'provider_id': providerId,
    'primary_type': primaryType,
  };
}

/// Bringing in old saves: an Instagram or Google export, pasted links or screenshots.
class ImportJob {
  final int id;
  final String kind, status;
  final int already, total, staged, queued, processing, done, failed, places;
  final int allowance, dailyLimit;
  final List<({String title, int count})> lists;
  final List<Place> recent;
  final List<ImportFailure> failures;
  ImportJob({
    required this.id,
    required this.kind,
    required this.status,
    this.already = 0,
    this.total = 0,
    this.staged = 0,
    this.queued = 0,
    this.processing = 0,
    this.done = 0,
    this.failed = 0,
    this.places = 0,
    this.allowance = 0,
    this.dailyLimit = 0,
    this.lists = const [],
    this.recent = const [],
    this.failures = const [],
  });

  factory ImportJob.fromJson(Map<String, dynamic> j) => ImportJob(
    id: j['id'] as int,
    kind: _s(j['kind']),
    status: _s(j['status']),
    already: (j['already'] as int?) ?? 0,
    total: (j['total'] as int?) ?? 0,
    staged: (j['staged'] as int?) ?? 0,
    queued: (j['queued'] as int?) ?? 0,
    processing: (j['processing'] as int?) ?? 0,
    done: (j['done'] as int?) ?? 0,
    failed: (j['failed'] as int?) ?? 0,
    places: (j['places'] as int?) ?? 0,
    allowance: (j['allowance'] as int?) ?? 0,
    dailyLimit: (j['daily_limit'] as int?) ?? 0,
    lists: [
      for (final l in (j['lists'] as List? ?? const []))
        (title: _s(l['title']), count: (l['count'] as int?) ?? 0),
    ],
    recent: [
      for (final p in (j['recent'] as List? ?? const []))
        Place.fromJson((p as Map).cast<String, dynamic>()),
    ],
    failures: [
      for (final f in (j['failures'] as List? ?? const []))
        ImportFailure.fromJson((f as Map).cast<String, dynamic>()),
    ],
  );

  bool get running => status == 'running';
  bool get paused => status == 'paused';
  bool get finished => status == 'done';
  bool get preview => status == 'preview';

  /// Items read so far, and items this run will read in all (the rest wait for tomorrow's allowance).
  int get read => done + failed;
  int get inRun => done + failed + queued + processing;
  double get progress => inRun == 0 ? 0 : read / inRun;

  String get label => switch (kind) {
    'instagram' => 'Instagram saves',
    'google' => 'Google Maps lists',
    'screenshots' => 'Screenshots',
    'links' => 'Pasted links',
    _ => 'Saves',
  };
  String get emoji => switch (kind) {
    'instagram' => '📸',
    'google' => '🗺️',
    'screenshots' => '🖼️',
    'links' => '🔗',
    _ => '📦',
  };
}

/// An imported post that didn't give a place (yet).
class ImportFailure {
  final int id;
  final String url, kind, error, title, author, thumbnailUrl, list;
  ImportFailure({
    required this.id,
    this.url = '',
    this.kind = '',
    this.error = '',
    this.title = '',
    this.author = '',
    this.thumbnailUrl = '',
    this.list = '',
  });
  factory ImportFailure.fromJson(Map<String, dynamic> j) => ImportFailure(
    id: j['id'] as int,
    url: _s(j['url']),
    kind: _s(j['kind']),
    error: _s(j['error']),
    title: _s(j['title']),
    author: _s(j['author']),
    thumbnailUrl: _s(j['thumbnail_url']),
    list: _s(j['list']),
  );
}

// ------------------------------------------------------------------ friends
class PersonRef {
  final int id;
  final String displayName;
  const PersonRef(this.id, this.displayName);
  factory PersonRef.fromJson(Map<String, dynamic> j) =>
      PersonRef(j['id'] as int, _s(j['display_name']));
  String get initial => displayName.trim().isEmpty
      ? '?'
      : displayName.trim().characters.first.toUpperCase();
  String get first => displayName.trim().split(RegExp(r'\s+')).first;
}

/// A friend who saved the same place as the one you're looking at.
class FriendSave {
  final PersonRef person;
  final int placeId;
  final bool visited, liked;
  FriendSave(this.person, this.placeId, this.visited, this.liked);
  factory FriendSave.fromJson(Map<String, dynamic> j) => FriendSave(
    PersonRef.fromJson(j),
    (j['place_id'] as int?) ?? 0,
    j['visited'] == true,
    j['liked'] == true,
  );
}

class Friend {
  final PersonRef person;
  final String username;
  final int places, cities;
  final String shares; // all | lists | none (only for friends)
  final double? at; // when they became friends / sent the request
  Friend(
    this.person,
    this.username,
    this.places,
    this.cities,
    this.shares,
    this.at,
  );
  factory Friend.fromJson(Map<String, dynamic> j) => Friend(
    PersonRef.fromJson(j),
    _s(j['username']),
    (j['places'] as int?) ?? 0,
    (j['cities'] as int?) ?? 0,
    _s(j['shares']),
    ((j['since'] ?? j['at']) as num?)?.toDouble(),
  );
  int get id => person.id;
  String get name => person.displayName;
}

class FriendsInfo {
  final String code, shareMode;
  final bool shareChosen;
  final List<Friend> friends, incoming, outgoing;
  FriendsInfo({
    this.code = '',
    this.shareMode = 'all',
    this.shareChosen = false,
    this.friends = const [],
    this.incoming = const [],
    this.outgoing = const [],
  });
  factory FriendsInfo.fromJson(Map<String, dynamic> j) {
    List<Friend> l(String k) =>
        ((j[k] as List?) ?? []).map((e) => Friend.fromJson(e)).toList();
    return FriendsInfo(
      code: _s(j['code']),
      shareMode: _s(j['share_mode']).isEmpty ? 'all' : _s(j['share_mode']),
      shareChosen: j['share_chosen'] == true,
      friends: l('friends'),
      incoming: l('incoming'),
      outgoing: l('outgoing'),
    );
  }
}

/// One line of the friends feed: a friend saved (or went to) one or more places in a city on one day.
class FeedGroup {
  final String kind; // saved | visited
  final double at;
  final String city, country;
  final PersonRef friend;
  final List<Place> places;
  final int count;

  /// How many of the group's places (shown or not) I've saved too.
  final int yoursToo;
  FeedGroup(
    this.kind,
    this.at,
    this.city,
    this.country,
    this.friend,
    this.places,
    this.count, [
    this.yoursToo = 0,
  ]);
  factory FeedGroup.fromJson(Map<String, dynamic> j) => FeedGroup(
    _s(j['kind']),
    (j['at'] as num).toDouble(),
    _s(j['city']),
    _s(j['country']),
    PersonRef.fromJson(j['friend']),
    ((j['places'] as List?) ?? [])
        .map((e) => Place.fromJson({...e, 'mine': false}))
        .toList(),
    (j['count'] as int?) ?? 0,
    (j['yours_too'] as int?) ?? 0,
  );
  bool get visited => kind == 'visited';
}

class FriendList {
  final int id;
  final String title, emoji;
  final List<int> placeIds;
  FriendList(this.id, this.title, this.emoji, this.placeIds);
  factory FriendList.fromJson(Map<String, dynamic> j) => FriendList(
    j['id'] as int,
    _s(j['title']),
    _s(j['emoji']),
    ((j['place_ids'] as List?) ?? []).cast<int>(),
  );
}

class FriendMap {
  final Friend friend;
  final List<Place> places;
  final List<FriendList> lists;
  FriendMap(this.friend, this.places, this.lists);
  factory FriendMap.fromJson(Map<String, dynamic> j) => FriendMap(
    Friend.fromJson(j['person']),
    ((j['places'] as List?) ?? []).map((e) => Place.fromJson(e)).toList(),
    ((j['lists'] as List?) ?? []).map((e) => FriendList.fromJson(e)).toList(),
  );
}

/// "3 hours ago" style, short.
String ago(double epochSeconds) {
  final d = DateTime.now().difference(
    DateTime.fromMillisecondsSinceEpoch((epochSeconds * 1000).round()),
  );
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m ago';
  if (d.inHours < 24) return '${d.inHours}h ago';
  if (d.inDays == 1) return 'yesterday';
  if (d.inDays < 7) return '${d.inDays} days ago';
  if (d.inDays < 30) return '${(d.inDays / 7).floor()}w ago';
  return '${(d.inDays / 30).floor()}mo ago';
}

// ------------------------------------------------------------------ group votes
class PollOption {
  final int idx;
  final int? placeId;
  final String name, type, emoji, city, mapsUrl;
  final double? lat, lng, rating;
  final int votes;
  final List<String> who;
  PollOption({
    required this.idx,
    this.placeId,
    required this.name,
    this.type = 'other',
    this.emoji = '📍',
    this.city = '',
    this.mapsUrl = '',
    this.lat,
    this.lng,
    this.rating,
    this.votes = 0,
    this.who = const [],
  });
  factory PollOption.fromJson(Map<String, dynamic> j) => PollOption(
    idx: j['idx'] as int,
    placeId: j['place_id'] as int?,
    name: _s(j['name']),
    type: _s(j['type']),
    emoji:
        placeEmoji[_s(j['type'])] ??
        (_s(j['emoji']).isEmpty ? '📍' : _s(j['emoji'])),
    city: _s(j['city']),
    mapsUrl: _s(j['maps_url']),
    lat: (j['lat'] as num?)?.toDouble(),
    lng: (j['lng'] as num?)?.toDouble(),
    rating: (j['rating'] as num?)?.toDouble(),
    votes: (j['votes'] as int?) ?? 0,
    who: ((j['who'] as List?) ?? []).map(_s).toList(),
  );
}

class Poll {
  final int id;
  final String code, title, url;
  final double createdAt, closesAt;
  final bool closed;
  final int? winner, leader;
  final int voters;
  final List<String> names;
  final List<PollOption> options;
  final List<int> myPicks;
  Poll({
    required this.id,
    required this.code,
    required this.title,
    this.url = '',
    this.createdAt = 0,
    this.closesAt = 0,
    this.closed = false,
    this.winner,
    this.leader,
    this.voters = 0,
    this.names = const [],
    this.options = const [],
    this.myPicks = const [],
  });
  factory Poll.fromJson(Map<String, dynamic> j) => Poll(
    id: j['id'] as int,
    code: _s(j['code']),
    title: _s(j['title']),
    url: _s(j['url']),
    createdAt: (j['created_at'] as num?)?.toDouble() ?? 0,
    closesAt: (j['closes_at'] as num?)?.toDouble() ?? 0,
    closed: j['closed'] == true,
    winner: j['winner'] as int?,
    leader: j['leader'] as int?,
    voters: (j['voters'] as int?) ?? 0,
    names: ((j['names'] as List?) ?? []).map(_s).toList(),
    options: ((j['options'] as List?) ?? [])
        .map((e) => PollOption.fromJson(e))
        .toList(),
    myPicks: ((j['my_picks'] as List?) ?? []).cast<int>(),
  );
  PollOption? get winning => winner == null ? null : options[winner!];
  PollOption? get leading => leader == null ? null : options[leader!];
  int get topVotes => options.fold(0, (a, o) => o.votes > a ? o.votes : a);
}

// ------------------------------------------------------------------ ratings
/// The score bands each verdict maps to (same as backend/app/ratings.py).
const verdictBands = <String, (double, double)>{
  'loved': (7.0, 10.0),
  'fine': (4.0, 6.9),
  'meh': (0.0, 3.9),
};

/// The i-th best (0-based) of n places in a band, rounded half-up to one decimal like the server.
double bandScore(String verdict, int i, int n) {
  final (lo, hi) = verdictBands[verdict]!;
  final x = lo + (hi - lo) * (n - i) / n;
  return (x * 10 + 0.5).floorToDouble() / 10;
}

/// Places with this verdict, best first (rank high to low, then oldest first, as the server orders them).
List<Place> rankedTier(
  Iterable<Place> places,
  String verdict, {
  int? exclude,
}) =>
    places.where((p) => p.verdict == verdict && p.id != exclude).toList()
      ..sort((a, b) {
        final r = (b.rank ?? 0).compareTo(a.rank ?? 0);
        return r != 0 ? r : a.id.compareTo(b.id);
      });

Map<int, double> computeScores(Iterable<Place> places) {
  final out = <int, double>{};
  for (final v in verdictBands.keys) {
    final t = rankedTier(places, v);
    for (var i = 0; i < t.length; i++) {
      out[t[i].id] = bandScore(v, i, t.length);
    }
  }
  return out;
}

class RecapPlace {
  final int id;
  final String name, type, city, verdict;
  final double? score;
  RecapPlace.fromJson(Map<String, dynamic> j)
    : id = j['id'] as int,
      name = _s(j['name']),
      type = _s(j['type']),
      city = _s(j['city']),
      verdict = _s(j['verdict']),
      score = (j['score'] as num?)?.toDouble();
  String get emoji => placeEmoji[type] ?? '📍';
}

class Recap {
  final int year,
      visited,
      saved,
      rated,
      loved,
      cityCount,
      countryCount,
      votesDecided;
  final List<({String city, String country, int count})> cities;
  final List<({String type, int count})> types;
  final String personaTitle, personaEmoji, personaType;
  final int personaShare;
  final List<int> months;
  final int? busiestMonth;
  final String busiestName;
  final List<RecapPlace> top;
  final RecapPlace? first;
  Recap.fromJson(Map<String, dynamic> j)
    : year = j['year'] as int,
      visited = j['visited'] as int,
      saved = j['saved'] as int,
      rated = j['rated'] as int,
      loved = j['loved'] as int,
      cityCount = j['city_count'] as int,
      countryCount = j['country_count'] as int,
      votesDecided = (j['votes_decided'] as int?) ?? 0,
      cities = [
        for (final c in (j['cities'] as List))
          (
            city: _s(c['city']),
            country: _s(c['country']),
            count: c['count'] as int,
          ),
      ],
      types = [
        for (final t in (j['types'] as List))
          (type: _s(t['type']), count: t['count'] as int),
      ],
      personaTitle = _s(j['persona']['title']),
      personaEmoji = _s(j['persona']['emoji']),
      personaType = _s(j['persona']['type']),
      personaShare = (j['persona']['share'] as int?) ?? 0,
      months = (j['months'] as List).cast<int>(),
      busiestMonth = j['busiest_month'] as int?,
      busiestName = _s(j['busiest_name']),
      top = [for (final t in (j['top'] as List)) RecapPlace.fromJson(t)],
      first = j['first'] == null ? null : RecapPlace.fromJson(j['first']);
}

// ------------------------------------------------------------------ Ask Spotlist chats
/// A photo or PDF attached to a question.
class ChatFile {
  final int id;
  final String kind; // image | pdf
  final String name, url;
  final int size, pages, width, height;
  const ChatFile({
    required this.id,
    required this.kind,
    required this.name,
    this.url = '',
    this.size = 0,
    this.pages = 0,
    this.width = 0,
    this.height = 0,
  });
  bool get isImage => kind == 'image';
  factory ChatFile.fromJson(Map<String, dynamic> j) => ChatFile(
    id: j['id'] as int,
    kind: (j['kind'] as String?) ?? 'image',
    name: (j['name'] as String?) ?? '',
    url: (j['url'] as String?) ?? '',
    size: (j['size'] as int?) ?? 0,
    pages: (j['pages'] as int?) ?? 0,
    width: (j['width'] as int?) ?? 0,
    height: (j['height'] as int?) ?? 0,
  );
}

/// One saved chat in the history list.
class ChatSummary {
  final int id;
  final String title, preview;
  final bool pinned;
  final int asked, files;
  final DateTime updated;
  const ChatSummary({
    required this.id,
    required this.title,
    required this.preview,
    required this.pinned,
    required this.asked,
    required this.files,
    required this.updated,
  });
  factory ChatSummary.fromJson(Map<String, dynamic> j) => ChatSummary(
    id: j['id'] as int,
    title: (j['title'] as String?) ?? '',
    preview: (j['preview'] as String?) ?? '',
    pinned: j['pinned'] == true,
    asked: (j['asked'] as int?) ?? 0,
    files: (j['files'] as int?) ?? 0,
    updated: DateTime.fromMillisecondsSinceEpoch(
      (((j['updated_at'] as num?) ?? 0) * 1000).round(),
    ),
  );
}

class ChatMessage {
  final bool mine, voice, stopped;
  final String text;
  final List<ChatFile> files;
  final List<Place> places;
  final List<String> followups;
  const ChatMessage({
    required this.mine,
    required this.text,
    this.voice = false,
    this.stopped = false,
    this.files = const [],
    this.places = const [],
    this.followups = const [],
  });
  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
    mine: j['role'] == 'user',
    text: (j['text'] as String?) ?? '',
    voice: j['voice'] == true,
    stopped: j['stopped'] == true,
    files: ((j['files'] as List?) ?? [])
        .map((e) => ChatFile.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    places: ((j['places'] as List?) ?? [])
        .map((e) => Place.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
    followups: ((j['followups'] as List?) ?? []).cast<String>(),
  );
}

class ChatThread {
  final int id;
  final String title;
  final bool pinned;
  final List<ChatMessage> messages;
  const ChatThread({
    required this.id,
    required this.title,
    required this.pinned,
    required this.messages,
  });
  factory ChatThread.fromJson(Map<String, dynamic> j) => ChatThread(
    id: j['id'] as int,
    title: (j['title'] as String?) ?? '',
    pinned: j['pinned'] == true,
    messages: ((j['messages'] as List?) ?? [])
        .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e)))
        .toList(),
  );
}

// ------------------------------------------------------------------ map tiles
/// Where the map's tiles come from. The server can move the app to a styled provider without an update; until it
/// does, maps use OpenStreetMap's own tiles, recoloured to Spotlist's palette.
class MapStyle {
  final String url, darkUrl, attribution;

  /// The provider's own colours, light and dark, which the app shows as they are. Otherwise it recolours them.
  final bool styled, styledDark;

  /// 'google' for Google's tiles, which show the Google Maps logo and ask Google for the credit of the map in
  /// view ([viewport] for the light map, [viewportDark] for the dark one). '' for any other provider.
  final String provider, viewport, viewportDark;
  const MapStyle({
    required this.url,
    required this.darkUrl,
    required this.attribution,
    this.styled = false,
    this.styledDark = false,
    this.provider = '',
    this.viewport = '',
    this.viewportDark = '',
  });

  bool get isGoogle => provider == 'google';

  static const osm = MapStyle(
    url: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    darkUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
    attribution: '© OpenStreetMap contributors',
  );

  /// The server's choice, or OpenStreetMap when it names nothing usable.
  factory MapStyle.fromJson(Object? json) {
    bool usable(Object? u) =>
        u is String &&
        u.startsWith('https://') &&
        u.contains('{z}') &&
        u.contains('{x}') &&
        u.contains('{y}');
    if (json is! Map || !usable(json['url'])) return osm;
    final url = json['url'] as String;
    final credit = json['attribution'];
    // only ever Google's own address: the app sends the map's bounds there
    String google(Object? u) =>
        u is String && u.startsWith('https://tile.googleapis.com/') ? u : '';
    final isGoogle = json['provider'] == 'google';
    final viewport = isGoogle ? google(json['viewport']) : '';
    return MapStyle(
      url: url,
      darkUrl: usable(json['url_dark']) ? json['url_dark'] as String : url,
      attribution: credit is String && credit.trim().isNotEmpty
          ? credit.trim()
          : osm.attribution,
      styled: json['styled'] == true,
      styledDark: json['styled_dark'] == true,
      provider: isGoogle ? 'google' : '',
      viewport: viewport,
      viewportDark: isGoogle
          ? (google(json['viewport_dark']).isNotEmpty
                ? google(json['viewport_dark'])
                : viewport)
          : '',
    );
  }

  Map<String, Object> toJson() => {
    'url': url,
    'url_dark': darkUrl,
    'attribution': attribution,
    'styled': styled,
    'styled_dark': styledDark,
    if (provider.isNotEmpty) 'provider': provider,
    if (viewport.isNotEmpty) 'viewport': viewport,
    if (viewportDark.isNotEmpty) 'viewport_dark': viewportDark,
  };

  @override
  bool operator ==(Object other) =>
      other is MapStyle &&
      other.url == url &&
      other.darkUrl == darkUrl &&
      other.attribution == attribution &&
      other.styled == styled &&
      other.styledDark == styledDark &&
      other.provider == provider &&
      other.viewport == viewport &&
      other.viewportDark == viewportDark;

  @override
  int get hashCode => Object.hash(
    url,
    darkUrl,
    attribution,
    styled,
    styledDark,
    provider,
    viewport,
    viewportDark,
  );
}

/// The tiles every map in the app draws: the last ones the server named, from launch.
final mapStyle = ValueNotifier<MapStyle>(MapStyle.osm);
