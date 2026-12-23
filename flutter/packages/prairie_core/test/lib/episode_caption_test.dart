import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';
import 'package:prairie_core/src/lib/detail_metadata.dart';

void main() {
  test('an episode page names its series and number', () {
    ItemDetail detail(Map<String, dynamic> extra) =>
        ItemDetail.fromJson({'content_id': 'a', 'type': 'episode', 'title': 'Pilot', ...extra});
    expect(
      detailSourcesLine(detail({'series_title': 'Percy Jackson', 'season_number': 1, 'episode_number': 3})),
      'Percy Jackson · S1 · E3',
    );
    expect(detailSourcesLine(detail({})), 'Episode');
    expect(
      detailSourcesLine(detail({'type': 'movie', 'genres': ['Drama', 'Thriller', 'Crime']})),
      'Movie · Drama · Thriller',
    );
  });

  test('resolution badges cover 8K', () {
    expect(resolutionLabel('4320p'), '8K');
    expect(resolutionLabel('8K'), '8K');
    expect(resolutionLabel('2160p'), '4K');
    expect(resolutionLabel('1080p'), 'HD');
  });

  test('episode card caption reads "2. Title"', () {
    expect(episodeCardTitle(episodeNumber: 2, title: 'Pilot'), '2. Pilot');
    expect(episodeCardTitle(episodeNumber: 12, title: 'Episode 12'), 'Episode 12');
    expect(episodeCardTitle(episodeNumber: 2, title: ' '), 'Episode 2');
    expect(episodeCardTitle(title: 'Pilot'), 'Pilot');
    expect(episodeCardTitle(title: ''), 'Episode');
  });

  test('episode card meta line is air date and runtime', () {
    expect(episodeCardMeta(airDate: '2024-03-04', runtimeMinutes: 42), 'Mar 4, 2024 · 42m');
    expect(episodeCardMeta(runtimeMinutes: 65), '1h 5m');
    expect(episodeCardMeta(airDate: '2024-03-04'), 'Mar 4, 2024');
    expect(episodeCardMeta(), isNull);
  });

  test('episode card grows with enlarged text and never shrinks', () {
    expect(episodeCardHeight(1), 256);
    expect(episodeCardHeight(1.5), 305);
    expect(episodeCardHeight(0.8), 256);
  });
}
