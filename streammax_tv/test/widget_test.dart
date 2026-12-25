import 'package:flutter_test/flutter_test.dart';
import 'package:streammax_tv/main.dart';

void main() {
  testWidgets('App loads', (WidgetTester tester) async {
    await tester.pumpWidget(const StreamMaxTvApp());
    expect(find.text('STREAMMAX'), findsWidgets);
  });
}
