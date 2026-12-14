import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';

void main() {
  group('isEarlyCompletion', () {
    test('completion a second into a 23-minute episode is early', () {
      expect(isEarlyCompletion(1.5, 1380), isTrue);
    });

    test('completion inside the end window is the real end', () {
      expect(isEarlyCompletion(1370, 1380), isFalse);
      expect(isEarlyCompletion(1380, 1380), isFalse);
    });

    test('without a source runtime completion is trusted', () {
      expect(isEarlyCompletion(1.5, null), isFalse);
      expect(isEarlyCompletion(1.5, 0), isFalse);
    });

    test('a source shorter than the window never counts as early', () {
      expect(isEarlyCompletion(1, 10), isFalse);
    });

    test('the window is configurable', () {
      expect(isEarlyCompletion(1370, 1380, windowSeconds: 5), isTrue);
    });
  });
}
