import 'tv_capabilities.dart';

/// What a Samsung model code says about the panel.
///
/// Samsung TV model codes read `<region prefix><size><series><year letter>…`,
/// e.g. `QN55QN700BFXZA` = US (QN), 55", Neo QLED series QN700, 2022 (B).
/// Every Samsung 8K line uses a three-digit series starting with 7, 8 or 9
/// (`Q700T`/`Q800T`/`Q900R`/`Q950TS`, `QN700B`/`QN800A`/`QN900C`/`QN990C`);
/// 4K QLED and Neo QLED use two digits (`Q80T`, `QN90B`), and Crystal UHD
/// series start with `TU`/`AU`/`BU`/`CU`/`DU`/`U`, so they never match.
class SamsungModelInfo {
  const SamsungModelInfo({required this.is8K, this.series});

  final bool is8K;

  /// Series token, e.g. `QN700B`; null when the code didn't parse.
  final String? series;

  static const unknown = SamsungModelInfo(is8K: false);
}

final _modelCode = RegExp(r'^[A-Z]{2}(\d{2,3})([A-Z]{1,2}\d{2,3}[A-Z]?)');
final _series8K = RegExp(r'^QN?[789]\d{2}[A-Z]');

/// Parse a Tizen `modelName` (system_info `model_name`). Unknown or
/// non-Samsung strings return [SamsungModelInfo.unknown].
SamsungModelInfo parseSamsungModelCode(String? modelName) {
  final code = (modelName ?? '').trim().toUpperCase();
  final m = _modelCode.firstMatch(code);
  if (m == null) return SamsungModelInfo.unknown;
  final series = m.group(2)!;
  return SamsungModelInfo(is8K: _series8K.hasMatch(series), series: series);
}

/// Media support read from the TV's own web engine (a hidden WebView running
/// `canPlayType` / `MediaSource.isTypeSupported` / `mediaCapabilities`).
/// Null fields mean "not measured".
///
/// On a QN700B (Tizen 6.5) the WebView answers matched the native player:
/// HEVC Main10 + PQ and AV1 10-bit PQ decode at 2160p, AC3/EAC3 yes; DTS,
/// TrueHD and Dolby Vision no.
class TizenWebMediaSupport {
  const TizenWebMediaSupport({
    this.av1,
    this.hdr10,
    this.ac3,
    this.eac3,
    this.truehd,
    this.dts,
    this.dolbyVision,
    this.hdr10Plus,
    this.hlg,
    this.dolbyVision5,
    this.dolbyVision8,
    this.decode8K,
  });

  final bool? av1;
  final bool? hdr10;
  final bool? ac3;
  final bool? eac3;
  final bool? truehd;
  final bool? dts;

  /// Either Dolby Vision profile below; kept for older cached probe results.
  final bool? dolbyVision;

  /// HEVC Main10 PQ 2160p with SMPTE ST 2094-40 dynamic metadata.
  final bool? hdr10Plus;

  /// HEVC Main10 HLG 2160p.
  final bool? hlg;

  /// `dvh1.05.06` (profile 5) and `dvh1.08.06` (profile 8).
  final bool? dolbyVision5;
  final bool? dolbyVision8;

  /// HEVC Main10 at 7680x4320 (`mediaCapabilities`). Only ever lowers an
  /// 8K model to 2160p: a 4K panel that can decode 8K is not sent 8K.
  final bool? decode8K;

  /// Dolby Vision profiles measured as supported, ascending.
  List<int> get dolbyVisionProfiles => [if (dolbyVision5 == true) 5, if (dolbyVision8 == true) 8];

  static bool? _b(Object? v) => v is bool ? v : null;

  /// Reads the JSON the probe page posts. Unknown keys are ignored and
  /// non-boolean values count as "not measured".
  factory TizenWebMediaSupport.fromJson(Map<String, Object?> json) => TizenWebMediaSupport(
    av1: _b(json['av1']),
    hdr10: _b(json['hdr10']),
    ac3: _b(json['ac3']),
    eac3: _b(json['eac3']),
    truehd: _b(json['truehd']),
    dts: _b(json['dts']),
    dolbyVision: _b(json['dolbyVision']),
    hdr10Plus: _b(json['hdr10Plus']),
    hlg: _b(json['hlg']),
    dolbyVision5: _b(json['dolbyVision5']),
    dolbyVision8: _b(json['dolbyVision8']),
    decode8K: _b(json['decode8K']),
  );

  Map<String, Object?> toJson() => {
    'av1': av1,
    'hdr10': hdr10,
    'ac3': ac3,
    'eac3': eac3,
    'truehd': truehd,
    'dts': dts,
    'dolbyVision': dolbyVision,
    'hdr10Plus': hdr10Plus,
    'hlg': hlg,
    'dolbyVision5': dolbyVision5,
    'dolbyVision8': dolbyVision8,
    'decode8K': decode8K,
  };

  /// `av1=true hdr10=true …` for the capability log line (nulls left out).
  String describe() =>
      toJson().entries.where((e) => e.value != null).map((e) => '${e.key}=${e.value}').join(',');
}

/// Apply [web] on top of capabilities from [buildTizenCapabilities].
///
/// - AV1 follows the web engine both ways: some 2020 (Tizen 5.5) Crystal UHD
///   panels lack AV1 decode, which the version floor alone can't see.
/// - HDR follows the HEVC Main10 PQ 2160p `mediaCapabilities` answer.
/// - HDR10+, HLG and Dolby Vision profiles are advertised only on an
///   explicit yes (HDR10+ also needs HDR10); "not measured" stays off.
/// - An 8K model whose engine says it can't decode HEVC at 4320p drops to
///   2160p; "not measured" keeps the model's 4320p.
/// - AC3/EAC3 stay on: Samsung documents both for every model year, so a web
///   engine "no" is more likely a WebView gap than a real one.
/// - TrueHD and DTS are added only when the web engine says yes (Samsung
///   documents neither for 2020+ TVs).
TvPlaybackCapabilities applyTizenWebMediaSupport(TvPlaybackCapabilities caps, TizenWebMediaSupport? web) {
  if (web == null) return caps;
  final video = List<String>.from(caps.codecsVideo);
  if (web.av1 == true && !video.contains('av1')) video.add('av1');
  if (web.av1 == false) video.remove('av1');
  final audio = List<String>.from(caps.codecsAudio);
  if (web.truehd == true && !audio.contains('truehd')) audio.add('truehd');
  if (web.dts == true && !audio.contains('dts')) audio.add('dts');
  final hdr = web.hdr10 ?? caps.hdr;
  final maxResolution =
      caps.maxResolution == '4320p' && web.decode8K == false ? '2160p' : caps.maxResolution;
  return caps.copyWith(
    maxResolution: maxResolution,
    codecsVideo: video,
    codecsAudio: audio,
    hdr: hdr,
    hdr10Plus: hdr && web.hdr10Plus == true,
    hlg: web.hlg == true,
    dolbyVisionProfiles: web.dolbyVisionProfiles,
  );
}
