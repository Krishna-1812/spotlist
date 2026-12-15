import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/models.dart';

void main() {
  test('nothing usable from the server means OpenStreetMap', () {
    expect(MapStyle.fromJson(null), MapStyle.osm);
    expect(MapStyle.fromJson('tiles'), MapStyle.osm);
    expect(MapStyle.fromJson({'url': ''}), MapStyle.osm);
    expect(
      MapStyle.fromJson({'url': 'http://tiles.example.com/{z}/{x}/{y}.png'}),
      MapStyle.osm,
    );
    expect(
      MapStyle.fromJson({'url': 'https://tiles.example.com/map.png'}),
      MapStyle.osm,
    );
  });

  test('a styled provider, with and without a dark style', () {
    const light = 'https://tiles.example.com/light/{z}/{x}/{y}{r}.png?key=k';
    const dark = 'https://tiles.example.com/dark/{z}/{x}/{y}{r}.png?key=k';
    final one = MapStyle.fromJson({
      'url': light,
      'attribution': '  © Example  ',
      'styled': true,
    });
    expect(one.url, light);
    expect(one.darkUrl, light); // dark mode darkens the light style
    expect(one.attribution, '© Example');
    expect(one.styled, isTrue);
    expect(one.styledDark, isFalse);

    final both = MapStyle.fromJson({
      'url': light,
      'url_dark': dark,
      'attribution': '',
      'styled': true,
      'styled_dark': true,
    });
    expect(both.darkUrl, dark);
    expect(both.attribution, MapStyle.osm.attribution);
    expect(both.styledDark, isTrue);
    // what the app keeps between launches reads back the same
    expect(MapStyle.fromJson(both.toJson()), both);
  });

  test('Google tiles carry where to ask for the credit of the map in view', () {
    const tiles =
        'https://tile.googleapis.com/v1/2dtiles/{z}/{x}/{y}?session=s1&key=k';
    const viewport =
        'https://tile.googleapis.com/tile/v1/viewport?session=s1&key=k';
    final g = MapStyle.fromJson({
      'url': tiles,
      'url_dark': tiles.replaceFirst('s1', 's2'),
      'attribution': '© Google',
      'styled': true,
      'styled_dark': true,
      'provider': 'google',
      'viewport': viewport,
      'viewport_dark': viewport.replaceFirst('s1', 's2'),
    });
    expect(g.isGoogle, isTrue);
    expect(g.viewport, viewport);
    expect(g.viewportDark, contains('session=s2'));
    expect(MapStyle.fromJson(g.toJson()), g);

    // the map's bounds only ever go to Google itself
    final odd = MapStyle.fromJson({
      'url': tiles,
      'provider': 'google',
      'viewport': 'https://elsewhere.example.com/viewport?x=1',
    });
    expect(odd.viewport, isEmpty);
    expect(odd.viewportDark, isEmpty);
    expect(MapStyle.osm.isGoogle, isFalse);
  });

  test('live place details lay over what was saved, and only where given', () {
    final saved = Place(
      id: 1,
      name: 'Toit',
      type: 'bar',
      provider: 'google',
      phone: '080 1111 2222',
      note: 'the stout',
    );
    expect(LiveDetails.fromJson(null).isEmpty, isTrue);
    expect(
      LiveDetails.fromJson({'website': 'javascript:alert(1)'}).isEmpty,
      isTrue,
    );
    final live = LiveDetails.fromJson({
      'rating': 4.5,
      'rating_count': 812,
      'website': 'https://toit.in',
      'opening_hours': ['Monday: 12:00 – 11:30 PM'],
      'open_now': true,
    });
    final p = saved.withLive(live);
    expect(p.rating, 4.5);
    expect(p.ratingCount, 812);
    expect(p.website, 'https://toit.in');
    expect(
      p.phone,
      '080 1111 2222',
    ); // not in the live answer: the saved one stays
    expect(p.openingHours, ['Monday: 12:00 – 11:30 PM']);
    expect(p.note, 'the stout');
    expect(p.provider, 'google');
    expect(
      Place.fromJson({'id': 2, 'name': 'X', 'provider': 'osm'}).provider,
      'osm',
    );
  });
}
