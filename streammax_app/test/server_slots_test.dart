import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:streammax_app/services/server_config.dart';

String _config(List<Object?> slots) => json.encode({
      'version': 10,
      'slots': slots,
      'servers': [
        {
          'id': 'existing-one',
          'label': 'HD Server',
          'kind': 'embed',
          'enabled': true,
          'status': 'alive',
          'orderEnglish': 40,
          'orderHindi': 200,
          'movieUrlTemplate': 'https://example.org/movie/{tmdb}',
        },
      ],
    });

Map<String, Object?> _slot({
  int slot = 1,
  bool enabled = true,
  String movie = 'https://example.com/movie/{tmdb}',
  String tv = '',
  String language = 'english',
  bool hindiSupport = false,
  String idType = 'tmdb',
}) =>
    {
      'slot': slot,
      'name': 'My Server',
      'provider': 'mine',
      'domain': 'example.com',
      'movieUrlTemplate': movie,
      'tvUrlTemplate': tv,
      'idType': idType,
      'enabled': enabled,
      'displayOrder': slot,
      'language': language,
      'hindiSupport': hindiSupport,
      'ads': {'hasAds': false, 'note': ''},
    };

void main() {
  group('generic top 10 slots', () {
    test('disabled empty slots do not appear, existing preserved', () {
      final c = ServerConfig.tryParse(_config([_slot(enabled: false, movie: '')]));
      expect(c, isNotNull);
      expect(c!.byId('slot-1'), isNull);
      expect(c.byId('existing-one'), isNotNull);
      expect(c.slots.length, 1);
    });

    test('enabled valid slot merges and builds movie url', () {
      final c = ServerConfig.tryParse(_config([_slot()]))!;
      final e = c.byId('slot-1')!;
      expect(e.isVisible, isTrue);
      expect(e.buildUrl(tmdbId: 42), 'https://example.com/movie/42');
      // Missing TV pattern = TV unsupported, no crash.
      expect(e.buildUrl(tmdbId: 42, isTv: true), isNull);
    });

    test('tv pattern and hindi flag', () {
      final c = ServerConfig.tryParse(_config([
        _slot(tv: 'https://example.com/tv/{tmdb}/{season}/{episode}',
            language: 'both', hindiSupport: true),
      ]))!;
      final e = c.byId('slot-1')!;
      expect(e.buildUrl(tmdbId: 7, isTv: true, season: 2, episode: 3),
          'https://example.com/tv/7/2/3');
      expect(e.inCategory(hindi: true), isTrue);
      expect(e.inCategory(hindi: false), isTrue);
    });

    test('invalid pattern skipped, config survives', () {
      final c = ServerConfig.tryParse(
          _config([_slot(movie: 'not a url'), _slot(slot: 11)]))!;
      expect(c.byId('slot-1'), isNull);
      expect(c.byId('existing-one'), isNotNull);
    });

    test('imdb id type requires imdb placeholder', () {
      final bad = ServerConfig.tryParse(_config([_slot(idType: 'imdb')]))!;
      expect(bad.byId('slot-1'), isNull);
      final good = ServerConfig.tryParse(_config([
        _slot(idType: 'imdb', movie: 'https://example.com/m/{imdb}'),
      ]))!;
      expect(good.byId('slot-1')!.buildUrl(tmdbId: 1, imdbId: 'tt123'),
          'https://example.com/m/tt123');
    });

    test('slots 6 to 10 are accepted, slot 11 is not', () {
      final c = ServerConfig.tryParse(_config([
        for (var n = 6; n <= 11; n++) _slot(slot: n),
      ]))!;
      expect(c.slots.map((e) => e.slot), [6, 7, 8, 9, 10]);
      expect(c.byId('slot-10'), isNotNull);
      expect(c.byId('slot-11'), isNull);
    });

    test('malformed slots never crash parse', () {
      final c = ServerConfig.tryParse(_config(['junk', 42, null]))!;
      expect(c.slots, isEmpty);
      expect(c.byId('existing-one'), isNotNull);
    });
  });
}
