import 'package:flutter_test/flutter_test.dart';
import 'package:streammax_tv/server_config.dart';

void main() {
  test('disabled and invalid slots skipped, valid slot merges', () {
    final config = TvServerConfig.tryParse(
      '{"version":11,"servers":[{"id":"x","kind":"embed","enabled":true,'
      '"status":"alive","orderEnglish":50,"orderHindi":50,'
      '"movieUrlTemplate":"https://example.com/movie/{tmdb}"}],'
      '"slots":['
      '{"slot":1,"enabled":false,'
      '"movieUrlTemplate":"https://example.com/movie/{tmdb}"},'
      '{"slot":2,"enabled":true,"displayOrder":2,"language":"hindi",'
      '"hindiSupport":true,'
      '"movieUrlTemplate":"https://example.org/movie/{tmdb}",'
      '"tvUrlTemplate":"https://example.org/tv/{tmdb}/{season}/{episode}"},'
      '{"slot":3,"enabled":true,"movieUrlTemplate":"not-a-url"}],'
      '"ads":{"tv":{"enabled":false,"autoDismissSeconds":12,'
      '"bannerAutoDismissSeconds":25,"bannerRepeatSeconds":90,'
      '"schedule":{"enabled":false,"adTimesMinutes":[20,70],'
      '"maxAdsPerSession":2,"autoDismissSeconds":9}},'
      '"mobile":{"schedule":{"enabled":true,'
      '"adTimesMinutes":[1],"maxAdsPerSession":1}}}}',
    );
    expect(config, isNotNull);
    expect(config!.slots.length, 3);
    expect(
      config.servers.where((s) => s.id.startsWith('slot-')).length,
      1,
    );
    expect(config.ads.scheduleEnabled, isFalse);
    expect(config.ads.scheduleAdTimesMinutes, [20, 70]);
    expect(config.ads.scheduleMaxAdsPerSession, 2);
    expect(config.ads.autoDismissSeconds, 12);
    expect(config.ads.bannerAutoDismissSeconds, 25);
    expect(config.ads.bannerRepeatSeconds, 90);
    expect(config.ads.scheduleAutoDismissSeconds, 9);
  });

  test('mobile schedule alone never enables TV schedule', () {
    final config = TvServerConfig.tryParse(
      '{"version":12,"servers":[{"id":"x","kind":"embed","enabled":true,'
      '"status":"alive","orderEnglish":50,"orderHindi":50,'
      '"movieUrlTemplate":"https://example.com/movie/{tmdb}"}],'
      '"ads":{"tv":{"enabled":true,"unitIds":'
      '{"banner":"ca-app-pub-123/456","interstitial":""}},'
      '"mobile":{"schedule":{"enabled":true,'
      '"adTimesMinutes":[1],"maxAdsPerSession":1}}}}',
    );
    expect(config, isNotNull);
    expect(config!.ads.scheduleEnabled, isFalse);
    expect(config.ads.scheduleOn, isFalse);
    expect(config.ads.autoDismissSeconds, 15);
  });
}
