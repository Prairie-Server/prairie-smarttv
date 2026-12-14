import 'package:flutter_test/flutter_test.dart';
import 'package:prairie_core/prairie_core.dart';

void main() {
  group('parseSamsungModelCode', () {
    test('detects the 2022 8K Neo QLED', () {
      final m = parseSamsungModelCode('QN55QN700BFXZA');
      expect(m.series, 'QN700B');
      expect(m.is8K, isTrue);
    });

    test('detects older 8K series', () {
      expect(parseSamsungModelCode('QN65Q900RBFXZA').is8K, isTrue);
      expect(parseSamsungModelCode('QN75Q950TSFXZA').is8K, isTrue);
      expect(parseSamsungModelCode('qn85qn900cfxza ').is8K, isTrue);
    });

    test('leaves 4K series alone', () {
      expect(parseSamsungModelCode('QN65QN90BAFXZA').is8K, isFalse);
      expect(parseSamsungModelCode('QN55Q80TAFXZA').is8K, isFalse);
      expect(parseSamsungModelCode('UN50TU7000FXZA').is8K, isFalse);
    });

    test('unknown or missing codes are not 8K', () {
      expect(parseSamsungModelCode(null).is8K, isFalse);
      expect(parseSamsungModelCode('').is8K, isFalse);
      expect(parseSamsungModelCode('emulator').is8K, isFalse);
    });
  });

  group('TizenWebMediaSupport', () {
    test('fromJson keeps booleans and drops other values', () {
      final w = TizenWebMediaSupport.fromJson({'av1': true, 'hdr10': 'yes', 'truehd': false});
      expect(w.av1, isTrue);
      expect(w.hdr10, isNull);
      expect(w.truehd, isFalse);
      expect(TizenWebMediaSupport.fromJson(w.toJson()).describe(), w.describe());
    });
  });

  group('applyTizenWebMediaSupport', () {
    final base = TvPlaybackCapabilities.defaults;

    test('null support leaves caps unchanged', () {
      expect(identical(applyTizenWebMediaSupport(base, null), base), isTrue);
    });

    test('adds AV1, TrueHD and DTS only when the engine says yes', () {
      final caps = applyTizenWebMediaSupport(
        base,
        TizenWebMediaSupport.fromJson({'av1': true, 'truehd': true, 'dts': false}),
      );
      expect(caps.codecsVideo, contains('av1'));
      expect(caps.codecsAudio, contains('truehd'));
      expect(caps.codecsAudio, isNot(contains('dts')));
    });

    test('removes AV1 when the engine says no', () {
      final withAv1 = applyTizenWebMediaSupport(base, TizenWebMediaSupport.fromJson({'av1': true}));
      final caps = applyTizenWebMediaSupport(withAv1, TizenWebMediaSupport.fromJson({'av1': false}));
      expect(caps.codecsVideo, isNot(contains('av1')));
    });

    test('hdr follows the engine when it answered, otherwise keeps the base', () {
      expect(applyTizenWebMediaSupport(base.copyWith(hdr: true), TizenWebMediaSupport.fromJson({'hdr10': false})).hdr,
          isFalse);
      expect(applyTizenWebMediaSupport(base.copyWith(hdr: true), TizenWebMediaSupport.fromJson({})).hdr, isTrue);
    });

    test('HDR10+, HLG and Dolby Vision stay off unless measured', () {
      final caps = applyTizenWebMediaSupport(base, TizenWebMediaSupport.fromJson({'hdr10': true}));
      expect(caps.hdr10Plus, isFalse);
      expect(caps.hlg, isFalse);
      expect(caps.dolbyVisionProfiles, isEmpty);
    });

    test('advertises measured HDR10+, HLG and Dolby Vision profiles', () {
      final caps = applyTizenWebMediaSupport(
        base,
        TizenWebMediaSupport.fromJson(
          {'hdr10': true, 'hdr10Plus': true, 'hlg': true, 'dolbyVision5': false, 'dolbyVision8': true},
        ),
      );
      expect(caps.hdr10Plus, isTrue);
      expect(caps.hlg, isTrue);
      expect(caps.dolbyVisionProfiles, [8]);
    });

    test('HDR10+ needs HDR10', () {
      final caps = applyTizenWebMediaSupport(
        base.copyWith(hdr: true),
        TizenWebMediaSupport.fromJson({'hdr10': false, 'hdr10Plus': true}),
      );
      expect(caps.hdr10Plus, isFalse);
    });

    test('new probe keys round-trip through the cache JSON', () {
      const web = TizenWebMediaSupport(hdr10Plus: true, hlg: false, dolbyVision5: true, dolbyVision8: false);
      final back = TizenWebMediaSupport.fromJson(web.toJson());
      expect(back.hdr10Plus, isTrue);
      expect(back.hlg, isFalse);
      expect(back.dolbyVisionProfiles, [5]);
    });

    test('an 8K model drops to 2160p only when 8K decode is measured as unsupported', () {
      final base = TvPlaybackCapabilities.defaults.copyWith(maxResolution: '4320p');
      expect(applyTizenWebMediaSupport(base, const TizenWebMediaSupport(decode8K: false)).maxResolution, '2160p');
      expect(applyTizenWebMediaSupport(base, const TizenWebMediaSupport(decode8K: true)).maxResolution, '4320p');
      expect(applyTizenWebMediaSupport(base, const TizenWebMediaSupport()).maxResolution, '4320p');
    });

    test('8K decode never raises a 4K model', () {
      final caps = applyTizenWebMediaSupport(
        TvPlaybackCapabilities.defaults,
        const TizenWebMediaSupport(decode8K: true),
      );
      expect(caps.maxResolution, '2160p');
      expect(TizenWebMediaSupport.fromJson(const {'decode8K': true}).decode8K, isTrue);
    });

    test('never removes AC-3 or E-AC-3', () {
      final caps = applyTizenWebMediaSupport(base, TizenWebMediaSupport.fromJson({'ac3': false, 'eac3': false}));
      for (final c in base.codecsAudio) {
        expect(caps.codecsAudio, contains(c));
      }
    });
  });
}
