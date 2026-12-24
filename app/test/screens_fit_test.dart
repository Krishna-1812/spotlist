// Every screen, on a small and a normal phone, at normal, large and the largest text, by day and night: nothing may
// spill out of its box. The data is a recording of a demo account, with a few awkwardly long names put in.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotlist/api.dart';
import 'package:spotlist/haptics.dart';
import 'package:spotlist/map_tiles.dart';
import 'package:spotlist/models.dart';
import 'package:spotlist/offline.dart';
import 'package:spotlist/plan.dart';
import 'package:spotlist/screens/account.dart';
import 'package:spotlist/screens/add_link.dart';
import 'package:spotlist/screens/ask.dart';
import 'package:spotlist/screens/auth.dart';
import 'package:spotlist/screens/collections.dart';
import 'package:spotlist/screens/friends.dart';
import 'package:spotlist/screens/home.dart';
import 'package:spotlist/screens/import.dart';
import 'package:spotlist/screens/onboarding.dart';
import 'package:spotlist/screens/own_place.dart';
import 'package:spotlist/screens/pick.dart';
import 'package:spotlist/screens/place_sheet.dart';
import 'package:spotlist/screens/plan.dart';
import 'package:spotlist/screens/rate.dart';
import 'package:spotlist/screens/safety.dart';
import 'package:spotlist/screens/search.dart';
import 'package:spotlist/screens/settings.dart';
import 'package:spotlist/screens/vote.dart';
import 'package:spotlist/state.dart';
import 'package:spotlist/theme.dart';
import 'package:spotlist/toaster.dart';

final _demo =
    jsonDecode(File('test/fixtures/demo.json').readAsStringSync())
        as Map<String, dynamic>;

/// The place that is Google's: its rating, hours and phone arrive when its page opens.
const _googleId = 16;
const _days = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
final _live = {
  'rating': 4.6,
  'rating_count': 12874,
  'website': 'https://www.the-extraordinarily-well-hidden-roasters.example',
  'phone': '+91 80 1234 5678',
  // shut all day but for half an hour at night, so the longest wording shows
  'opening_hours': [
    for (final d in _days) '$d: 1:00 – 1:30 AM, 2:15 – 2:45 AM',
  ],
};
const _googleTiles = MapTiles(
  url: 'https://tile.googleapis.com/v1/2dtiles/{z}/{x}/{y}?session=a&key=k',
  darkUrl: 'https://tile.googleapis.com/v1/2dtiles/{z}/{x}/{y}?session=b&key=k',
  credit: 'Map data ©2026 Google, TMap Mobility, Imagery ©2026 TerraMetrics',
  light: true,
  dark: true,
  isGoogle: true,
);

/// A screen that opens something over itself.
class _Opens extends StatefulWidget {
  final FutureOr<void> Function(BuildContext) open;
  const _Opens(this.open);
  @override
  State<_Opens> createState() => _OpensState();
}

class _OpensState extends State<_Opens> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.open(context));
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}

