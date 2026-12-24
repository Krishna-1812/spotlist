import 'dart:async';

import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../album.dart';
import '../haptics.dart';
import '../map_pins.dart';
import '../map_tiles.dart';
import '../models.dart';
import '../plan.dart';
import '../saves.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';
import 'add_link.dart';
import 'ask.dart';
import 'auth.dart';
import 'collections.dart';
import 'friends.dart';
import 'import.dart';
import 'own_place.dart';
import 'pick.dart';
import 'place_sheet.dart';
import 'plan.dart';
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
  late final MapFlight _flight = MapFlight(map, this);
  final sheet = DraggableScrollableController();
  ScrollController? _list; // the panel's own, handed over when it is built

  /// Sheet height as a share of the space above the bottom bar. Listened to by the few things that ride on it,
  /// so dragging the sheet doesn't rebuild the map.
  final _extent = ValueNotifier<double>(_mid);
  static const _mid = 0.44;
  double _peek = 0.16, _top = 0.94;
  double _area = 600; // the height the sheet moves in

  int tab = 0; // 0 saves, 1 places, 2 lists, 3 friends
  int? selectedId;
  LatLng? me;
  LatLng? _dropped; // where they are putting a pin of their own
  bool _fitted = false;
  bool _mapReady = false;
  List<Place>?
  _pendingFit; // a fit asked for before the map could move; applied in onMapReady
  String? cityFilter;
  String? typeFilter;
  Set<int> _fresh = {}; // just-saved places: their pins ripple
  Timer? _freshTimer;
  double _lastExtent =
      _mid; // for the detent clicks as the sheet passes its snap heights
  int _nearbySeen = 0;

  final _credit = MapCreditFeed();

  void _creditView() => _credit.look(
    map.camera,
    dark: Theme.of(context).brightness == Brightness.dark,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_mapReady) _creditView(); // the theme changed
  }

  @override
  void initState() {
    super.initState();
    afterFrame(() => _locate(quiet: true));
  }

  @override
  void dispose() {
    _freshTimer?.cancel();
    _flight.dispose();
    _credit.dispose();
    _extent.dispose();
    sheet.dispose();
    super.dispose();
  }

  /// A click each time the sheet passes or settles on one of its heights, like a physical detent.
  void _detent(double extent) {
    for (final s in [_peek, _mid, _top]) {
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
        if (!quiet) {
          Haptics.warning();
          Toasts.show(
            'Location is off for Spotlist',
            action: perm == LocationPermission.deniedForever
                ? 'Settings'
                : null,
            onAction: Geolocator.openAppSettings,
          );
        }
        return;
      }
      // the last known spot shows at once; the exact one follows
      if (!quiet && me != null) _flyAbove(me!, 14.5, _extent.value);
      final had = me;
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
        if (had == null) _flyAbove(me!, 14.5, _extent.value);
      }
      context.read<AppState>().checkNearby(pos.latitude, pos.longitude);
    } catch (_) {
      if (!quiet && mounted && me == null) {
        Haptics.warning();
        toast(context, "Couldn't get your location");
      }
    }
  }

  void _fitTo(List<Place> ps, {bool jump = false}) {
    if (!_mapReady) {
      _pendingFit = ps;
      return;
    }
    final pts = [
      for (final p in ps)
        if (p.hasLocation) LatLng(p.lat!, p.lng!),
    ];
    if (pts.isEmpty) return;
    final box = LatLngBounds.fromPoints(pts);
    if (pts.length == 1 || box.north == box.south && box.east == box.west) {
      _flyAbove(pts.first, 15, _extent.value, jump: jump);
      return;
    }
    final pad = MediaQuery.paddingOf(context);
    final hidden = _area * _extent.value.clamp(_peek, _mid) + _navHeight;
    final cam = CameraFit.coordinates(
      coordinates: pts,
      padding: EdgeInsets.fromLTRB(52, pad.top + 130, 52, hidden + 40),
      maxZoom: 15.5,
    ).fit(map.camera);
    _flight.to(cam.center, cam.zoom, jump: jump || calm(context));
  }

  double get _navHeight => HomeNav.heightOf(context);

  /// Centre [p] in the part of the map that a sheet covering [share] of the area above the bottom bar leaves clear.
  void _flyAbove(
    LatLng p,
    double zoom,
    double share, {
    bool jump = false,
    double drop = 20, // extra room above for what stands on the point
  }) {
    if (!_mapReady) return;
    final cam = map.camera;
    final h = MediaQuery.sizeOf(context).height;
    final clearTop = MediaQuery.paddingOf(context).top + 70;
    final clearBottom = h - _navHeight - _area * share.clamp(0.0, 0.75);
    // how far below the middle of the screen the middle of the clear part is (usually above, so negative)
    final dy = (clearTop + clearBottom) / 2 - h / 2 + drop;
    final centre = cam.unprojectAtZoom(
      cam.projectAtZoom(p, zoom) - Offset(0, dy),
      zoom,
    );
    _flight.to(centre, zoom, jump: jump || calm(context));
  }

  void _select(Place p) {
    setState(() => selectedId = p.id);
    if (p.hasLocation) {
      _flyAbove(
        LatLng(p.lat!, p.lng!),
        15.5,
        0.7,
        drop: 52, // the open pin is bigger and wears its name
      ); // the place sheet opens to 70%
    }
    showPlaceSheet(context, p.id).then((_) {
      if (mounted) setState(() => selectedId = null);
    });
  }

  /// A pile was tapped: fly in until it comes apart, or list what's in it when the places share one spot.
  void _openPile(List<Place> ps) {
    Haptics.pop();
    final box = LatLngBounds.fromPoints([
      for (final p in ps) LatLng(p.lat!, p.lng!),
    ]);
    final spread = const Distance().as(
      LengthUnit.Meter,
      box.northWest,
      box.southEast,
    );
    if (spread > 60 && map.camera.zoom < 16.5) {
      _fitTo(ps);
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.6,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('${ps.length} places here', style: display(24)),
              ),
              for (final p in ps)
                PlaceTile(
                  place: p,
                  onTap: () {
                    Navigator.pop(ctx);
                    _select(p);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// A long press puts a pin of your own there.
  Future<void> _dropPin(LatLng at) async {
    final app = context.read<AppState>();
    Haptics.thud();
    setState(() {
      _dropped = at;
      selectedId = null;
    });
    _flyAbove(at, math.max(map.camera.zoom, 15), 0.72, drop: 34);
    final p = await showOwnPlace(context, at);
    if (!mounted) return;
    setState(() => _dropped = null);
    if (p != null) app.showOnMap([p]);
  }

  /// Another order for the saves. "Nearest" needs to know where you are, and asks if it has to.
  Future<void> _sortBy(SaveSort by) async {
    final app = context.read<AppState>();
    Haptics.select();
    if (by == SaveSort.nearest && me == null) {
      await _locate();
      if (!mounted || me == null) return; // it has said why
    }
    app.setSort(by);
    _toTop();
  }

  void _pickOne(List<Place> shown) => showPick(
    context,
    shown,
    from: me == null ? null : (me!.latitude, me!.longitude),
    onOpen: _select,
  );

  Future<void> _openAddLink() async {
    final r = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const AddLinkScreen()),
    );
    if (r is LinkSource && r.places.isNotEmpty && mounted) {
      final app = context.read<AppState>();
      await app.refreshPlaces().catchError((_) {});
      app.showOnMap(r.places);
    }
  }

  /// Where new-place search should look first: your location, else the area the map shows
  /// (once zoomed in past country level).
  LatLng? _searchNear() {
    if (me != null) return me;
    if (!_mapReady) return null;
    final cam = map.camera;
    return cam.zoom >= 8 ? cam.center : null;
  }

  void _raise(double to) {
    if (!sheet.isAttached) return;
    sheet.animateTo(
      to,
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
    );
  }

  /// All four tabs share one scrolling panel, so a new one would open as far down as the last was left.
  void _toTop() {
    if (_list?.hasClients ?? false) _list!.jumpTo(0);
  }

  void _setTab(int i) {
    Haptics.select();
    if (i == tab) {
      // the tab you're on: back to its top, then open it up or bring it back down
      final list = _list;
      if (list != null && list.hasClients && list.offset > 4) {
        list.animateTo(
          0,
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
        );
        return;
      }
      _raise(_extent.value > (_mid + _top) / 2 ? _mid : _top);
      return;
    }
    setState(() => tab = i);
    _toTop();
    if (_extent.value < _mid - 0.05) _raise(_mid);
    if (i == 3) context.read<AppState>().refreshFriends().catchError((_) {});
    if (i == 2) context.read<AppState>().refreshPolls().catchError((_) {});
  }

  void _clearFilters() {
    Haptics.select();
    context.read<AppState>().setFilter(SaveFilter.all);
    setState(() {
      typeFilter = null;
      cityFilter = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    var shown = cityFilter == null
        ? s.visiblePlaces
        : s.visiblePlaces.where((p) => p.city == cityFilter).toList();
    if (typeFilter != null) {
      shown = shown.where((p) => p.type == typeFilter).toList();
    }

    if (s.focusRequest != null) {
      final ps = s.focusRequest!;
      s.focusRequest = null;
      _fitted = true;
      afterFrame(() {
        if (!mounted) return;
        setState(() {
          tab = 0;
          typeFilter = null;
          cityFilter = null;
          _fresh = {for (final p in ps) p.id};
        });
        _toTop();
        s.setFilter(SaveFilter.all); // so what was just saved is never hidden
        if (_extent.value > _mid + 0.05) _raise(_mid);
        _fitTo(ps);
        Haptics.drops(ps.where((p) => p.hasLocation).length);
        _freshTimer?.cancel();
        _freshTimer = Timer(const Duration(seconds: 6), () {
          if (mounted) setState(() => _fresh = {});
        });
      });
    } else if (!_fitted && s.places.isNotEmpty) {
      _fitted = true;
      afterFrame(() => _fitTo(s.places, jump: true));
    }

    // A gentle double knock when saves turn out to be nearby (once per new batch).
    if (s.nearbyNow.length != _nearbySeen) {
      final grew = s.nearbyNow.length > _nearbySeen;
      _nearbySeen = s.nearbyNow.length;
      if (grew) {
        afterFrame(() => Haptics.knock());
      }
    }

    final theme = Theme.of(context);
    final nav = _navHeight;
    return PopScope(
      // back goes to Saves first, and only then out of Spotlist
      canPop: tab == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && tab != 0) _setTab(0);
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: theme.brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: Scaffold(
          resizeToAvoidBottomInset: false,
          body: LayoutBuilder(
            builder: (context, box) {
              _area = box.maxHeight - nav;
              // at its lowest the sheet shows the greeting and the counts, whole
              _peek = ((44 + wordsRoom(context, 50)) / _area).clamp(0.1, 0.35);
              _top = 1 - (MediaQuery.paddingOf(context).top + 6) / _area;
              return Stack(
                children: [
                  Listener(
                    onPointerDown: (_) => _flight.stop(),
                    child: FlutterMap(
                      mapController: map,
                      options: MapOptions(
                        initialCenter: const LatLng(20.59, 78.96),
                        initialZoom: 3.6,
                        minZoom: 2,
                        maxZoom: 19,
                        onMapReady: () {
                          _mapReady = true;
                          _creditView();
                          final p = _pendingFit;
                          _pendingFit = null;
                          if (p != null) _fitTo(p, jump: true);
                        },
                        onPositionChanged: (_, _) => _creditView(),
                        interactionOptions: const InteractionOptions(
                          flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                        ),
                        onTap: (_, _) {
                          if (selectedId != null) {
                            setState(() => selectedId = null);
                          }
                        },
                        onLongPress: (_, at) => _dropPin(at),
                      ),
                      children: [
                        spotTiles(context),
                        if (me != null)
                          MarkerLayer(
                            markers: [
                              Marker(
                                point: me!,
                                width: 52,
                                height: 52,
                                child: Semantics(
                                  label: 'You are here',
                                  child: const MeDot(),
                                ),
                              ),
                            ],
                          ),
                        SpotMarkers(
                          places: shown,
                          names: true,
                          selectedId: selectedId,
                          fresh: _fresh,
                          onPlace: (p) {
                            Haptics.pop();
                            _select(p);
                          },
                          onPile: _openPile,
                        ),
                        if (_dropped case final at?)
                          MarkerLayer(
                            markers: [
                              Marker(
                                key: ValueKey(at),
                                point: at,
                                width: 60,
                                height: 60,
                                alignment: Alignment.topCenter,
                                child: Thump(
                                  child: Align(
                                    alignment: Alignment.bottomCenter,
                                    child: MapStamp(
                                      size: 50,
                                      point: true,
                                      lift: 1.7,
                                      color: actionColor(context),
                                      child: Icon(
                                        Icons.push_pin_rounded,
                                        color: inkOn(actionColor(context)),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  _topBar(s),
                  // map buttons ride just above the sheet, and hide when it is pulled up high
                  ValueListenableBuilder(
                    valueListenable: _extent,
                    builder: (_, extent, child) => Positioned(
                      left: 16,
                      right: 16,
                      bottom: nav + _area * extent + 12,
                      child: IgnorePointer(
                        ignoring: extent >= 0.62,
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 180),
                          opacity: extent < 0.62 ? 1 : 0,
                          child: child,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Flexible(child: MapCreditLine(_credit)),
                        Pressable(
                          onTap: _locate,
                          label: 'Show where I am',
                          child: const Panel(
                            radius: BorderRadius.all(Radius.circular(25)),
                            child: SizedBox(
                              width: 48,
                              height: 48,
                              child: Icon(Icons.near_me_rounded, size: 22),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    bottom: nav,
                    child:
                        NotificationListener<DraggableScrollableNotification>(
                          onNotification: (n) {
                            _detent(n.extent);
                            _extent.value = n.extent;
                            return false;
                          },
                          child: DraggableScrollableSheet(
                            controller: sheet,
                            initialChildSize: _mid,
                            minChildSize: _peek,
                            maxChildSize: _top,
                            snap: true,
                            snapSizes: const [_mid],
                            builder: (ctx, scroll) => Panel(
                              radius: const BorderRadius.vertical(
                                top: Radius.circular(28),
                              ),
                              color: theme.scaffoldBackgroundColor,
                              child: _sheetBody(s, scroll, shown),
                            ),
                          ),
                        ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: HomeNav(
                      index: tab,
                      badges: [0, 0, 0, s.friendRequests],
                      busy: s.pending.isNotEmpty,
                      onTab: _setTab,
                      onAdd: _openAddLink,
                    ),
                  ),
                ],
              );
            },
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
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Panel(
                    radius: BorderRadius.circular(27),
                    child: Row(
                      children: [
                        Expanded(
                          child: Pressable(
                            scale: 0.98,
                            label: 'Search your spots',
                            onTap: () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => SearchScreen(
                                  lat: _searchNear()?.latitude,
                                  lng: _searchNear()?.longitude,
                                ),
                              ),
                            ),
                            child: SizedBox(
                              height: 52,
                              child: Row(
                                children: [
                                  const SizedBox(width: 17),
                                  Icon(
                                    Icons.search_rounded,
                                    color: theme.colorScheme.onSurface,
                                    size: 22,
                                  ),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Text(
                                      'Search your spots',
                                      textScaler: MediaQuery.textScalerOf(
                                        context,
                                      ).clamp(maxScaleFactor: 1.2),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: theme.hintColor,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 15,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        _AskChip(onTap: _openAsk),
                        const SizedBox(width: 6),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                // The key is for the device tests (integration_test/).
                Pressable(
                  key: const ValueKey('open-settings'),
                  label: 'You and settings',
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  ),
                  child: Panel(
                    radius: BorderRadius.circular(27),
                    padding: const EdgeInsets.all(3),
                    child: Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: name.isEmpty
                            ? theme.colorScheme.surfaceContainerHighest
                            : personColor(s.me?.id, name),
                      ),
                      alignment: Alignment.center,
                      child: name.isEmpty
                          ? Icon(Icons.person_rounded, color: theme.hintColor)
                          : Text(
                              initialOf(name),
                              textScaler: TextScaler.noScaling,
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
                  if (s.offline)
                    _Banner(
                      leading: Icon(
                        Icons.cloud_off_rounded,
                        size: 18,
                        color: theme.hintColor,
                      ),
                      text: s.loaded
                          ? 'Offline. Showing your last copy.'
                          : 'No connection. Tap to try again.',
                      again: true,
                      onTap: s.refreshAll,
                    )
                  else if (s.loadError != null)
                    _Banner(
                      leading: const Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: danger,
                      ),
                      text: s.loadError!,
                      again: true,
                      onTap: s.refreshAll,
                    ),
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
                      onClose: s.dismissNearby,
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
    _list = scroll;
    final cities = s.countries.fold<int>(0, (a, c) => a + c.cities.length);
    final theme = Theme.of(context);
    final quiet = TextStyle(
      color: theme.hintColor,
      fontWeight: FontWeight.w600,
      fontSize: 13.5,
    );
    return CustomScrollView(
      controller: scroll,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 10),
                  width: 42,
                  height: 5,
                  decoration: BoxDecoration(
                    color: theme.hintColor.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 260),
                            layoutBuilder: (now, before) => Stack(
                              alignment: Alignment.centerLeft,
                              children: [...before, ?now],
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
                            // a long name, or big text, shrinks to fit rather than "Morning, Kri..."
                            child: FittedBox(
                              key: ValueKey(_title(s)),
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                _title(s),
                                maxLines: 1,
                                style: display(26, height: 1.15),
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          if (tab == 3)
                            Text(
                              [
                                s.friendsInfo.friends.isEmpty
                                    ? 'Swap maps with the people you go out with'
                                    : '${s.friendsInfo.friends.length} ${s.friendsInfo.friends.length == 1 ? 'friend' : 'friends'}',
                                if (s.friendRequests > 0)
                                  '${s.friendRequests} ${s.friendRequests == 1 ? 'request' : 'requests'}',
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: quiet,
                            )
                          else if (tab == 2 && s.collections.isNotEmpty)
                            Text(
                              '${s.collections.length} ${s.collections.length == 1 ? 'list' : 'lists'}',
                              style: quiet,
                            )
                          else if (s.places.isEmpty)
                            Text(
                              s.loaded
                                  ? 'Your map is waiting'
                                  : 'Getting your saves…',
                              style: quiet,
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
                    if (tab == 0 && s.places.length > 1)
                      PopupMenuButton<SaveSort>(
                        tooltip: 'Change the order',
                        onSelected: _sortBy,
                        icon: Icon(
                          Icons.swap_vert_rounded,
                          color: s.sort == SaveSort.newest
                              ? theme.colorScheme.onSurface
                              : theme.colorScheme.primary,
                        ),
                        itemBuilder: (_) => [
                          for (final (by, icon, words) in const [
                            (
                              SaveSort.newest,
                              Icons.schedule_rounded,
                              'Newest first',
                            ),
                            (
                              SaveSort.nearest,
                              Icons.near_me_rounded,
                              'Nearest first',
                            ),
                            (
                              SaveSort.name,
                              Icons.sort_by_alpha_rounded,
                              'A to Z',
                            ),
                            (
                              SaveSort.rating,
                              Icons.emoji_events_rounded,
                              'Best rated by me',
                            ),
                          ])
                            CheckedPopupMenuItem(
                              value: by,
                              checked: s.sort == by,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(icon, size: 20),
                                  const SizedBox(width: 10),
                                  Flexible(child: Text(words)),
                                ],
                              ),
                            ),
                        ],
                      ),
                    if (tab == 0 && s.places.isNotEmpty)
                      IconButton(
                        tooltip: s.album
                            ? 'Show as a list'
                            : 'Show as a stamp album',
                        onPressed: () {
                          Haptics.select();
                          s.setAlbum(!s.album);
                        },
                        icon: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          transitionBuilder: (w, a) =>
                              ScaleTransition(scale: a, child: w),
                          child: Icon(
                            s.album
                                ? Icons.view_agenda_rounded
                                : Icons.grid_view_rounded,
                            key: ValueKey(s.album),
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ...switch (tab) {
          0 => _savesTab(
            s,
            sortSaves(
              shown,
              s.sort,
              from: me == null ? null : (me!.latitude, me!.longitude),
              scores: s.scores,
            ),
          ),
          1 => _placesTab(s),
          2 => _listsTab(s),
          _ => friendsTab(context, s),
        },
        const SliverToBoxAdapter(child: SizedBox(height: 40)),
      ],
    );
  }

  String _title(AppState s) {
    final h = DateTime.now().hour;
    final name = (s.me?.displayName ?? '').trim().split(RegExp(r'\s+')).first;
    final to = name.isEmpty || name.length > 12 ? '' : ', $name';
    return switch (tab) {
      1 => 'Your world',
      2 => 'Your lists',
      3 => 'Your friends',
      _ =>
        h < 5
            ? 'Late-night spots'
            : h < 12
            ? 'Morning$to'
            : h < 17
            ? 'Afternoon$to'
            : 'Evening$to',
    };
  }

  List<Widget> _savesTab(AppState s, List<Place> shown) {
    // from every save, so a filter you've chosen never disappears from under you
    final types = <String>{
      for (final p in s.places) p.type,
      ?typeFilter,
    }.toList()..sort();
    final filtered =
        s.filter != SaveFilter.all || typeFilter != null || cityFilter != null;
    if (s.places.isEmpty) {
      if (!s.loaded) {
        return [
          if (s.loadError == null)
            const SliverToBoxAdapter(child: AlbumGhost())
          else
            SliverToBoxAdapter(
              child: EmptyState(
                emoji: '📡',
                title: "Can't reach Spotlist",
                body:
                    'Your saves are safe. They show up here as soon as you have a connection.',
                action: MainButton(
                  label: 'Try again',
                  icon: Icons.refresh_rounded,
                  expand: false,
                  onTap: s.refreshAll,
                ),
              ),
            ),
        ];
      }
      return [SliverToBoxAdapter(child: _FirstSave(onAdd: _openAddLink))];
    }
    return [
      // on the trip, or about to go: the plan is one tap away
      if (nextTrip(s.collections, DateTime.now(), within: 3) case final t?)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
            child: TripTicket(list: t, onTap: () => _openTrip(t)),
          ),
        )
      else if (s.showPasswordNudge)
        const SliverToBoxAdapter(child: _PasswordNudge()),

      SliverToBoxAdapter(
        child: SizedBox(
          height: 40 + wordsRoom(context, 16),
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 10),
            children: [
              if (cityFilter != null)
                _FilterChip(
                  label: cityFilter!.isEmpty ? 'Unknown' : cityFilter!,
                  icon: Icons.location_city_rounded,
                  selected: true,
                  color: brandDeep,
                  onTap: () => setState(() => cityFilter = null),
                  trailingClose: true,
                ),
              for (final f in SaveFilter.values)
                _FilterChip(
                  label: switch (f) {
                    SaveFilter.all => 'All',
                    SaveFilter.toTry => 'To try',
                    SaveFilter.liked => 'Liked',
                    SaveFilter.visited => 'Been',
                  },
                  icon: switch (f) {
                    SaveFilter.all => Icons.place_rounded,
                    SaveFilter.toTry => Icons.flag_rounded,
                    SaveFilter.liked => Icons.favorite_rounded,
                    SaveFilter.visited => Icons.check_circle_rounded,
                  },
                  color: switch (f) {
                    SaveFilter.all => ink,
                    SaveFilter.toTry => const Color(0xFF3F7199),
                    SaveFilter.liked => const Color(0xFFB8405F),
                    SaveFilter.visited => brandDeep,
                  },
                  selected: s.filter == f,
                  onTap: () => s.setFilter(f),
                ),
              if (s.places.length > 2)
                _FilterChip(
                  label: 'Pick for me',
                  icon: Icons.casino_rounded,
                  color: const Color(0xFF94691F),
                  selected: false,
                  onTap: () => _pickOne(shown),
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
      if (shown.isEmpty)
        SliverToBoxAdapter(
          child: EmptyState(
            emoji: switch (s.filter) {
              SaveFilter.toTry => '🎉',
              SaveFilter.liked => '💚',
              SaveFilter.visited => '👣',
              _ => '🫥',
            },
            title: switch (s.filter) {
              SaveFilter.toTry => 'Been to all of these',
              SaveFilter.liked => 'No favourites here yet',
              SaveFilter.visited => 'Nowhere ticked off yet',
              _ => 'Nothing matches',
            },
            body: switch (s.filter) {
              SaveFilter.toTry =>
                'New saves wait here until you tap Been there.',
              SaveFilter.liked =>
                'Tap the heart on a place you love and it shows up here.',
              SaveFilter.visited =>
                "When you've been somewhere, tap Been there and it gets a postmark.",
              _ => 'No saves match these filters.',
            },
            action: filtered
                ? SoftHug(
                    child: SoftButton(
                      label: 'Show everything',
                      icon: Icons.filter_alt_off_rounded,
                      height: 48,
                      onTap: _clearFilters,
                    ),
                  )
                : null,
          ),
        )
      else if (s.album)
        SliverLayoutBuilder(
          builder: (context, c) {
            const gap = 11.0;
            final columns = (c.crossAxisExtent / 150).round().clamp(2, 6);
            final n = bigText(context)
                ? math.max(2, columns - 1)
                : columns < 3 && c.crossAxisExtent > 340
                ? 3
                : columns;
            final w = (c.crossAxisExtent - 32 - gap * (n - 1)) / n;
            return SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: n,
                  crossAxisSpacing: gap,
                  mainAxisSpacing: 14,
                  mainAxisExtent: AlbumStamp.heightFor(context, w),
                ),
                itemCount: shown.length,
                itemBuilder: (_, i) => FadeSlideIn(
                  key: ValueKey('album-${shown[i].id}'),
                  index: i < 9 ? i : 0,
                  child: AlbumStamp(
                    place: shown[i],
                    onTap: () => _select(shown[i]),
                  ),
                ),
              ),
            );
          },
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
    s.setFilter(SaveFilter.all);
    setState(() {
      cityFilter = city;
      typeFilter = null;
      tab = 0;
    });
    _toTop();
    _raise(_mid);
    _fitTo(s.places.where((p) => p.city == city).toList());
  }

  void _openTrip(Collection list) {
    Haptics.tap();
    openPlan(context, list).then((_) {
      if (mounted) {
        context.read<AppState>().refreshCollections().catchError((_) {});
      }
    });
  }

  List<Widget> _listsTab(AppState s) {
    void open(Collection c) => Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => CollectionScreen(id: c.id)),
    ).then((_) => s.refreshCollections().catchError((_) {}));
    // lists with something in them first; a new empty one doesn't push your trips down
    final lists = [
      ...s.collections.where((c) => c.count > 0),
      ...s.collections.where((c) => c.count == 0),
    ];
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
          child: Row(
            children: [
              Expanded(
                child: MainButton(
                  label: 'New list',
                  icon: Icons.add_rounded,
                  height: 50,
                  onTap: () async {
                    final c = await showNewListDialog(context);
                    if (c != null && mounted) open(c);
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
      if (nextTrip(s.collections, DateTime.now(), within: 366) case final t?)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: TripTicket(list: t, onTap: () => _openTrip(t)),
          ),
        ),
      if (s.places.length >= 2)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: VotesStrip(polls: s.polls),
          ),
        ),
      if (lists.isEmpty)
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
        sliver: SliverGrid(
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 240,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            mainAxisExtent: 124 + math.min(wordsRoom(context, 66), 66 * 1.35),
          ),
          delegate: SliverChildListDelegate([
            for (final (i, c) in lists.indexed)
              FadeSlideIn(
                key: ValueKey('list-${c.id}'),
                index: i,
                child: CollectionCard(c: c, onTap: () => open(c)),
              ),
          ]),
        ),
      ),
    ];
  }
}

/// The first thing a new person sees: three empty stamps waiting for a picture, and one thing to do.
class _FirstSave extends StatelessWidget {
  final VoidCallback onAdd;
  const _FirstSave({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget blank(String emoji, double turn, double lift) => Transform.translate(
      offset: Offset(0, lift),
      child: Transform.rotate(
        angle: turn,
        child: Stamp(
          size: 74,
          elevation: 3,
          color: theme.colorScheme.surface,
          child: Text(
            emoji,
            textScaler: TextScaler.noScaling,
            style: const TextStyle(fontSize: 30),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 14, 28, 20),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FadeSlideIn(index: 1, child: blank('🍜', -0.12, 8)),
              const SizedBox(width: 2),
              FadeSlideIn(index: 3, child: blank('🏖️', 0.03, 0)),
              const SizedBox(width: 2),
              FadeSlideIn(index: 5, child: blank('☕', 0.14, 9)),
            ],
          ),
          const SizedBox(height: 26),
          Text(
            'Start your collection',
            textAlign: TextAlign.center,
            style: display(24),
          ),
          const SizedBox(height: 8),
          Text(
            'Share a reel, a TikTok or a Google Maps link to Spotlist, or paste one here. Every place in it becomes a stamp on your map.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: theme.hintColor,
              fontSize: 14.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 20),
          MainButton(
            label: 'Save your first link',
            icon: Icons.add_rounded,
            onTap: onAdd,
          ),
          const SizedBox(height: 6),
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
    );
  }
}

/// The bar along the bottom: four places to be, and the stamp in the middle that saves something new.
class HomeNav extends StatelessWidget {
  final int index;
  final List<int> badges;
  final bool busy; // a link is being read
  final ValueChanged<int> onTab;
  final VoidCallback onAdd;
  const HomeNav({
    super.key,
    required this.index,
    required this.badges,
    required this.busy,
    required this.onTab,
    required this.onAdd,
  });

  static double heightOf(BuildContext context) =>
      62 + MediaQuery.viewPaddingOf(context).bottom.clamp(8.0, 40.0);

  static const _items = [
    ('Saves', Icons.bookmark_outline_rounded, Icons.bookmark_rounded),
    ('Places', Icons.public_outlined, Icons.public_rounded),
    (
      'Lists',
      Icons.collections_bookmark_outlined,
      Icons.collections_bookmark_rounded,
    ),
    ('Friends', Icons.people_alt_outlined, Icons.people_alt_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Container(
      height: heightOf(context),
      padding: EdgeInsets.only(
        left: 6,
        right: 6,
        bottom: MediaQuery.viewPaddingOf(context).bottom.clamp(8.0, 40.0) - 6,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          top: BorderSide(
            color: dark
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.black.withValues(alpha: 0.06),
          ),
        ),
      ),
      child: Row(
        children: [
          _item(context, 0),
          _item(context, 1),
          SizedBox(
            width: 78,
            child: Center(
              child: _AddStamp(busy: busy, onTap: onAdd),
            ),
          ),
          _item(context, 2),
          _item(context, 3),
        ],
      ),
    );
  }

  Widget _item(BuildContext context, int i) {
    final theme = Theme.of(context);
    final (label, idle, active) = _items[i];
    final on = i == index;
    final c = on ? theme.colorScheme.primary : theme.hintColor;
    final badge = badges[i];
    return Expanded(
      child: Semantics(
        button: true,
        selected: on,
        label: badge > 0
            ? '$label, $badge ${badge == 1 ? 'request' : 'requests'}'
            : label,
        excludeSemantics: true,
        onTap: () => onTab(i),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTab(i),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Badge(
                isLabelVisible: badge > 0,
                label: Text('$badge', textScaler: TextScaler.noScaling),
                backgroundColor: const Color(0xFFB8405F),
                textColor: Colors.white,
                child: _Hop(
                  on: on,
                  child: Icon(on ? active : idle, size: 25, color: c),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                // a tab bar can't grow; the icons and the title above carry the meaning at big sizes
                textScaler: MediaQuery.textScalerOf(
                  context,
                ).clamp(maxScaleFactor: 1.3),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                  color: c,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A little hop when a tab is chosen.
class _Hop extends StatelessWidget {
  final bool on;
  final Widget child;
  const _Hop({required this.on, required this.child});
  @override
  Widget build(BuildContext context) => calm(context)
      ? child
      : TweenAnimationBuilder<double>(
          key: ValueKey(on),
          tween: Tween(begin: on ? 0 : 1, end: 1),
          duration: const Duration(milliseconds: 420),
          builder: (_, t, c) => Transform.translate(
            offset: Offset(0, -7 * _arc(t)),
            child: Transform.scale(scale: 1 + 0.12 * _arc(t), child: c),
          ),
          child: child,
        );
  static double _arc(double t) => 4 * t * (1 - t);
}

/// The save button: a mint stamp stuck to the bar, slightly crooked. It presses down like the real thing.
class _AddStamp extends StatelessWidget {
  final bool busy;
  final VoidCallback onTap;
  const _AddStamp({required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final fill = actionColor(context);
    final fg = inkOn(fill);
    return Pressable(
      onTap: onTap,
      label: 'Save a link',
      feel: Haptics.thud,
      scale: 0.86,
      child: SizedBox(
        width: 70,
        height: 56,
        child: Center(
          child: Stamp(
            size: 52,
            tilt: -5,
            elevation: 3,
            color: fill,
            frame: fg.withValues(alpha: 0.45),
            child: busy
                ? SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.6,
                      color: fg,
                    ),
                  )
                : Icon(Icons.add_rounded, color: fg, size: 30),
          ),
        ),
      ),
    );
  }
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
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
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
            CountUp(
              value: countries,
              style: style,
              text: (n) => '$n countries',
            ),
          ],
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
    final fg = selected ? inkOn(c) : theme.colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Pressable(
        onTap: onTap,
        selected: selected,
        label: trailingClose ? '$label, tap to clear' : label,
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
              // the country's own stamp
              paperStamp(
                c.flag,
                size: 56,
                ink: nameColor(c.country),
                tilt: stampTilt(c.country.hashCode & 0xffff, max: 5),
              ),
              const SizedBox(width: 14),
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
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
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
                            color: brandDeep,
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
  final VoidCallback? onTap, onClose;

  /// Tapping tries again rather than going somewhere.
  final bool again;
  const _Banner({
    required this.leading,
    required this.text,
    this.onTap,
    this.onClose,
    this.again = false,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: FadeSlideIn(
      offset: -10,
      child: Pressable(
        onTap: onTap,
        scale: 0.98,
        child: Panel(
          radius: BorderRadius.circular(18),
          padding: EdgeInsets.fromLTRB(14, 4, onClose == null ? 14 : 2, 4),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 11),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    text,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
              if (onClose != null)
                IconButton(
                  tooltip: 'Dismiss',
                  onPressed: onClose,
                  icon: Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: Theme.of(context).hintColor,
                  ),
                )
              else if (onTap != null)
                Icon(
                  again ? Icons.refresh_rounded : Icons.arrow_forward_rounded,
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
                        context.read<AppState>().googleReady
                            ? "Add Google or an email so a new phone doesn't mean starting over."
                            : "Add an email and password so a new phone doesn't mean starting over.",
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
      label: 'Ask about your spots',
      child: Container(
        height: 40,
        padding: const EdgeInsets.fromLTRB(5, 5, 13, 5),
        decoration: BoxDecoration(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AskSpark(size: 28),
            const SizedBox(width: 7),
            Text(
              'Ask',
              textScaler: MediaQuery.textScalerOf(
                context,
              ).clamp(maxScaleFactor: 1.3),
              style: display(14.5, weight: FontWeight.w800),
            ),
          ],
        ),
      ),
    );
  }
}
