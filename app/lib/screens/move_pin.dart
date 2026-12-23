import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../haptics.dart';
import '../models.dart';
import '../state.dart';
import '../widgets.dart';
import 'search.dart';
import '../ui.dart';

/// "That's not the right spot": look the place up and move the save there. The name, note, photo and lists stay.
/// Returns the moved place.
Future<Place?> movePin(BuildContext context, Place p) => Navigator.push<Place>(
  context,
  MaterialPageRoute(builder: (_) => _MovePinScreen(place: p)),
);

class _MovePinScreen extends StatefulWidget {
  final Place place;
  const _MovePinScreen({required this.place});
  @override
  State<_MovePinScreen> createState() => _MovePinScreenState();
}

class _MovePinScreenState extends State<_MovePinScreen> {
  late final _q = TextEditingController(text: widget.place.name);
  late final _lookup = MapLookup(
    // no "near here" hint: near the wrong pin is the last place to look
    (q) => context.read<AppState>().api.searchNew(q),
  );
  SearchHit? _moving;

  @override
  void initState() {
    super.initState();
    afterFrame(() {
      if (mounted) _lookup.typed(_q.text);
    });
  }

  @override
  void dispose() {
    _lookup.dispose();
    _q.dispose();
    super.dispose();
  }

  Future<void> _pick(SearchHit h) async {
    if (_moving != null) return;
    setState(() => _moving = h);
    final p = await guard(
      context,
      () => context.read<AppState>().relocatePlace(widget.place, h),
    );
    if (!mounted) return;
    setState(() => _moving = null);
    if (p == null) return;
    Haptics.success();
    toast(context, 'Moved ${p.name}', kind: ToastKind.good);
    Navigator.pop(context, p);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Move this pin')),
    body: SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Text(
              'Find where ${widget.place.name} really is. Your note, picture and lists come along.',
              style: TextStyle(
                color: Theme.of(context).hintColor,
                fontSize: 14.5,
                height: 1.45,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _q,
              onChanged: _lookup.typed,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _lookup.now(),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
              decoration: const InputDecoration(
                hintText: 'Name and area, or an address',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: _lookup,
              builder: (context, _) => ListView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.only(bottom: 32),
                children: _lookup.tooShort
                    ? const []
                    : hitList(
                        context,
                        _lookup,
                        title: 'Is it one of these?',
                        actionLabel: 'Move',
                        busy: _moving,
                        onPick: _pick,
                      ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