void main() {
  setUp(() => Haptics.enabled = false);

  final places = (_demo['/api/places'] as List).cast<Map<String, dynamic>>();
  int place(bool Function(Map<String, dynamic>) f) =>
      places.firstWhere(f, orElse: () => places.first)['id'] as int;

  // one of the friends' places is already mine
  final group = (_demo['/api/feed'] as List).first as Map<String, dynamic>;
  ((group['places'] as List).first as Map)['also_mine'] = true;
  group['yours_too'] = 1;
  (_demo['/api/places/$_googleId'] as Map)['provider'] = 'google';
  _demo['/api/places/$_googleId/live'] = _live;

  // a list someone else made and shared
  _demo['/api/collections/99'] = {
    ..._demo['/api/collections/2'] as Map<String, dynamic>,
    'id': 99,
    'role': 'editor',
    'members': [
      {
        'id': 7,
        'display_name': 'Bartholomew Featherstonehaugh',
        'username': 'bart',
        'role': 'owner',
      },
      {
        'id': 2,
        'display_name': 'Maximiliana',
        'username': 'demo_main',
        'role': 'editor',
      },
    ],
  };
  // the same list as a trip: starting the day after tomorrow, and one without dates and with days still free
  final soon = DateTime.now().add(const Duration(days: 2));
  final trip = {
    'days': 3,
    'start': soon.toIso8601String().substring(0, 10),
    'rev': 4,
  };
  Map<String, dynamic> planned(int id, Object plan, List<int?> days) {
    final list = _demo['/api/collections/2'] as Map<String, dynamic>;
    final items = (list['items'] as List).cast<Map<String, dynamic>>();
    return {
      ...list,
      'id': id,
      'plan': plan,
      'items': [
        for (final (i, p) in items.indexed)
          {
            ...p,
            if (days[i] != null) ...{'day': days[i], 'pos': i},
          },
      ],
    };
  }

  _demo['/api/collections/97'] = planned(97, trip, [1, 1, 1, 1, 2, null]);
  _demo['/api/collections/96'] = planned(96, {
    'days': 12,
    'start': null,
    'rev': 1,
  }, List.filled(6, null));
  _demo['/api/collections'] = [
    for (final l in (_demo['/api/collections'] as List).cast<Map>())
      l['id'] == 2 ? {...l, 'plan': trip} : l,
  ];
  _demo['/api/places/at'] = {
    'name': 'Sri Venkateshwara Coffee House',
    'address': '14th Cross Road, Koramangala 8th Block, Bengaluru, 560095',
    'city': 'Bengaluru',
  };
  _demo['/api/blocks'] = [
    {'id': 7, 'display_name': 'Bartholomew Featherstonehaugh', 'username': 'b'},
    {'id': 8, 'display_name': 'Zo', 'username': ''},
  ];
  const long = PersonRef(7, 'Bartholomew Featherstonehaugh');

  final screens = <String, Widget Function()>{
    'home': () => const HomeScreen(),
    'a list': () => const CollectionScreen(id: 2),
    'an auto list': () => const CollectionScreen(id: 12),
    'a vote': () => const VoteScreen(pollId: 1),
    'a finished vote': () => const VoteScreen(pollId: 2),
    'a friend': () => const FriendScreen(friendId: 3),
    'settings': () => const SettingsScreen(),
    'search': () => const SearchScreen(),
    'search with words': () => const SearchScreen(initial: 'goa'),
    'ask': () => const AskScreen(),
    'add a link': () => const AddLinkScreen(),
    'import': () => const ImportScreen(),
    'an import running': () => const ImportProgressScreen(id: 1),
    'an import done': () => const ImportProgressScreen(id: 2),
    'ranking': () => const RankingScreen(),
    'welcome': () => const OnboardingScreen(),
    'a place': () =>
        _Opens((c) => showPlaceSheet(c, place((p) => p['liked'] == true))),
    'a place been to': () =>
        _Opens((c) => showPlaceSheet(c, place((p) => p['visited'] == true))),
    'an unsure place': () =>
        _Opens((c) => showPlaceSheet(c, place((p) => p['unsure'] == true))),
    'a Google place': () => _Opens((c) {
      final s = c.read<AppState>();
      final p = s.places.firstWhere((p) => p.id == _googleId);
      s.here = (p.lat!, p.lng!);
      showPlaceSheet(c, _googleId);
    }),
    'rating': () => _Opens((c) {
      final s = c.read<AppState>();
      showRateSheet(c, s.places.firstWhere((p) => p.visited));
    }),
    'add friends': () => _Opens((c) => showAddFriends(c)),
    'what friends see': () => _Opens((c) => showShareSettings(c)),
    'add to a list': () => _Opens((c) => showAddToListSheet(c, [1])),
    'new list': () => _Opens((c) => showNewListDialog(c)),
    'join a list': () => _Opens((c) => showJoinDialog(c)),
    'password': () => _Opens((c) => showPasswordSheet(c)),
    'keep it safe': () => _Opens((c) => showSecureSheet(c)),
    'a shared list': () => const CollectionScreen(id: 99),
    'a plan': () => const PlanScreen(id: 97),
    'an open plan': () => const PlanScreen(id: 96),
    'planning a trip': () => _Opens((c) => showTripSetup(c, places: 17)),
    'changing the dates': () => _Opens(
      (c) => showTripSetup(
        c,
        places: 3,
        now: TripPlan(days: 5, start: DateTime(2027, 9, 22)),
      ),
    ),
    'a pick': () => _Opens(
      (c) => showPick(
        c,
        c.read<AppState>().places,
        from: (12.9763, 77.5929),
        onOpen: (_) {},
        dice: Random(3),
      ),
    ),
    'an own place': () => _Opens(
      (c) => showOwnPlace(c, const LatLng(12.9, 77.6), name: 'Nani\'s house'),
    ),
    'putting a pin': () =>
        const PinPickerScreen(near: LatLng(12.9, 77.6), name: 'x'),
    'taking places along': () => _Opens((c) => showExport(c)),
    'a long route': () => _Opens((c) {
      final all = c.read<AppState>().places.where((p) => p.hasLocation);
      showModalBottomSheet(
        context: c,
        isScrollControlled: true,
        builder: (_) =>
            RouteSheet(parts: routeParts(all.take(25).toList()), apple: true),
      );
    }),
    'ground rules': () => const TermsGate(),
    'on hold': () => const SuspendedScreen(),
    'blocked people': () => const BlockedScreen(),
    'reporting a person': () => _Opens(
      (c) => showReport(
        c,
        Reported.person,
        7,
        what: long.displayName,
        person: long,
      ),
    ),
    'reporting an answer': () =>
        _Opens((c) => showReport(c, Reported.answer, 1, what: 'this answer')),
    'blocking': () => _Opens((c) => blockPerson(c, long)),
  };

  // Android ignores "portrait only" on tablets, unfolded phones and Chromebooks, so those can be any shape.
  const phones = {
    'small phone': Size(320, 568),
    'phone': Size(393, 852),
    'phone on its side': Size(852, 393),
    'tablet': Size(800, 1280),
    'tablet on its side': Size(1280, 800),
  };

  // SHOTS=<folder>: also keeps a picture of every screen as it opens, to look at.
  final shots = Platform.environment['SHOTS'];

  for (final entry in screens.entries) {
    for (final phone in phones.entries) {
      for (final size
          in phone.value.shortestSide > 700 || phone.value.width > 800
              ? [1.0]
              : [1.0, 1.35, 2.0]) {
        testWidgets('${entry.key}, ${phone.key}, text x$size', (t) async {
          t.view.physicalSize = phone.value * 3;
          t.view.devicePixelRatio = 3;
          t.view.padding = const FakeViewPadding(top: 132, bottom: 72);
          addTearDown(t.view.reset);
          SharedPreferences.setMockInitialValues({'album': true});
          final s = AppState();
          final client = MockClient((r) async {
            final answer = _demo[r.url.path];
            return answer == null
                ? http.Response('[]', 200)
                : http.Response.bytes(utf8.encode(jsonEncode(answer)), 200);
          });
          await s.startWith(
            Api(
              'http://test',
              token: 't',
              offline: OfflineCopy.inMemory(),
              client: client,
            ),
            await SharedPreferences.getInstance(),
          );
          await t.runAsync(s.refreshAll);
          expect(s.places, hasLength(36));

          final spills = <String>[];
          final words = <String>{};
          // a word too wide for its box gets chopped in the middle ("Directi-ons")
          void readWords() {
            for (final e in find.byType(RichText).evaluate()) {
              final r = e.renderObject;
              if (r is! RenderParagraph || !r.hasSize || !r.attached) continue;
              final text = r.text.toPlainText();
              words.add(text);
              if (r.maxLines == 1 || !r.softWrap || text.length < 3) continue;
              if (r.getMinIntrinsicWidth(double.infinity) >
                  r.constraints.maxWidth + 0.5) {
                final px = r.text.style?.fontSize ?? 0;
                spills.add(
                  'a word is cut in two in "$text" ($px, room ${r.constraints.maxWidth.round()})',
                );
              }
            }
          }

          final before = FlutterError.onError;
          FlutterError.onError = (d) {
            final line = d.exceptionAsString().split('\n').first;
            if (line.contains('overflowed')) {
              final where = RegExp(
                r'[a-z_]+\.dart:\d+',
              ).firstMatch(d.toString())?.group(0);
              spills.add('$line at $where');
            } else {
              before?.call(d);
            }
          };

          final google = entry.key == 'a Google place';
          mapTiles.value = google ? _googleTiles : null;
          addTearDown(() => mapTiles.value = null);

          final night = size == 1.35;
          final picture = GlobalKey();
          await t.pumpWidget(
            ChangeNotifierProvider.value(
              value: s,
              child: RepaintBoundary(
                key: picture,
                child: MaterialApp(
                  theme: buildTheme(night ? Brightness.dark : Brightness.light),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      textScaler: ReaderScaler.of(TextScaler.linear(size)),
                      disableAnimations: true,
                    ),
                    child: ToastHost(key: Toasts.host, child: child!),
                  ),
                  home: entry.value(),
                ),
              ),
            ),
          );
          for (var i = 0; i < 8; i++) {
            await t.pump(const Duration(milliseconds: 250));
          }
          if (shots != null) {
            final box =
                picture.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            await t.runAsync(() async {
              final image = await box.toImage();
              final png = await image.toByteData(format: ImageByteFormat.png);
              File(
                '$shots/${entry.key}, ${phone.key}, $size.png',
              ).writeAsBytesSync(png!.buffer.asUint8List());
            });
          }
          readWords();
          // everything further down too
          final lists = find.byWidgetPredicate(
            (w) => w is Scrollable && w.axis == Axis.vertical,
          );
          for (var i = 0; i < 6 && lists.evaluate().isNotEmpty; i++) {
            await t.drag(
              lists.last,
              const Offset(0, -380),
              warnIfMissed: false,
            );
            await t.pump(const Duration(milliseconds: 300));
            await t.pump(const Duration(milliseconds: 300));
            readWords();
          }
          if (entry.key == 'home') {
            for (final tab in ['Places', 'Lists', 'Friends', 'Saves']) {
              await t.tap(find.text(tab).last, warnIfMissed: false);
              await t.pump(const Duration(milliseconds: 400));
              await t.pump(const Duration(milliseconds: 400));
              // the one before was left scrolled down; this one still starts with its heading
              expect(
                t.state<ScrollableState>(lists.first).position.pixels,
                0,
                reason: '$tab opened part-way down',
              );
              for (var i = 0; i < 4; i++) {
                await t.drag(
                  lists.first,
                  const Offset(0, -300),
                  warnIfMissed: false,
                );
                await t.pump(const Duration(milliseconds: 400));
                readWords();
              }
            }
          }
          if (entry.key == 'home') {
            // Android's back: from Lists to Saves, and only then out of the app
            var left = 0;
            t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              SystemChannels.platform,
              (call) async {
                if (call.method == 'SystemNavigator.pop') left++;
                return null;
              },
            );
            addTearDown(
              () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
                SystemChannels.platform,
                null,
              ),
            );
            await t.tap(find.text('Lists').last, warnIfMissed: false);
            await t.pump(const Duration(milliseconds: 800));
            expect(find.text('Your lists'), findsOneWidget);
            await t.binding.handlePopRoute();
            for (var i = 0; i < 4; i++) {
              await t.pump(const Duration(milliseconds: 300));
            }
            expect(find.text('Your lists'), findsNothing);
            expect(left, 0);
            await t.binding.handlePopRoute();
            expect(left, 1);
          }
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 20));
          FlutterError.onError = before;
          if (Platform.environment['SHOW_WORDS'] == '1') {
            // ignore: avoid_print
            print('WORDS ${entry.key}/${phone.key}/$size ${words.length}');
          }
          expect(words.length, greaterThan(3), reason: 'nothing was drawn');
          if (google) {
            expect(words, contains(startsWith('4.6')));
            expect(words, contains(matches(r'^(Closed|Open)')));
            expect(words, contains('+91 80 1234 5678'));
          }
          expect(spills.toSet(), isEmpty);
        });
      }
    }
  }
}
