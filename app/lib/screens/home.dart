import 'dart:async';
import 'dart:math' as math;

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
import 'auth.dart';
import 'collections.dart';
import 'friends.dart';
import 'home_map.dart';
import 'import.dart';
import 'place_sheet.dart';
import 'search.dart';
import 'settings.dart';
import 'vote.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  final map = MapController();
  final sheet = DraggableScrollableController();

  /// The sheet's resting height, as a share of the screen: tall enough for a few saves under its header, low
  /// enough to leave most of the map. The map frames places in the part this leaves visible.
  static const _rest = 0.42;
  static const _snaps = [0.16, _rest, 0.92];
  double _extent = _rest;
  double _lastExtent =
      _rest; // for the detent clicks as the sheet passes its snap heights

  int tab = 0; // 0 saves, 1 places, 2 lists, 3 friends
  int? selectedId;
  LatLng? me;
  bool _fitted = false;
  bool _mapReady = false;
  List<Place>?
  _pendingFit; // a fit asked for before the map could move; applied in onMapReady

  /// The map fades in once it is looking at the right place, rather than flashing a default view first.
  bool _placed = false;

  /// The person has moved the map themselves: from then on it only moves when they ask.
  bool _touched = false;
  final _opened = DateTime.now();

  /// The camera as of the last pause in movement. The sheet lists the saves it shows.
  MapCamera? _view;
  Timer? _viewTimer;

  String? typeFilter;
  Set<int> _fresh = {}; // just-saved places: their pins ripple
  Timer? _freshTimer;
  int _nearbySeen = 0;

  ScrollController? _sheetScroll; // the list inside the sheet
  late final AnimationController _flight = AnimationController(vsync: this);
  VoidCallback? _flightStep;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _locate(quiet: true));
    // nothing to frame (a new map, or saves still loading): show the map anyway
    Timer(const Duration(milliseconds: 1400), _reveal);
  }

  void _reveal() {
    if (mounted && !_placed) setState(() => _placed = true);
  }

  @override
  void dispose() {
    _freshTimer?.cancel();
    _viewTimer?.cancel();
    _flight.dispose();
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

  Future<void> _locate({bool quiet = false}) async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied && !quiet) {
        perm = await Geolocator.requestPermission();
      }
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
      final here = LatLng(pos.latitude, pos.longitude);
      setState(() => me = here);
      final app = context.read<AppState>();
      if (!quiet) {
        Haptics.pop();
        _flyAbove(here, 14);
      } else if (!_touched &&
          DateTime.now().difference(_opened) < const Duration(seconds: 12)) {
        // Opened somewhere with saves around: show those rather than the city with the most.
        final near = homeArea(app.places, me: here);
        if (near.isNotEmpty &&
            kmBetween(here, pointOf(near.first)) < 25 &&
            !near.every(_inView)) {
          _fitTo(near);
        }
      }
      app.checkNearby(pos.latitude, pos.longitude);
    } catch (_) {
      if (!quiet && mounted) {
        Haptics.warning();
        toast(context, "Couldn't get your location");
      }
    }
  }

  /// The first view: the saves around you, using the phone's last known position (instant, no prompt), else
  /// the city with the most saves. Done once, before the map is ever shown somewhere else.
  Future<void> _openOnHome(AppState s) async {
    LatLng? here;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.whileInUse ||
          perm == LocationPermission.always) {
        final last = await Geolocator.getLastKnownPosition().timeout(
          const Duration(milliseconds: 700),
        );
        if (last != null) here = LatLng(last.latitude, last.longitude);
      }
    } catch (_) {
      // no position to hand: the busiest city it is
    }
    if (!mounted) return;
    _fitTo(homeArea(s.places, me: here), animate: false);
  }

  // ---------------------------------------------------------------- camera
  /// Room the map keeps clear when it frames places: the search bar on top, the resting sheet and the map
  /// buttons below it.
  EdgeInsets get _fitPadding {
    final mq = MediaQuery.of(context);
    return EdgeInsets.fromLTRB(
      56,
      mq.padding.top + 110,
      72,
      mq.size.height * _rest + 96,
    );
  }

  /// Frames [ps] in the part of the map the resting sheet leaves visible.
  void _fitTo(List<Place> ps, {bool animate = true}) {
    if (!_mapReady) {
      // Moving the camera before the map is ready leaves the first tiles unloaded (a grey grid until touched).
      _pendingFit = ps;
      return;
    }
    final pts = [
      for (final p in ps)
        if (p.hasLocation) pointOf(p),
    ];
    if (pts.isEmpty) return;
    if (pts.length == 1) {
      _flyAbove(pts.first, 15, animate: animate);
      return;
    }
    final to = CameraFit.coordinates(
      coordinates: pts,
      padding: _fitPadding,
      maxZoom: 15,
    ).fit(map.camera);
    _fly(to.center, to.zoom, animate: animate);
  }

  /// Puts [p] in the middle of the map between the search bar and a sheet covering [share] of the screen.
  void _flyAbove(
    LatLng p,
    double zoom, {
    double share = _rest,
    bool animate = true,
  }) {
    final mq = MediaQuery.of(context);
    final h = mq.size.height;
    final y = (mq.padding.top + 70 + h * (1 - share)) / 2;
    final cam = map.camera;
    final centre = cam.unprojectAtZoom(
      cam.projectAtZoom(p, zoom) + Offset(0, h / 2 - y),
      zoom,
    );
    _fly(centre, zoom, animate: animate);
  }

  /// Moves the camera along a smooth flight: up and over for a long trip, a glide for a short one.
  void _fly(LatLng to, double zoom, {bool animate = true}) {
    _flight.stop();
    if (_flightStep case final step?) _flight.removeListener(step);
    _flightStep = null;
    final cam = map.camera;
    if (!animate || MediaQuery.disableAnimationsOf(context)) {
      map.move(to, zoom);
      _nudge();
      _reveal();
      return;
    }
    final w = cam.nonRotatedSize.width;
    final path = FlightPath(
      cam.projectAtZoom(cam.center, 0),
      w / math.pow(2, cam.zoom),
      cam.projectAtZoom(to, 0),
      w / math.pow(2, zoom),
    );
    void step() {
      final (c, width) = path.at(
        Curves.easeInOutCubic.transform(_flight.value),
      );
      map.move(cam.unprojectAtZoom(c, 0), math.log(w / width) / math.ln2);
    }

    _flightStep = step;
    _flight
      ..duration = Duration(
        milliseconds: (path.millis * 0.55).clamp(420, 1500).round(),
      )
      ..addListener(step)
      ..forward(from: 0);
  }

  /// On a cold start the tile layer doesn't load what a camera jump lands on (a grey grid until touched).
  /// A hair of camera movement on the next frame makes it load, the same as a touch would.
  void _nudge() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_mapReady) return;
      final c = map.camera;
      map.move(c.center, c.zoom + 0.0001);
    });
  }

  void _cameraMoved(MapCamera camera, bool byHand) {
    if (byHand) _touched = true;
    _viewTimer?.cancel();
    _viewTimer = Timer(const Duration(milliseconds: 160), () {
      if (mounted) setState(() => _view = camera);
    });
  }

  /// Whether [p] shows in the map between the search bar and the resting sheet.
  bool _inView(Place p) {
    final v = _view;
    if (v == null) return true;
    if (!p.hasLocation) return false;
    final mq = MediaQuery.of(context);
    final o = v.latLngToScreenOffset(pointOf(p));
    return o.dx >= -6 &&
        o.dx <= v.nonRotatedSize.width + 6 &&
        o.dy >= mq.padding.top + 56 &&
        o.dy <= mq.size.height * (1 - _rest) + 16;
  }

  // ---------------------------------------------------------------- actions
  void _select(Place p) {
    setState(() => selectedId = p.id);
    if (p.hasLocation) {
      _flyAbove(pointOf(p), 15, share: 0.7); // the place sheet opens to 70%
    }
    showPlaceSheet(context, p.id).then((_) {
      if (mounted) setState(() => selectedId = null);
    });
  }

  /// A pile opens up: zoom in until its saves stand apart, or list them if they share one spot.
  void _openPile(PinGroup g) {
    final pts = [for (final p in g.places) pointOf(p)];
    final spread = pts.fold<double>(
      0,
      (m, a) => math.max(m, kmBetween(a, g.at)),
    );
    if (spread < 0.03 || map.camera.zoom >= 17) {
      _pickFromPile(g.places);
      return;
    }
    _fitTo(g.places);
  }

  Future<void> _pickFromPile(List<Place> ps) async {
    final p = await showModalBottomSheet<Place>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('${ps.length} saves in one spot', style: display(22)),
            ),
            for (final p in ps)
              PlaceTile(place: p, onTap: () => Navigator.pop(ctx, p)),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (p != null && mounted) _select(p);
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

  /// Settles the sheet at its resting height with its list back at the top, so the heading always shows.
  void _restSheet() {
    final list = _sheetScroll;
    if (list != null && list.hasClients && list.offset > 0) list.jumpTo(0);
    if (!sheet.isAttached) return;
    sheet.animateTo(
      _rest,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  /// The city switcher behind the sheet's title.
  Future<void> _pickCity(AppState s, String? current) async {
    final pick = await showModalBottomSheet<_CityPick>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _CitySheet(
        countries: s.countries,
        total: s.places.length,
        near: s.nearbyNow.length,
        current: current,
      ),
    );
    if (pick == null || !mounted) return;
    Haptics.select();
    setState(() => typeFilter = null);
    _restSheet();
    switch (pick) {
      case _CityPick(near: true):
        _fitTo(s.nearbyNow);
      case _CityPick(city: null):
        _fitTo(s.places);
      case _CityPick(:final city?, :final country):
        _fitTo([
          for (final p in s.places)
            if (p.city == city && p.country == country) p,
        ]);
    }
  }

  void _openCity(AppState s, String city) {
    setState(() {
      typeFilter = null;
      tab = 0;
    });
    _fitTo(s.places.where((p) => p.city == city).toList());
    _restSheet();
  }

  /// Once, when the fifth save lands: a moment to add a way back in, before there's much to lose.
  void _maybeAskToSecure(AppState s) {
    if (!s.securePromptDue) return;
    s.markSecurePrompted();
    Future.delayed(const Duration(milliseconds: 1800), () {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        showSecureSheet(context, saves: s.me?.saves);
      }
    });
  }

  // ---------------------------------------------------------------- build
  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    var shown = s.visiblePlaces;
    if (typeFilter != null) {
      shown = shown.where((p) => p.type == typeFilter).toList();
    }

    if (s.focusRequest != null) {
      final ps = s.focusRequest!;
      s.focusRequest = null;
      _fitted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          tab = 0;
          typeFilter = null;
          _fresh = {for (final p in ps) p.id};
        });
        _fitTo(ps);
        _restSheet();
        Haptics.drops(ps.where((p) => p.hasLocation).length);
        _freshTimer?.cancel();
        _freshTimer = Timer(const Duration(seconds: 6), () {
          if (mounted) setState(() => _fresh = {});
        });
        _maybeAskToSecure(s);
      });
    } else if (!_fitted && s.places.isNotEmpty) {
      _fitted = true;
      _openOnHome(s);
    }

    // A gentle double knock when saves turn out to be nearby (once per new batch).
    if (s.nearbyNow.length != _nearbySeen) {
      final grew = s.nearbyNow.length > _nearbySeen;
      _nearbySeen = s.nearbyNow.length;
      if (grew) {
        WidgetsBinding.instance.addPostFrameCallback((_) => Haptics.knock());
      }
    }

    final pins = shown.where((p) => p.hasLocation).toList();
    final inView = shown.where(_inView).toList();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: Theme.of(context).brightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Scaffold(
        body: LayoutBuilder(
          builder: (context, box) => Stack(
            children: [
              AnimatedOpacity(
                opacity: _placed ? 1 : 0,
                duration: const Duration(milliseconds: 380),
                curve: Curves.easeOut,
                child: FlutterMap(
                  mapController: map,
                  options: MapOptions(
                    initialCenter: const LatLng(20.59, 78.96),
                    initialZoom: 4,
                    onMapReady: () {
                      _mapReady = true;
                      final p = _pendingFit;
                      _pendingFit = null;
                      if (p != null) _fitTo(p, animate: false);
                      _nudge(); // also covers a new user with no saves, whose map never jumps
                    },
                    interactionOptions: const InteractionOptions(
                      flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                    ),
                    onPointerDown: (_, _) => _flight.stop(),
                    onPositionChanged: _cameraMoved,
                    onTap: (_, _) {
                      if (selectedId != null) Haptics.select();
                      setState(() => selectedId = null);
                    },
                    onLongPress: (_, _) => Haptics.thud(),
                  ),
                  children: [
                    spotTiles(context),
                    PinLayer(
                      pins: pins,
                      selectedId: selectedId,
                      fresh: _fresh,
                      me: me,
                      onPin: _select,
                      onPile: _openPile,
                    ),
                  ],
                ),
              ),
              // a flat strip behind the status bar only, so the clock reads on any map
              IgnorePointer(
                child: Container(
                  height: MediaQuery.of(context).padding.top,
                  color: Theme.of(context).scaffoldBackgroundColor,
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
                          child: Panel(
                            radius: BorderRadius.circular(10),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 3,
                            ),
                            shadow: false,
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
                              child: Panel(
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
                  if ((n.extent - _extent).abs() > 0.005) {
                    setState(() => _extent = n.extent);
                  }
                  return false;
                },
                child: DraggableScrollableSheet(
                  controller: sheet,
                  initialChildSize: _rest,
                  minChildSize: _snaps.first,
                  maxChildSize: _snaps.last,
                  snap: true,
                  snapSizes: _snaps,
                  builder: (ctx, scroll) {
                    _sheetScroll = scroll;
                    return Panel(
                      radius: const BorderRadius.vertical(
                        top: Radius.circular(32),
                      ),
                      child: _sheetBody(s, scroll, shown, inView),
                    );
                  },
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
                    child: Panel(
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
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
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
                      // the account has no way back in yet: a quiet dot, not a banner
                      if (s.needsSecuring)
                        Positioned(
                          right: 1,
                          top: 1,
                          child: Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: attention,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: theme.colorScheme.surface,
                                width: 2.5,
                              ),
                            ),
                          ),
                        ),
                    ],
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

  /// The sheet's heading on the saves tab: the part of the world the map shows, and what's saved there.
  (String, List<(int, String, String)>) _describe(
    AppState s,
    List<Place> inView,
    List<Place> shown,
  ) {
    if (s.places.isEmpty) return ('Your map', const []);
    final located = shown.where((p) => p.hasLocation).length;
    if (inView.isEmpty) {
      return (
        shown.isEmpty ? 'Nothing here yet' : 'Nothing saved here',
        const [],
      );
    }
    final cities = {for (final p in inView) '${p.city}|${p.country}'}.length;
    final countries = {for (final p in inView) p.country}.length;
    final been = inView.where((p) => p.visited).length;
    final n = (inView.length, 'save', 'saves');
    final everything = inView.length >= located;
    final name = areaName(inView);
    if (name == null) {
      return (
        everything ? 'Everywhere' : 'This part of the map',
        [
          n,
          if (cities > 1) (cities, 'city', 'cities'),
          if (countries > 1) (countries, 'country', 'countries'),
        ],
      );
    }
    return (name, [n, if (been > 0) (been, 'been', 'been')]);
  }

  Widget _header(AppState s, List<Place> inView, List<Place> shown) {
    final theme = Theme.of(context);
    final muted = TextStyle(
      color: theme.hintColor,
      fontWeight: FontWeight.w600,
      fontSize: 13.5,
    );
    late final String title;
    Widget sub;
    var canPick = false;
    switch (tab) {
      case 1:
        title = 'Your world';
        sub = _Tally(
          parts: [
            (s.places.length, 'spot', 'spots'),
            (
              s.countries.fold<int>(0, (a, c) => a + c.cities.length),
              'city',
              'cities',
            ),
            (s.countries.length, 'country', 'countries'),
          ],
          style: muted,
        );
      case 2:
        title = 'Your lists';
        sub = Text(
          s.collections.isEmpty
              ? 'Trips, cravings and date ideas'
              : '${s.collections.length} ${s.collections.length == 1 ? 'list' : 'lists'}',
          style: muted,
        );
      case 3:
        title = 'Your friends';
        sub = Text(
          [
            s.friendsInfo.friends.isEmpty
                ? 'Swap maps with the people you go out with'
                : '${s.friendsInfo.friends.length} ${s.friendsInfo.friends.length == 1 ? 'friend' : 'friends'}',
            if (s.friendRequests > 0)
              '${s.friendRequests} ${s.friendRequests == 1 ? 'request' : 'requests'}',
          ].join(' · '),
          style: muted,
        );
      default:
        final (name, parts) = _describe(s, inView, shown);
        title = name;
        canPick = s.places.isNotEmpty;
        sub = s.places.isEmpty
            ? Text('Your map is waiting', style: muted)
            : parts.isEmpty
            ? Text('Zoom out, or pick one of your cities', style: muted)
            : _Tally(parts: parts, style: muted);
    }
    final near = tab == 0 ? s.nearbyNow : const <Place>[];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 16, 12),
      child: Row(
        children: [
          Expanded(
            child: Pressable(
              scale: 0.98,
              onTap: canPick ? () => _pickCity(s, title) : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 260),
                          layoutBuilder: (current, previous) => Stack(
                            alignment: Alignment.centerLeft,
                            children: [...previous, ?current],
                          ),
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
                            title,
                            key: ValueKey(title),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: display(27),
                          ),
                        ),
                      ),
                      if (canPick)
                        Padding(
                          padding: const EdgeInsets.only(left: 2, top: 3),
                          child: Icon(
                            Icons.expand_more_rounded,
                            size: 26,
                            color: theme.hintColor,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  sub,
                ],
              ),
            ),
          ),
          if (near.isNotEmpty) ...[
            const SizedBox(width: 10),
            _NearChip(
              count: near.length,
              onTap: () {
                _fitTo(near);
                _restSheet();
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _sheetBody(
    AppState s,
    ScrollController scroll,
    List<Place> shown,
    List<Place> inView,
  ) {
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
              _header(s, inView, shown),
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
          0 => _savesTab(s, inView),
          1 => _placesTab(s),
          2 => _listsTab(s),
          _ => friendsTab(context, s),
        },
        const SliverToBoxAdapter(child: SizedBox(height: 110)),
      ],
    );
  }

  List<Widget> _savesTab(AppState s, List<Place> inView) {
    final types = <String>{for (final p in s.visiblePlaces) p.type}.toList()
      ..sort();
    final filtering = s.filter != SaveFilter.all || typeFilter != null;
    return [
      // filters earn their place once there's something to sort through
      if (s.places.length >= 4)
        SliverToBoxAdapter(
          child: SizedBox(
            height: 54,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
              children: [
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
                      onTap: () => setState(
                        () => typeFilter = typeFilter == t ? null : t,
                      ),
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
      else if (inView.isEmpty)
        SliverToBoxAdapter(
          child: _NothingHere(
            filtering: filtering,
            onShowAll: () {
              Haptics.select();
              if (filtering) {
                s.setFilter(SaveFilter.all);
                setState(() => typeFilter = null);
              } else {
                _fitTo(s.places);
              }
            },
          ),
        )
      else
        for (final (label, group) in _groupSaves(inView)) ...[
          if (label != null) SliverToBoxAdapter(child: ListLabel(label)),
          SliverList.builder(
            itemCount: group.length,
            itemBuilder: (_, i) => FadeSlideIn(
              key: ValueKey('save-${group[i].id}'),
              index: i < 8 ? i : 0,
              child: PlaceTile(
                place: group[i],
                divider: i > 0,
                distance: _metresTo(group[i]),
                onTap: () => _select(group[i]),
              ),
            ),
          ),
        ],
    ];
  }

  int? _metresTo(Place p) {
    final here = me;
    if (here == null || !p.hasLocation) return null;
    return (kmBetween(here, pointOf(p)) * 1000).round();
  }

  /// The saves in view, grouped: the ones within a short walk first (nearest first), then a group per city when
  /// the map shows more than one. One city needs no heading: the sheet's title already names it.
  List<(String?, List<Place>)> _groupSaves(List<Place> ps) {
    final out = <(String?, List<Place>)>[];
    var rest = ps;
    final here = me;
    if (here != null) {
      final near = [
        for (final p in ps)
          if (p.hasLocation && kmBetween(here, pointOf(p)) <= 2) p,
      ]..sort((a, b) => _metresTo(a)!.compareTo(_metresTo(b)!));
      if (near.isNotEmpty) {
        out.add(('Near you · ${near.length}', near));
        final ids = {for (final p in near) p.id};
        rest = [
          for (final p in ps)
            if (!ids.contains(p.id)) p,
        ];
      }
    }
    if (rest.isEmpty) return out;
    if (here != null) {
      // with distances on every row, nearest first reads better than newest first
      rest = [...rest]
        ..sort((a, b) => (_metresTo(a) ?? 1 << 30) - (_metresTo(b) ?? 1 << 30));
    }
    final byCity = <String, List<Place>>{};
    for (final p in rest) {
      (byCity[p.city.isEmpty ? 'Elsewhere' : p.city] ??= []).add(p);
    }
    if (byCity.length == 1) {
      final city = byCity.keys.first;
      out.add((out.isEmpty ? null : 'More in $city · ${rest.length}', rest));
      return out;
    }
    final cities = byCity.keys.toList()
      ..sort((a, b) => byCity[b]!.length - byCity[a]!.length);
    for (final c in cities) {
      out.add(('$c · ${byCity[c]!.length}', byCity[c]!));
    }
    return out;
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
  final VoidCallback onTap;
  const _FilterChip({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
    this.icon,
    this.emoji,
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
        child: Panel(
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

/// "12 saves · 4 been": each number rolls to its new value when the map moves somewhere else.
class _Tally extends StatelessWidget {
  final List<(int, String, String)> parts;
  final TextStyle style;
  const _Tally({required this.parts, required this.style});

  @override
  Widget build(BuildContext context) => Wrap(
    children: [
      for (final (i, (n, one, many)) in parts.indexed) ...[
        if (i > 0) Text(' · ', style: style),
        CountUp(
          value: n,
          style: style,
          text: (v) => '$v ${v == 1 ? one : many}',
        ),
      ],
    ],
  );
}

/// "2 near you": saves within a short walk. Tapping frames them on the map.
class _NearChip extends StatelessWidget {
  final int count;
  final VoidCallback onTap;
  const _NearChip({required this.count, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? const Color(0xFF5BE0B5) : brandDeep;
    return Pressable(
      onTap: onTap,
      child: Container(
        height: 38,
        padding: const EdgeInsets.fromLTRB(11, 0, 14, 0),
        decoration: BoxDecoration(
          color: brand.withValues(alpha: dark ? 0.2 : 0.12),
          borderRadius: BorderRadius.circular(19),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.near_me_rounded, size: 16, color: fg),
            const SizedBox(width: 6),
            Text(
              '$count near you',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13.5,
                color: fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The map shows a part of the world with no saves in it (or none that match the filters).
class _NothingHere extends StatelessWidget {
  final bool filtering;
  final VoidCallback onShowAll;
  const _NothingHere({required this.filtering, required this.onShowAll});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(28, 22, 28, 8),
    child: Column(
      children: [
        Text(
          filtering
              ? 'No matches on this part of the map'
              : 'No saves on this part of the map',
          textAlign: TextAlign.center,
          style: display(19),
        ),
        const SizedBox(height: 6),
        Text(
          filtering
              ? 'Clear the filters to see everything here.'
              : 'Zoom out, or pick one of your cities from the title.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Theme.of(context).hintColor,
            fontSize: 14,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 16),
        SoftButton(
          label: filtering ? 'Clear filters' : 'Show all my saves',
          icon: filtering
              ? Icons.filter_alt_off_rounded
              : Icons.zoom_out_map_rounded,
          height: 48,
          onTap: onShowAll,
        ),
      ],
    ),
  );
}

/// Where the city picker sends the map: near you, everywhere, or one city.
class _CityPick {
  final String? city, country;
  final bool near;
  const _CityPick({this.city, this.country, this.near = false});
}

/// "Your cities": every city with saves, grouped by country, plus everywhere and near you.
class _CitySheet extends StatelessWidget {
  final List<CountryGroup> countries;
  final int total, near;
  final String? current;
  const _CitySheet({
    required this.countries,
    required this.total,
    required this.near,
    this.current,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    String real(String s) => s == 'Unknown' ? '' : s;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Your cities', style: display(26)),
                  const SizedBox(height: 4),
                  Text(
                    'Pick where the map goes',
                    style: TextStyle(
                      color: theme.hintColor,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
            _CityGroup(
              children: [
                if (near > 0)
                  _CityRow(
                    icon: Icons.near_me_rounded,
                    title: 'Near you',
                    count: near,
                    onTap: () =>
                        Navigator.pop(context, const _CityPick(near: true)),
                  ),
                _CityRow(
                  icon: Icons.public_rounded,
                  title: 'Everywhere',
                  count: total,
                  current: current == 'Everywhere',
                  onTap: () => Navigator.pop(context, const _CityPick()),
                ),
              ],
            ),
            for (final c in countries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 20, 8, 8),
                child: Row(
                  children: [
                    Text(c.flag, style: const TextStyle(fontSize: 14)),
                    const SizedBox(width: 8),
                    Text(
                      (real(c.country).isEmpty ? 'Somewhere' : c.country)
                          .toUpperCase(),
                      style: tagStyle(context, size: 11.5),
                    ),
                  ],
                ),
              ),
              _CityGroup(
                children: [
                  for (final city in c.cities)
                    _CityRow(
                      title: real(city.city).isEmpty
                          ? 'Elsewhere in ${real(c.country).isEmpty ? 'the world' : c.country}'
                          : city.city,
                      count: city.count,
                      current: current == city.city,
                      onTap: () => Navigator.pop(
                        context,
                        _CityPick(
                          city: real(city.city),
                          country: real(c.country),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _CityGroup extends StatelessWidget {
  final List<Widget> children;
  const _CityGroup({required this.children});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.55,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        children: [
          for (final (i, c) in children.indexed) ...[
            if (i > 0)
              Divider(
                height: 1,
                thickness: 1,
                indent: 18,
                endIndent: 18,
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.8),
              ),
            c,
          ],
        ],
      ),
    );
  }
}

class _CityRow extends StatelessWidget {
  final IconData? icon;
  final String title;
  final int count;
  final bool current;
  final VoidCallback onTap;
  const _CityRow({
    this.icon,
    required this.title,
    required this.count,
    this.current = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final mint = dark ? const Color(0xFF5BE0B5) : brandDeep;
    return Pressable(
      scale: 0.985,
      onTap: onTap,
      child: SizedBox(
        height: 58,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20, color: mint),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                    color: current ? mint : null,
                  ),
                ),
              ),
              if (current) ...[
                Icon(Icons.check_rounded, size: 20, color: mint),
                const SizedBox(width: 10),
              ],
              Text('$count', style: display(17, color: theme.hintColor)),
            ],
          ),
        ),
      ),
    );
  }
}
