import 'package:flutter_test/flutter_test.dart';
import 'package:streammax_app/services/ads_schedule_logic.dart';

void main() {
  bool due(int shown, int minutes) => AdsScheduleLogic.isDue(
        enabled: true,
        adTimesMinutes: const [20, 70],
        maxAdsPerSession: 2,
        shownThisSession: shown,
        elapsed: Duration(minutes: minutes),
      );

  test('first ad only at 20 minutes', () {
    expect(due(0, 19), isFalse);
    expect(due(0, 20), isTrue);
  });

  test('second ad only at 70 minutes, then cap', () {
    expect(due(1, 69), isFalse);
    expect(due(1, 70), isTrue);
    expect(due(2, 500), isFalse);
  });

  test('backend times sanitize and sort', () {
    expect(AdsScheduleLogic.sanitizeTimes([70, '20', -1, 70]), [20, 70]);
    expect(AdsScheduleLogic.sanitizeTimes('bad'), [20, 70]);
    expect(AdsScheduleLogic.sanitizeMax(2, 2), 2);
  });
}
