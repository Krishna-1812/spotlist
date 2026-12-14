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
}
