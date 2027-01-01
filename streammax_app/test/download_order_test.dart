import 'package:flutter_test/flutter_test.dart';
import 'package:streammax_app/models/movie.dart';
import 'package:streammax_app/services/download_service.dart';

DownloadItem _item(int id, DownloadStatus status) => DownloadItem(
      movie: Movie(id: id, title: 'Movie $id', rating: 7.0, year: '2026'),
      status: status,
      isCompleted: status == DownloadStatus.completed,
    );

void main() {
  test('finding 292: active downloads on top, newest first', () {
    final items = [
      _item(1, DownloadStatus.completed),
      _item(2, DownloadStatus.downloading),
      _item(3, DownloadStatus.paused),
      _item(4, DownloadStatus.queued),
      _item(5, DownloadStatus.failed),
      _item(6, DownloadStatus.completed),
    ];

    final ordered = orderedDownloadsForDisplay(items);

    expect(ordered.map((item) => item.movie.id), [4, 2, 5, 3, 6, 1]);
    // Stored order is untouched.
    expect(items.map((item) => item.movie.id), [1, 2, 3, 4, 5, 6]);
  });

  test('finding 292: empty and single lists pass through', () {
    expect(orderedDownloadsForDisplay(const []), isEmpty);
    final single = [_item(9, DownloadStatus.completed)];
    expect(orderedDownloadsForDisplay(single).single.movie.id, 9);
  });
}
