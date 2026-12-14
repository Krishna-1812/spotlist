import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'add_link.dart';
import 'ask.dart';
import 'collections.dart';
import 'friends.dart';
import 'import.dart';
import 'place_sheet.dart';
import 'search.dart';
import 'settings.dart';
import 'vote.dart';
import 'auth.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final map = MapController();
  final sheet = DraggableScrollableController();
  double _extent = 0.38; // sheet height as a share of the screen
  int tab = 0; // 0 saves, 1 places, 2 lists
  int? selectedId;
  LatLng? me;
  bool _fitted = false;
  bool _mapReady = false;
  List<Place>?
  _pendingFit; // a fit asked for before the map could move; applied in onMapReady
  String? cityFilter;
  String? typeFilter;
  Set<int> _fresh = {}; // just-saved places: their pins ripple
  Timer? _freshTimer;
  double _lastExtent =
      0.38; // for the detent clicks as the sheet passes its snap heights
  int _nearbySeen = 0;
  static const _snaps = [0.15, 0.38, 0.92];

  @override
  void dispose() {
    _freshTimer?.cancel();
    super.dispose();
  }

  /// A click each time the sheet passes or settles on one of its heights, like a physical detent.
  void _detent(double extent) {
    for (final s in _snaps) {
      final before = _lastExtent - s, after = extent - s;
      if (before.abs() > 0.0005 && before * after <= 0) {
        Haptics.tick();
        break;
      }
    }
    _lastExtent = extent;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _locate(quiet: true));
  }

  Future<void> _locate({bool quiet = false}) async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied && !quiet)
        perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (!quiet && mounted) {
          Haptics.warning();
          toast(context, 'Location is off for Spotlist');
        }
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 10),
        ),
      );
      if (!mounted) return;
      setState(() => me = LatLng(pos.latitude, pos.longitude));
      if (!quiet) {
        Haptics.pop();
        _moveAbove(me!, 14, _extent);
      }
      context.read<AppState>().checkNearby(pos.latitude, pos.longitude);
    } catch (_) {
      if (!quiet && mounted) {
        Haptics.warning();
        toast(context, "Couldn't get your location");
      }
    }
  }

  void _fitTo(List<Place> ps) {
    if (!_mapReady) {
      // Moving the camera before the map is ready leaves the first tiles unloaded (a grey grid until touched).
      _pendingFit = ps;
      return;
    }
    final pts = ps
        .where((p) => p.hasLocation)
        .map((p) => LatLng(p.lat!, p.lng!))
        .toList();
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      _moveAbove(pts.first, 14, _extent);
    } else {
      map.fitCamera(
        CameraFit.coordinates(
          coordinates: pts,
          padding: const EdgeInsets.fromLTRB(56, 150, 56, 380),
          maxZoom: 15,
        ),
      );
    }
    _nudge();
  }

  /// On a cold start the tile layer doesn't load what a camera jump lands on (a grey grid until touched).
  /// A hair of camera movement on the next frame makes it load, the same as a touch would.
  void _nudge() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final c = map.camera;
      map.move(c.center, c.zoom + 0.0001);
    });
  }

  /// Centre [p] in the part of the map a bottom sheet covering [sheetShare] of the screen leaves visible.
  void _moveAbove(LatLng p, double zoom, double sheetShare) {
    final h = MediaQuery.of(context).size.height;
    map.move(p, zoom, offset: Offset(0, -h * sheetShare / 2));
  }

  void _select(Place p) {
    setState(() => selectedId = p.id);
    if (p.hasLocation)
      _moveAbove(
        LatLng(p.lat!, p.lng!),
        15,
        0.7,
      ); // the place sheet opens to 70%
    showPlaceSheet(context, p.id).then((_) {
      if (mounted) setState(() => selectedId = null);
    });
  }

  Future<void> _openAddLink() async {
    final r = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AddLinkScreen()),
    );
    if (r is LinkSource && r.places.isNotEmpty && mounted) {
      final app = context.read<AppState>();
      await app.refreshPlaces();
      app.showOnMap(r.places);
    }
  }

  /// Where new-place search should look first: your location, else the area the map shows
  /// (once zoomed in past country level).
  LatLng? _searchNear() {
    if (me != null) return me;
    final cam = map.camera;
    return cam.zoom >= 8 ? cam.center : null;
  }

  void _setTab(int i) {
    if (i == tab) return;
    Haptics.select();
    setState(() => tab = i);
    if (i == 3) context.read<AppState>().refreshFriends().catchError((_) {});
    if (i == 2) context.read<AppState>().refreshPolls().catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    var shown = cityFilter == null
        ? s.visiblePlaces
        : s.visiblePlaces.where((p) => p.city == cityFilter).toList();
    if (typeFilter != null)
      shown = shown.where((p) => p.type == typeFilter).toList();

    if (s.focusRequest != null) {
      final ps = s.focusRequest!;
      s.focusRequest = null;
      _fitted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          tab = 0;
          typeFilter = null;
          cityFilter = null;
          _fresh = {for (final p in ps) p.id};
        });
        _fitTo(ps);
        Haptics.drops(ps.where((p) => p.hasLocation).length);
        _freshTimer?.cancel();
        _freshTimer = Timer(const Duration(seconds: 6), () {
          if (mounted) setState(() => _fresh = {});
        });
      });
    } else if (!_fitted && s.places.isNotEmpty) {
      _fitted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _fitTo(s.places));
    }

    // A gentle double knock when saves turn out to be nearby (once per new batch).
    if (s.nearbyNow.length != _nearbySeen) {
      final grew = s.nearbyNow.length > _nearbySeen;
      _nearbySeen = s.nearbyNow.length;
      if (grew)
        WidgetsBinding.instance.addPostFrameCallback((_) => Haptics.knock());
    }

    final pins = shown.where((p) => p.hasLocation).toList()
      // the selected pin draws last, on top of its neighbours
      ..sort(
        (a, b) => (a.id == selectedId ? 1 : 0) - (b.id == selectedId ? 1 : 0),
      );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: Theme.of(context).brightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Scaffold(
        body: LayoutBuilder(
          builder: (context, box) => Stack(
            children: [
              FlutterMap(
                mapController: map,
                options: MapOptions(
                  initialCenter: const LatLng(20.59, 78.96),
                  initialZoom: 4,
                  onMapReady: () {
                    _mapReady = true;
                    final p = _pendingFit;
                    _pendingFit = null;
                    if (p != null) _fitTo(p);
                    _nudge(); // also covers a new user with no saves, whose map never jumps
                  },
                  interactionOptions: const InteractionOptions(
                    flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                  ),
                  onTap: (_, _) {
                    if (selectedId != null) Haptics.select();
                    setState(() => selectedId = null);
                  },
                  onLongPress: (_, _) => Haptics.thud(),
                ),
                children: [
                  spotTiles(context),
                  MarkerLayer(
                    markers: [
                      if (me != null)
                        Marker(
                          point: me!,
                          width: 52,
                          height: 52,
                          child: const MeDot(),
                        ),
                      for (final (i, p) in pins.indexed)
                        Marker(
                          key: ValueKey('pin-${p.id}'),
                          point: LatLng(p.lat!, p.lng!),
                          width: SpotPin.width,
                          height: SpotPin.height,
                          alignment: Alignment.topCenter,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                Haptics.pop();
                                _select(p);
                              },
                              child: SpotPin(
                                place: p,
                                selected: p.id == selectedId,
                                index: i,
                                fresh: _fresh.contains(p.id),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              // a flat strip behind the status bar only, so the clock reads on any map
              IgnorePointer(
                child: Container(
                  height: MediaQuery.of(context).padding.top,
                  color: Theme.of(
                    context,
                  ).scaffoldBackgroundColor.withValues(alpha: 0.9),
                ),
              ),
              _topBar(s),
              // map buttons ride just above the sheet, and hide when it is pulled up high
              AnimatedPositioned(
                duration: const Duration(milliseconds: 60),
                left: 16,
                right: 16,
                bottom: box.maxHeight * _extent + 14,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 180),
                  opacity: _extent < 0.6 ? 1 : 0,
                  child: IgnorePointer(
                    ignoring: _extent >= 0.6,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Flexible(
                          child: Glass(
                            radius: BorderRadius.circular(10),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            shadow: false,
                            opacity: 0.6,
                            child: Text(
                              mapAttribution,
                              style: TextStyle(
                                fontSize: 9.5,
                                color: Theme.of(context).hintColor,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Pressable(
                              onTap: _locate,
                              child: Glass(
                                radius: BorderRadius.circular(30),
                                child: SizedBox(
                                  width: 50,
                                  height: 50,
                                  child: Icon(
                                    Icons.near_me_rounded,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurface,
                                    size: 22,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            MainButton(
                              label: 'Save a link',
                              icon: Icons.add_rounded,
                              expand: false,
                              height: 54,
                              onTap: _openAddLink,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              NotificationListener<DraggableScrollableNotification>(
                onNotification: (n) {
                  _detent(n.extent);
                  if ((n.extent - _extent).abs() > 0.005)
                    setState(() => _extent = n.extent);
                  return false;
                },
                child: DraggableScrollableSheet(
                  controller: sheet,
                  initialChildSize: 0.38,
                  minChildSize: 0.15,
                  maxChildSize: 0.92,
                  snap: true,
                  snapSizes: const [0.15, 0.38, 0.92],
                  builder: (ctx, scroll) => Glass(
                    radius: const BorderRadius.vertical(
                      top: Radius.circular(32),
                    ),
                    opacity: 0.97,
                    blur: 28,
                    child: _sheetBody(s, scroll, shown),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openAsk() {
    Haptics.tap();
    final near = _searchNear();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AskScreen(lat: near?.latitude, lng: near?.longitude),
      ),
    );
  }

  Widget _topBar(AppState s) {
    final theme = Theme.of(context);
    final name = s.me?.displayName ?? '';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Pressable(
                    scale: 0.98,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SearchScreen(
                          lat: _searchNear()?.latitude,
                          lng: _searchNear()?.longitude,
                        ),
                      ),
                    ),
                    child: Glass(
                      radius: BorderRadius.circular(28),
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: const BoxDecoration(
                              color: brand,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.search_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Search your spots',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: theme.hintColor,
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _AskChip(onTap: _openAsk),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                // The key is for the device tests (integration_test/).
                Pressable(
                  key: const ValueKey('open-settings'),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  ),
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.colorScheme.surface,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.12),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: nameColor(name),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        name.isNotEmpty ? name[0].toUpperCase() : '?',
                        style: display(
                          20,
                          color: Colors.white,
                          weight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: Column(
                children: [
                  if (s.pending.isNotEmpty)
                    _Banner(
                      leading: const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: brand,
                        ),
                      ),
                      text:
                          'Finding places in ${s.pending.length} ${s.pending.length == 1 ? 'link' : 'links'}…',
                    ),
                  if (s.activeImport case final job?)
                    _Banner(
                      leading: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          value: job.progress == 0 ? null : job.progress,
                          color: brand,
                        ),
                      ),
                      text: job.read == 0
                          ? 'Bringing in your saves…'
                          : 'Bringing in your saves · ${job.read} of ${job.inRun}${job.places > 0 ? ' · ${job.places} pinned' : ''}',
                      onTap: () => openImportProgress(context, job.id),
                    ),
                  if (s.nearbyNow.isNotEmpty)
                    _Banner(
                      leading: const Text('📍', style: TextStyle(fontSize: 17)),
                      text:
                          '${s.nearbyNow.length} of your saves ${s.nearbyNow.length == 1 ? 'is' : 'are'} nearby',
                      onTap: () => _fitTo(s.nearbyNow),
                    ),
                  if (s.loadError != null)
                    _Banner(
                      leading: const Icon(
                        Icons.wifi_off_rounded,
                        size: 18,
                        color: brandDeep,
                      ),
                      text: s.loadError!,
                      onTap: s.refreshAll,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sheetBody(AppState s, ScrollController scroll, List<Place> shown) {
    final cities = s.countries.fold<int>(0, (a, c) => a + c.cities.length);
    return CustomScrollView(
      controller: scroll,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 12),
                  width: 42,
                  height: 5,
                  decoration: BoxDecoration(
                    color: Theme.of(context).hintColor.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 260),
                            transitionBuilder: (w, a) => FadeTransition(
                              opacity: a,
                              child: SlideTransition(
                                position: Tween(
                                  begin: const Offset(0, 0.25),
                                  end: Offset.zero,
                                ).animate(a),
                                child: w,
                              ),
                            ),
                            child: Text(
                              _title(),
                              key: ValueKey(_title()),
                              style: display(27),
                            ),
                          ),
                          const SizedBox(height: 3),
                          if (tab == 3)
                            Text(
                              [
                                s.friendsInfo.friends.isEmpty
                                    ? 'Swap maps with the people you go out with'
                                    : '${s.friendsInfo.friends.length} ${s.friendsInfo.friends.length == 1 ? 'friend' : 'friends'}',
                                if (s.friendRequests > 0)
                                  '${s.friendRequests} ${s.friendRequests == 1 ? 'request' : 'requests'}',
                              ].join(' · '),
                              style: TextStyle(
                                color: Theme.of(context).hintColor,
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                              ),
                            )
                          else if (s.places.isEmpty)
                            Text(
                              'Your map is waiting',
                              style: TextStyle(
                                color: Theme.of(context).hintColor,
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                              ),
                            )
                          else
                            _Stats(
                              spots: s.places.length,
                              cities: cities,
                              countries: s.countries.length,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _Segmented(
                  labels: const ['Saves', 'Places', 'Lists', 'Friends'],
                  icons: const [
                    Icons.bookmark_rounded,
                    Icons.public_rounded,
                    Icons.collections_bookmark_rounded,
                    Icons.people_alt_rounded,
                  ],
                  badges: [0, 0, 0, s.friendRequests],
                  index: tab,
                  onChanged: _setTab,
                ),
              ),
              const SizedBox(height: 6),
            ],
          ),
        ),
        ...switch (tab) {
          0 => _savesTab(s, shown),
          1 => _placesTab(s),
          2 => _listsTab(s),
          _ => friendsTab(context, s),
        },
        const SliverToBoxAdapter(child: SizedBox(height: 110)),
      ],
    );
  }

  String _title() {
    final h = DateTime.now().hour;
    return switch (tab) {
      1 => 'Your world',
      2 => 'Your lists',
      3 => 'Your friends',
      _ =>
        h < 5
            ? 'Late-night spots'
            : h < 12
            ? 'Good morning'
            : h < 17
            ? 'Good afternoon'
            : 'Good evening',
    };
  }

  List<Widget> _savesTab(AppState s, List<Place> shown) {
    final types = <String>{for (final p in s.visiblePlaces) p.type}.toList()
      ..sort();
    return [
      if (s.showPasswordNudge)
        const SliverToBoxAdapter(child: _PasswordNudge()),
      SliverToBoxAdapter(
        child: SizedBox(
          height: 54,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            children: [
              if (cityFilter != null)
                _FilterChip(
                  label: cityFilter!,
                  icon: Icons.location_city_rounded,
                  selected: true,
                  color: brand,
                  onTap: () => setState(() => cityFilter = null),
                  trailingClose: true,
                ),
              for (final f in SaveFilter.values)
                _FilterChip(
                  label: switch (f) {
                    SaveFilter.all => 'All',
                    SaveFilter.liked => 'Liked',
                    SaveFilter.visited => 'Been',
                  },
                  icon: switch (f) {
                    SaveFilter.all => Icons.place_rounded,
                    SaveFilter.liked => Icons.favorite_rounded,
                    SaveFilter.visited => Icons.check_circle_rounded,
                  },
                  color: switch (f) {
                    SaveFilter.all => ink,
                    SaveFilter.liked => rose,
                    SaveFilter.visited => leaf,
                  },
                  selected: s.filter == f,
                  onTap: () => s.setFilter(f),
                ),
              if (types.length > 1) ...[
                Center(
                  child: Container(
                    width: 1.5,
                    height: 22,
                    margin: const EdgeInsets.only(right: 8),
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                for (final t in types)
                  _FilterChip(
                    label: placeTypes[t] ?? 'Place',
                    emoji: placeEmoji[t],
                    color: typeColor(t),
                    selected: typeFilter == t,
                    onTap: () =>
                        setState(() => typeFilter = typeFilter == t ? null : t),
                  ),
              ],
            ],
          ),
        ),
      ),
      if (s.places.isEmpty)
        SliverToBoxAdapter(
          child: EmptyState(
            emoji: '🧭',
            title: 'Start your map',
            body:
                'Share a reel, a TikTok or a Google Maps link to Spotlist, or paste one here. We pin the places for you.',
            action: Column(
              children: [
                MainButton(
                  label: 'Save your first link',
                  icon: Icons.add_rounded,
                  expand: false,
                  onTap: _openAddLink,
                ),
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const ImportScreen()),
                  ),
                  icon: const Icon(Icons.download_rounded),
                  label: const Text('Bring in your old saves'),
                ),
              ],
            ),
          ),
        )
      else if (shown.isEmpty)
        const SliverToBoxAdapter(
          child: EmptyState(
            emoji: '🫥',
            title: 'Nothing here yet',
            body: 'No saves match these filters.',
          ),
        )
      else
        SliverList.builder(
          itemCount: shown.length,
          itemBuilder: (_, i) => FadeSlideIn(
            key: ValueKey('save-${shown[i].id}'),
            index: i < 8 ? i : 0,
            child: PlaceTile(place: shown[i], onTap: () => _select(shown[i])),
          ),
        ),
    ];
  }

  List<Widget> _placesTab(AppState s) => [
    if (s.countries.isEmpty)
      const SliverToBoxAdapter(
        child: EmptyState(
          emoji: '🌍',
          title: 'Your world, sorted',
          body: 'Saved places are grouped here by country and city.',
        ),
      ),
    SliverList.list(
      children: [
        for (final (i, c) in s.countries.indexed)
          FadeSlideIn(
            index: i,
            child: _CountryCard(
              country: c,
              onCity: (city) => _openCity(s, city),
            ),
          ),
      ],
    ),
  ];

  void _openCity(AppState s, String city) {
    setState(() {
      cityFilter = city;
      typeFilter = null;
      tab = 0;
    });
    _fitTo(s.places.where((p) => p.city == city).toList());
    sheet.animateTo(
      0.38,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  List<Widget> _listsTab(AppState s) => [
    SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
        child: Row(
          children: [
            Expanded(
              child: MainButton(
                label: 'New list',
                icon: Icons.add_rounded,
                height: 50,
                onTap: () async {
                  final c = await showNewListDialog(context);
                  if (c != null && mounted) {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => CollectionScreen(id: c.id),
                      ),
                    );
                  }
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SoftButton(
                label: 'Join a list',
                icon: Icons.group_add_rounded,
                height: 50,
                onTap: () => showJoinDialog(context),
              ),
            ),
          ],
        ),
      ),
    ),
    if (s.places.length >= 2)
      SliverToBoxAdapter(child: VotesStrip(polls: s.polls)),
    if (s.collections.isEmpty)
      const SliverToBoxAdapter(
        child: EmptyState(
          emoji: '📒',
          title: 'Make your first list',
          body:
              'Group saves into trips, cravings or date ideas, and plan them with friends.',
        ),
      ),
    SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverGrid.count(
        crossAxisCount: 2,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 0.92,
        children: [
          for (final (i, c) in s.collections.indexed)
            FadeSlideIn(
              index: i,
              child: CollectionCard(
                c: c,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => CollectionScreen(id: c.id)),
                ).then((_) => s.refreshCollections()),
              ),
            ),
        ],
      ),
    ),
  ];
}

/// "12 spots · 3 cities · 2 countries", each number counting up to its value and rolling when it changes.
class _Stats extends StatelessWidget {
  final int spots, cities, countries;
  const _Stats({
    required this.spots,
    required this.cities,
    required this.countries,
  });

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      color: Theme.of(context).hintColor,
      fontWeight: FontWeight.w600,
      fontSize: 13.5,
    );
    final dot = Text(' · ', style: style);
    return Row(
      children: [
        CountUp(
          value: spots,
          style: style,
          text: (n) => '$n ${n == 1 ? 'spot' : 'spots'}',
        ),
        if (cities > 0) ...[
          dot,
          CountUp(
            value: cities,
            style: style,
            text: (n) => '$n ${n == 1 ? 'city' : 'cities'}',
          ),
        ],
        if (countries > 1) ...[
          dot,
          CountUp(value: countries, style: style, text: (n) => '$n countries'),
        ],
      ],
    );
  }
}

/// Three tabs on a track, with a flat mint pill that slides to the chosen one.
class _Segmented extends StatelessWidget {
  final List<String> labels;
  final List<IconData> icons;
  final List<int> badges;
  final int index;
  final ValueChanged<int> onChanged;
  const _Segmented({
    required this.labels,
    required this.icons,
    this.badges = const [],
    required this.index,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final n = labels.length;
    return Container(
      height: 46,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(23),
      ),
      child: Stack(
        children: [
          AnimatedAlign(
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutBack,
            alignment: Alignment(-1 + 2 * index / (n - 1), 0),
            child: FractionallySizedBox(
              widthFactor: 1 / n,
              heightFactor: 1,
              child: Container(
                decoration: BoxDecoration(
                  color: brand,
                  borderRadius: BorderRadius.circular(19),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.14),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Row(
            children: [
              for (var i = 0; i < n; i++)
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onChanged(i),
                    child: Center(
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 200),
                        style: TextStyle(
                          fontFamily: theme.textTheme.bodyMedium?.fontFamily,
                          fontWeight: FontWeight.w800,
                          fontSize: n > 3 ? 13 : 14,
                          color: i == index
                              ? Colors.white
                              : theme.colorScheme.onSurface.withValues(
                                  alpha: 0.7,
                                ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Badge(
                              isLabelVisible:
                                  i < badges.length && badges[i] > 0,
                              smallSize: 8,
                              offset: const Offset(3, -3),
                              backgroundColor: rose,
                              child: Icon(
                                icons[i],
                                size: 16,
                                color: i == index
                                    ? Colors.white
                                    : theme.colorScheme.onSurface.withValues(
                                        alpha: 0.55,
                                      ),
                              ),
                            ),
                            SizedBox(width: n > 3 ? 4 : 6),
                            Flexible(
                              child: Text(
                                labels[i],
                                maxLines: 1,
                                overflow: TextOverflow.fade,
                                softWrap: false,
                              ),
                            ),
                          ],
                        ),
                      ),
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

class _FilterChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final String? emoji;
  final Color color;
  final bool selected;
  final bool trailingClose;
  final VoidCallback onTap;
  const _FilterChip({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
    this.icon,
    this.emoji,
    this.trailingClose = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final c = color == ink && dark ? Colors.white : color;
    final fg = selected
        ? (c == Colors.white ? ink : Colors.white)
        : theme.colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Pressable(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            color: selected ? c : theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected ? c : theme.colorScheme.outlineVariant,
              width: 1.3,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.14),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (emoji != null)
                Text(emoji!, style: const TextStyle(fontSize: 14)),
              if (icon != null) Icon(icon, size: 15, color: selected ? fg : c),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                  color: fg,
                ),
              ),
              if (trailingClose) ...[
                const SizedBox(width: 4),
                Icon(Icons.close_rounded, size: 15, color: fg),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CountryCard extends StatelessWidget {
  final CountryGroup country;
  final ValueChanged<String> onCity;
  const _CountryCard({required this.country, required this.onCity});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = country;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: nameColor(c.country),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(c.flag, style: const TextStyle(fontSize: 24)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      c.country.isEmpty ? 'Somewhere' : c.country,
                      style: display(20),
                    ),
                    Text(
                      '${c.count} ${c.count == 1 ? 'spot' : 'spots'} · ${c.cities.length} ${c.cities.length == 1 ? 'city' : 'cities'}',
                      style: TextStyle(
                        color: theme.hintColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final city in c.cities)
                Pressable(
                  onTap: () => onCity(city.city),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          city.city.isEmpty ? 'Unknown' : city.city,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: brand,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${city.count}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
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

class _Banner extends StatelessWidget {
  final Widget leading;
  final String text;
  final VoidCallback? onTap;
  const _Banner({required this.leading, required this.text, this.onTap});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: FadeSlideIn(
      offset: -10,
      child: Pressable(
        onTap: onTap,
        scale: 0.98,
        child: Glass(
          radius: BorderRadius.circular(20),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ),
              if (onTap != null)
                Icon(
                  Icons.arrow_forward_rounded,
                  size: 18,
                  color: Theme.of(context).hintColor,
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// "Keep your saves safe": shown once someone has a few saves and no password, until they set one or snooze it.
class _PasswordNudge extends StatelessWidget {
  const _PasswordNudge();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const amber = Color(0xFFC9964F);
    final saves = context.select<AppState, int>((s) => s.me?.saves ?? 0);
    return FadeSlideIn(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
        child: Pressable(
          onTap: () => showSecureSheet(context),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                color: amber.withValues(alpha: 0.45),
                width: 1.5,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: amber.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(
                    Icons.lock_open_rounded,
                    color: amber,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Keep your $saves saves safe', style: display(16.5)),
                      const SizedBox(height: 2),
                      Text(
                        "Add Google or an email so a new phone doesn't mean starting over.",
                        style: TextStyle(
                          color: theme.hintColor,
                          fontWeight: FontWeight.w600,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Remind me next week',
                  icon: Icon(
                    Icons.close_rounded,
                    color: theme.hintColor,
                    size: 20,
                  ),
                  onPressed: () {
                    Haptics.select();
                    context.read<AppState>().snoozePasswordNudge();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "Ask" lives inside the search pill: search on the left, ask on the right.
class _AskChip extends StatelessWidget {
  const _AskChip({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Pressable(
      onTap: onTap,
      child: Container(
        height: 36,
        padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
        decoration: BoxDecoration(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AskSpark(size: 28, spinning: true),
            const SizedBox(width: 7),
            Text('Ask', style: display(14.5, weight: FontWeight.w800)),
          ],
        ),
      ),
    );
  }
}
