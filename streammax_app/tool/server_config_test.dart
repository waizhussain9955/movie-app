// Standalone parser/order test for servers.json config.
// Run from streammax_app/:  dart tool/server_config_test.dart
// Exits non-zero on the first failed check.
import 'dart:convert';
import 'dart:io';

import '../lib/services/server_config.dart';

int _checks = 0;

void check(bool condition, String name) {
  _checks++;
  if (!condition) {
    stderr.writeln('FAIL: $name');
    exit(1);
  }
  stdout.writeln('ok: $name');
}

String ids(List<ServerConfigEntry> entries) =>
    entries.map((e) => e.id).join(',');

void main() {
  // Shipped servers.json parses and matches built-in defaults order.
  final shipped = File('../servers.json').readAsStringSync();
  final parsed = ServerConfig.tryParse(shipped);
  check(parsed != null, 'shipped servers.json parses');
  check(
    ids(parsed!.ordered(hindi: false)) ==
        'play4u,vidsrc-pk,vidrift,bingeapi,streamflix,vidlink,xpass,beamcube,vidfast,vidmeth,embedmaster,moviebox,vidly,vidcore,videasy,vidsrc-sh,vidup,apiplayer,nxsha,hdhub4u,netmirror,screenscape',
    'english fixed visible3 play4u,vidsrc-pk,vidrift then backup bingeapi,streamflix, disabled hidden',
  );
  check(
    ids(parsed.ordered(hindi: true)) ==
        'play4u,vidsrc-pk,vidrift,apiplayer,nxsha,hdhub4u,embedmaster,moviebox,netmirror,screenscape,vidcore,vidup,bingeapi,streamflix,vidlink,xpass,beamcube,vidfast,vidmeth,vidly,videasy,vidsrc-sh',
    'hindi fixed visible3 play4u,vidsrc-pk,vidrift then backup, english tail last',
  );
  // Built-in defaults are the offline fallback list; the shipped
  // config may hide dead servers the defaults still carry, so
  // only the visible-5 head must agree.
  check(ServerConfig.visibleCount(hindi: true) == 3, 'hindi visible 3');
  check(ServerConfig.visibleCount(hindi: false) == 3, 'english visible 3');
  check(
    ids(ServerConfig.defaults
            .ordered(hindi: true)
            .take(ServerConfig.visibleCount(hindi: true))
            .toList()) ==
        'play4u,vidsrc-pk,vidrift',
    'defaults hindi fixed 1 play4u 2 vidsrc-pk 3 vidrift',
  );
  check(
    ids(ServerConfig.defaults
            .ordered(hindi: false)
            .take(ServerConfig.visibleCount(hindi: false))
            .toList()) ==
        'play4u,vidsrc-pk,vidrift',
    'defaults english fixed 1 play4u 2 vidsrc-pk 3 vidrift (same teeno)',
  );
  check(
    parsed.byId('vidrift')!.healthStatusText ==
        'Availability not confirmed for this server',
    'B8 inconclusive health visible text',
  );
  check(parsed.byId('bingeapi')!.quality == 'Auto',
      'A12 blanket 1080p claim normalized to Auto');

  // URL templates fill exactly like the proven hardcoded URLs.
  check(
    parsed.byId('vidlink')!.buildUrl(tmdbId: 299534) ==
        'https://vidlink.pro/movie/299534?primaryColor=e50914',
    'vidlink movie url',
  );
  check(
    parsed
            .byId('vidlink')!
            .buildUrl(tmdbId: 1399, isTv: true, season: 1, episode: 1) ==
        'https://vidlink.pro/tv/1399/1/1?primaryColor=e50914',
    'vidlink tv url',
  );
  check(
    parsed.byId('vidfast')!.buildUrl(tmdbId: 657644) ==
        'https://player.vidfast.vc/movie/657644',
    'vidfast movie url',
  );
  check(
    parsed.byId('play4u')!.buildUrl(tmdbId: 299534, imdbId: 'tt4154796') ==
        'https://play4u.org/tt4154796',
    'play4u movie url',
  );
  check(
    parsed
            .byId('play4u')!
            .buildUrl(
              tmdbId: 1399,
              imdbId: 'tt0944947',
              isTv: true,
              season: 1,
              episode: 2,
            ) ==
        'https://play4u.org/series/tt0944947/s-01/ep-02',
    'play4u tv url zero-padded',
  );
  check(
    parsed.byId('play4u')!.buildUrl(tmdbId: 1) == null,
    'play4u without imdb is skipped, not broken url',
  );

  check(
    parsed.byId('nxsha')!.buildUrl(tmdbId: 657644) ==
        'https://web.nxsha.app/embed/movie/657644',
    'nxsha hindi movie url',
  );
  check(
    parsed
            .byId('2embed')!
            .buildUrl(tmdbId: 1399, isTv: true, season: 1, episode: 2) ==
        'https://www.2embed.cc/embedtv/1399?s=1&e=2',
    '2embed tv query url',
  );
  // Scorecard-disabled servers stay in the file but hidden.
  check(!parsed.isVisible('vidzee'), 'vidzee disabled by scorecard');
  check(!parsed.isVisible('vidsrc-cc'), 'vidsrc-cc disabled by scorecard');
  check(!parsed.isVisible('multiembed'), 'multiembed disabled by scorecard');
  // ScreenScape needs an IMDb id (query template), else skipped.
  check(
    parsed.byId('screenscape')!.buildUrl(tmdbId: 299534) == null,
    'screenscape without imdb is skipped',
  );
  check(
    parsed
            .byId('screenscape')!
            .buildUrl(tmdbId: 299534, imdbId: 'tt4154796') ==
        'https://screenscape.me/embed?type=movie&imdb=tt4154796',
    'screenscape movie url',
  );
  check(
    parsed
            .byId('screenscape')!
            .buildUrl(
              tmdbId: 1399,
              imdbId: 'tt0944947',
              isTv: true,
              season: 1,
              episode: 2,
            ) ==
        'https://screenscape.me/embed?type=tv&imdb=tt0944947&s=1&e=2',
    'screenscape tv url',
  );
  check(
    parsed.byId('bingeapi')!.buildUrl(tmdbId: 299534) ==
        'https://bingeapi.st/embed/movie/299534',
    'bingeapi movie url',
  );
  check(
    parsed
            .byId('multiembed')!
            .buildUrl(tmdbId: 1399, isTv: true, season: 1, episode: 2) ==
        'https://multiembed.mov/?video_id=1399&tmdb=1&s=1&e=2',
    'multiembed tv query url',
  );

  // Disabled / dead hide; slow pushes back.
  final edited = json.decode(shipped) as Map<String, dynamic>;
  for (final s in edited['servers'] as List) {
    final map = s as Map<String, dynamic>;
    if (map['id'] == 'vidfast') map['enabled'] = false;
    if (map['id'] == 'netmirror') map['status'] = 'dead';
    if (map['id'] == 'vidlink') {
      map['status'] = 'slow';
      map['consecutiveFailures'] = 2;
      map['lastLatencyMs'] = 9000;
    }
  }
  final editedParsed = ServerConfig.tryParse(json.encode(edited));
  check(editedParsed != null, 'edited config parses');
  check(!editedParsed!.isVisible('vidfast'), 'disabled hides server');
  check(!editedParsed.isVisible('netmirror'), 'dead hides server');
  check(
    ids(editedParsed.ordered(hindi: false)).indexOf('vidlink') >
        ids(editedParsed.ordered(hindi: false)).indexOf('xpass'),
    'slow vidlink pushed behind xpass in english order',
  );

  // Invalid inputs keep defaults (tryParse null).
  check(ServerConfig.tryParse('not json') == null, 'invalid json rejected');
  check(ServerConfig.tryParse('{}') == null, 'empty object rejected');
  check(
    ServerConfig.tryParse('{"servers": []}') == null,
    'empty server list rejected',
  );
  check(
    ServerConfig.tryParse(
          '{"servers": [{"id": "vidlink", "enabled": false}]}',
        ) ==
        null,
    'all-hidden config rejected',
  );

  // Unknown embed accepted (future backup by config alone),
  // unknown provider ignored, duplicate id first wins.
  final future = ServerConfig.tryParse(
    json.encode({
      'version': 2,
      'servers': [
        {
          'id': 'newbackup',
          'label': 'New Backup HD',
          'kind': 'embed',
          'orderEnglish': 5,
          'orderHindi': 5,
          'movieUrlTemplate': 'https://example.com/movie/{tmdb}',
          'tvUrlTemplate': 'https://example.com/tv/{tmdb}/{season}/{episode}',
        },
        {'id': 'mystery', 'kind': 'provider'},
        {'id': 'newbackup', 'label': 'Duplicate', 'kind': 'embed'},
        {'id': 'vidlink'},
      ],
    }),
  );
  check(future != null, 'future config parses');
  check(future!.byId('mystery') == null, 'unknown provider ignored');
  check(
    future.byId('newbackup')!.label == 'New Backup HD',
    'duplicate id first wins',
  );
  check(
    future.byId('vidlink')!.label == 'HD Server',
    'known id missing fields fall back to defaults',
  );
  check(
    future.ordered(hindi: false).first.id == 'newbackup',
    'new backup can be ordered first by config alone',
  );


  // Finding 56: a partial config backfills omitted known ids from
  // defaults instead of deleting them; explicit disable still hides.
  final partial = ServerConfig.tryParse(
    json.encode({
      'version': 1,
      'servers': [
        {'id': 'vidlink', 'status': 'dead'},
        {'id': 'vidfast'},
      ],
    }),
  );
  check(partial != null, 'partial config parses');
  check(!partial!.isVisible('vidlink'), 'explicit dead in partial hides');
  check(partial.isVisible('play4u'), 'omitted play4u backfilled visible');
  check(partial.isVisible('moviebox'), 'omitted moviebox backfilled');
  check(partial.isVisible('hdhub4u'), 'omitted hdhub4u backfilled');
  check(
    partial.servers.length == ServerConfig.defaults.servers.length,
    'partial config backfilled to full known list',
  );
  check(
    !partial.isVisible('vidzee'),
    'backfilled disabled-by-default stays hidden',
  );

  // Finding 56: one wrong-typed entry does not reject the config.
  final typo = ServerConfig.tryParse(
    json.encode({
      'version': 1,
      'servers': [
        {'id': 'vidlink', 'label': 123, 'status': 42, 'quality': true},
        {'id': 999},
        'not-a-map',
        {'id': 'play4u', 'labelHindi': 7},
      ],
    }),
  );
  check(typo != null, 'wrong-typed fields do not reject whole config');
  check(
    typo!.byId('vidlink')!.label == 'HD Server',
    'wrong-typed label falls back to default',
  );
  check(typo.isVisible('vidlink'), 'wrong-typed status falls back alive');
  check(typo.isVisible('play4u'), 'good entry after bad entries parses');

  // Finding 57: cache usability (age / app version / config version).
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  bool usable({
    int version = 4,
    int? savedAtMs,
    int? savedApp = 8,
    int currentApp = 8,
  }) => ServerConfig.isCacheUsable(
    cachedVersion: version,
    savedAtMs: savedAtMs ?? nowMs,
    savedAppVersionCode: savedApp,
    currentAppVersionCode: currentApp,
    nowMs: nowMs,
  );
  check(usable(), 'fresh same-version cache usable');
  check(
    !usable(savedAtMs: nowMs - const Duration(days: 8).inMilliseconds),
    'cache older than 7 days rejected',
  );
  check(
    usable(savedAtMs: nowMs - const Duration(days: 6).inMilliseconds),
    'cache within 7 days usable',
  );
  check(!usable(savedApp: 7), 'cache from older app version rejected');
  check(
    !ServerConfig.isCacheUsable(
      cachedVersion: 1,
      savedAtMs: null,
      savedAppVersionCode: null,
      currentAppVersionCode: 8,
      nowMs: nowMs,
    ),
    'legacy cache without metadata rejected',
  );
  check(!usable(version: 0), 'cache older than defaults version rejected');
  check(
    !usable(savedAtMs: nowMs + const Duration(days: 1).inMilliseconds),
    'future-dated cache rejected',
  );

  // Phase 3: backend block parses; empty workersUrl = GitHub-only,
  // mirror is the second source; junk URLs fall back safely.
  check(parsed.version == 6, 'shipped config version 6');
  check(parsed.backend.workersUrl.isEmpty, 'workersUrl empty = not deployed');
  check(
    parsed.backend.mirrorConfigUrl.contains('cdn.jsdelivr.net'),
    'mirror second source present',
  );
  final badBackend = ServerConfig.tryParse(json.encode({
    'version': 4,
    'backend': {
      'workersUrl': 'http://evil.example.com',
      'mirrorConfigUrl': 'not a url',
    },
    'servers': [
      {'id': 'vidlink'},
    ],
  }));
  check(badBackend!.backend.workersUrl.isEmpty,
      'non-https workersUrl rejected');
  check(badBackend.backend.mirrorConfigUrl.contains('jsdelivr'),
      'junk mirror falls back to default mirror');
  final goodBackend = ServerConfig.tryParse(json.encode({
    'version': 4,
    'backend': {'workersUrl': 'https://streammax-backend.example.workers.dev/'},
    'servers': [
      {'id': 'vidlink'},
    ],
  }));
  check(
    goodBackend!.backend.workersUrl ==
        'https://streammax-backend.example.workers.dev',
    'valid workersUrl accepted, trailing slash trimmed',
  );

  // Phase 3: health fields are used in ranking, not just stored.
  final health = ServerConfig.tryParse(json.encode({
    'version': 4,
    'servers': [
      {'id': 'bingeapi', 'status': 'slow', 'consecutiveFailures': 2, 'lastLatencyMs': 7000},
      {'id': 'streamflix'},
    ],
  }));
  check(health!.byId('bingeapi')!.healthPenalty == 12,
      'health penalty from failures + latency');
  check(
    health.ordered(hindi: false).first.id == 'play4u',
    'fixed visible number health se nahi badalta',
  );

  // Phase 4: local score reorders inside tier, tier lock holds:
  // a proven backup never jumps the visible 5.
  final scored = parsed.ordered(
    hindi: false,
    adjustments: const {
      'beamcube': 9,
      'vidfast': -9,
      'play4u': 9,
      'vidsrc-pk': -9,
    },
  );
  check(
      scored.first.id == 'play4u' &&
          scored[1].id == 'vidsrc-pk' &&
          scored[2].id == 'vidrift',
      'fixed visible 1-3 score se nahi badaltay');
  check(
    ids(scored).indexOf('vidfast') > ids(scored).indexOf('beamcube'),
    'proven backup stays behind fixed visible (tier lock)',
  );

  stdout.writeln('ALL $_checks CHECKS PASSED');
}
