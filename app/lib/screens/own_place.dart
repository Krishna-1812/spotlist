import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../haptics.dart';
import '../map_tiles.dart';
import '../models.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import '../widgets.dart';

/// A place that is on no map: grandma's house, a swimming spot, the stall without a name. They put the pin there,
/// name it, and it is a save like any other. Gives back the save.
Future<Place?> showOwnPlace(
  BuildContext context,
  LatLng at, {
  String name = '',
}) => showModalBottomSheet<Place>(
  context: context,
  isScrollControlled: true,
  barrierColor: mapFilm(context),
  builder: (_) => _OwnPlaceSheet(at: at, name: name),
);

/// Slide the map under the pin, then name the place.
Future<Place?> pinItYourself(
  BuildContext context, {
  LatLng? near,
  String name = '',
}) => Navigator.push<Place>(
  context,
  MaterialPageRoute(
    builder: (_) => PinPickerScreen(near: near, name: name),
  ),
);

class _OwnPlaceSheet extends StatefulWidget {
  final LatLng at;
  final String name;
  const _OwnPlaceSheet({required this.at, required this.name});
  @override
  State<_OwnPlaceSheet> createState() => _OwnPlaceSheetState();
}

class _OwnPlaceSheetState extends State<_OwnPlaceSheet> {
  late final _name = TextEditingController(text: widget.name);
  final _note = TextEditingController();
  String _type = 'other';
  ({String name, String address, String city})? _found;
  bool _looking = true, _saving = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  /// What the map says about this spot. Only a help: without it, the pin is just as good.
  Future<void> _look() async {
    try {
      final f = await context.read<AppState>().api.placeAt(
        widget.at.latitude,
        widget.at.longitude,
      );
      if (mounted) setState(() => _found = f);
    } catch (_) {}
    if (mounted) setState(() => _looking = false);
  }

  Future<void> _save() async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _saving = true);
    final p = await guard(
      context,
      () => context.read<AppState>().saveOwnPlace(
        name: _name.text.trim(),
        lat: widget.at.latitude,
        lng: widget.at.longitude,
        type: _type,
        note: _note.text.trim(),
      ),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (p == null) return;
    Haptics.celebrate();
    Navigator.pop(context, p);
  }

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final found = _found;
    final where = found == null
        ? ''
        : found.address.isNotEmpty
        ? found.address
        : found.city;
    final offer = found?.name ?? '';
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Stamp.type(
                    context,
                    type: _type,
                    emoji: placeEmoji[_type]!,
                    size: 54,
                    tilt: -4,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Your own place', style: display(24)),
                        const SizedBox(height: 3),
                        Text(
                          where.isNotEmpty
                              ? where
                              : _looking
                              ? 'Finding out where this is…'
                              : 'Pinned on the map',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: theme.hintColor,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                maxLength: 120,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  hintText: 'What do you call it?',
                  counterText: '',
                ),
              ),
              if (offer.isNotEmpty && _name.text.trim() != offer) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: ActionChip(
                    avatar: const Icon(Icons.place_rounded, size: 18),
                    label: Text(offer),
                    tooltip: 'Call it $offer',
                    onPressed: () {
                      Haptics.select();
                      setState(() => _name.text = offer);
                    },
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 7,
                runSpacing: 0, // each chip brings its own room to tap
                children: [
                  for (final t in placeTypes.keys)
                    ChoiceChip(
                      avatar: ExcludeSemantics(child: Text(placeEmoji[t]!)),
                      label: Text(placeTypes[t]!),
                      selected: t == _type,
                      showCheckmark: false,
                      onSelected: (_) {
                        Haptics.select();
                        setState(() => _type = t);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _note,
                maxLength: 2000,
                minLines: 1,
                maxLines: 4,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  hintText: 'A note, if you like',
                  counterText: '',
                ),
              ),
              const SizedBox(height: 18),
              MainButton(
                label: 'Put it on my map',
                icon: Icons.push_pin_rounded,
                busy: _saving,
                onTap: _name.text.trim().isEmpty ? null : _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PinPickerScreen extends StatefulWidget {
  final LatLng? near;
  final String name;
  const PinPickerScreen({super.key, this.near, this.name = ''});
  @override
  State<PinPickerScreen> createState() => _PinPickerScreenState();
}

class _PinPickerScreenState extends State<PinPickerScreen> {
  final _map = MapController();
  bool _moving = false;

  Future<void> _here() async {
    Haptics.thud();
    if (_map.camera.zoom < 11) {
      toast(context, 'Zoom in a little first, so the pin lands right');
      return;
    }
    final p = await showOwnPlace(
      context,
      _map.camera.center,
      name: widget.name,
    );
    if (p != null && mounted) Navigator.pop(context, p);
  }

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final near = widget.near;
    return Scaffold(
      appBar: AppBar(title: const Text('Where is it?')),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              alignment: Alignment.center,
              children: [
                FlutterMap(
                  mapController: _map,
                  options: MapOptions(
                    initialCenter: near ?? const LatLng(20.59, 78.96),
                    initialZoom: near == null ? 3.6 : 14,
                    minZoom: 2,
                    maxZoom: 19,
                    interactionOptions: const InteractionOptions(
                      flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                    ),
                    onMapEvent: (e) {
                      final moving = e is MapEventMoveStart
                          ? true
                          : e is MapEventMoveEnd ||
                                e is MapEventFlingAnimationEnd
                          ? false
                          : _moving;
                      if (moving != _moving) setState(() => _moving = moving);
                    },
                  ),
                  children: [spotTiles(context), const MapCredits()],
                ),
                // the pin's tip is the middle of the map; it lifts while the map slides under it
                IgnorePointer(
                  child: Transform.translate(
                    offset: const Offset(0, -33),
                    child: AnimatedSlide(
                      duration: const Duration(milliseconds: 160),
                      curve: Curves.easeOut,
                      offset: Offset(0, _moving ? -0.16 : 0),
                      child: MapStamp(
                        size: 58,
                        point: true,
                        lift: _moving ? 2.4 : 1.7,
                        color: actionColor(context),
                        child: Icon(
                          Icons.push_pin_rounded,
                          color: inkOn(actionColor(context)),
                          size: 28,
                        ),
                      ),
                    ),
                  ),
                ),
                IgnorePointer(
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: actionColor(context),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Slide the map until the pin stands on the spot.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Theme.of(context).hintColor,
                      height: 1.35,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  MainButton(
                    label: 'Put it here',
                    icon: Icons.check_rounded,
                    onTap: _here,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
