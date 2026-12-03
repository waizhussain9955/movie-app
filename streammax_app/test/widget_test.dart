import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:streammax_app/main.dart';
import 'package:streammax_app/models/movie.dart';
import 'package:streammax_app/widgets/home/top_latest_slider.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('StreamMax App loads safely without Firebase initialized', (WidgetTester tester) async {
    await tester.pumpWidget(const StreamMaxApp());
    // Must render without throwing [core/no-app] FirebaseException
    expect(find.byType(StreamMaxApp), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('TopLatestMoviesSlider renders Top 5 slides, indicators, and Play/Details callbacks', (WidgetTester tester) async {
    final slides = List.generate(
      5,
      (i) => Movie(
        id: 100 + i,
        title: 'Latest Movie ${i + 1}',
        rating: 8.0 + i * 0.1,
        year: '2026',
        releaseDate: '2026-10-0${5 - i}',
      ),
    );

    Movie? playedMovie;
    Movie? detailedMovie;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TopLatestMoviesSlider(
            movies: slides,
            onRetry: () {},
            onPlayNow: (m) => playedMovie = m,
            onDetails: (m) => detailedMovie = m,
          ),
        ),
      ),
    );

    expect(find.text('Latest Movie 1'), findsOneWidget);
    expect(find.text('TOP 1/5 LATEST'), findsOneWidget);

    await tester.tap(find.text('Play Now'));
    expect(playedMovie?.id, 100);

    await tester.tap(find.text('Details'));
    expect(detailedMovie?.id, 100);

    // Swipe horizontally to next slide
    await tester.fling(find.byType(PageView), const Offset(-500, 0), 800);
    await tester.pumpAndSettle();

    expect(find.text('Latest Movie 2'), findsOneWidget);
    expect(find.text('TOP 2/5 LATEST'), findsOneWidget);

    // Tap next arrow button to advance to Slide 3
    await tester.tap(find.byIcon(Icons.chevron_right_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Latest Movie 3'), findsOneWidget);
    expect(find.text('TOP 3/5 LATEST'), findsOneWidget);
  });
}
