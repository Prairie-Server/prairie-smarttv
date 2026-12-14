import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prairie_core/prairie_core.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

const _cacheKey = 'prairie.tizen.web_media_support';

/// Capabilities as probed natively, before any web-engine answer. The host
/// re-applies each fresh [TizenWebMediaSupport] to this base.
final tizenBaseCapabilitiesProvider = Provider<TvPlaybackCapabilities>(
  (ref) => TvPlaybackCapabilities.defaults,
);

/// The live Tizen capabilities: base plus the latest web-engine answer.
/// `tvCapabilitiesProvider` is overridden to watch this.
final tizenCapabilitiesProvider = StateProvider<TvPlaybackCapabilities>(
  (ref) => ref.watch(tizenBaseCapabilitiesProvider),
);

/// Last stored answer, if it was measured on this firmware ([firmware] is
/// platform version + build release, so an update re-measures).
Future<TizenWebMediaSupport?> readCachedWebMediaSupport(String firmware) async {
  try {
    final raw = (await SharedPreferences.getInstance()).getString(_cacheKey);
    if (raw == null) return null;
    final json = jsonDecode(raw) as Map<String, Object?>;
    if (json['firmware'] != firmware) return null;
    return TizenWebMediaSupport.fromJson(json);
  } catch (_) {
    return null;
  }
}

Future<void> _storeWebMediaSupport(String firmware, TizenWebMediaSupport support) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_cacheKey, jsonEncode({...support.toJson(), 'firmware': firmware}));
}

/// Runs a 1×1, unfocusable WebView once per launch, asks the TV's web engine
/// what it decodes, stores the answer and updates [tizenCapabilitiesProvider].
/// The WebView is removed as soon as it answers or after 20 s.
class TizenWebMediaProbeHost extends ConsumerStatefulWidget {
  const TizenWebMediaProbeHost({super.key, required this.firmware, required this.child});

  final String firmware;
  final Widget child;

  @override
  ConsumerState<TizenWebMediaProbeHost> createState() => _TizenWebMediaProbeHostState();
}

class _TizenWebMediaProbeHostState extends ConsumerState<TizenWebMediaProbeHost> {
  WebViewController? _controller;
  Timer? _timeout;

  @override
  void initState() {
    super.initState();
    try {
      _controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..addJavaScriptChannel('PrairieProbe', onMessageReceived: (msg) => _onResult(msg.message))
        ..loadHtmlString(_probeHtml);
      _timeout = Timer(const Duration(seconds: 20), () {
        debugPrint('prairie.tv_capabilities: web media probe timed out; keeping native capabilities');
        _finish();
      });
    } catch (err) {
      debugPrint('prairie.tv_capabilities: web media probe unavailable: $err');
      _controller = null;
    }
  }

  void _onResult(String message) {
    if (_controller == null) return;
    try {
      final support = TizenWebMediaSupport.fromJson(jsonDecode(message) as Map<String, Object?>);
      final caps = applyTizenWebMediaSupport(ref.read(tizenBaseCapabilitiesProvider), support);
      ref.read(tizenCapabilitiesProvider.notifier).state = caps;
      unawaited(_storeWebMediaSupport(widget.firmware, support));
      debugPrint(
        describeTvCapabilityProbe(platform: 'tizen', signals: {'web': support.describe()}, caps: caps),
      );
    } catch (err) {
      debugPrint('prairie.tv_capabilities: bad web media probe result: $err');
    }
    _finish();
  }

  void _finish() {
    _timeout?.cancel();
    if (mounted && _controller != null) setState(() => _controller = null);
  }

  @override
  void dispose() {
    _timeout?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    // Same tree shape before and after the probe: swapping only the WebView
    // slot keeps the app subtree (navigation, playback) mounted.
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: [
          Positioned.fill(child: widget.child),
          Positioned(
            left: 0,
            top: 0,
            width: 1,
            height: 1,
            child: controller == null
                ? const SizedBox.shrink()
                : ExcludeFocus(child: IgnorePointer(child: WebViewWidget(controller: controller))),
          ),
        ],
      ),
    );
  }
}

/// Posts one JSON object of booleans to `PrairieProbe`. `mediaCapabilities`
/// (2160p; HDR10 asks for HEVC Main10 with PQ/BT.2020, HDR10+ adds ST 2094-40
/// metadata, HLG swaps the transfer) wins over `canPlayType` when present. An
/// engine that rejects an unknown dictionary value answers null (not measured).
const String _probeHtml = r'''
<!DOCTYPE html><html><head><meta charset="utf-8"></head><body><script>
(function () {
  var v = document.createElement('video');
  function can(t) {
    try {
      if (window.MediaSource && MediaSource.isTypeSupported && MediaSource.isTypeSupported(t)) return true;
      return v.canPlayType(t) !== '';
    } catch (e) { return null; }
  }
  function decode(cfg) {
    try {
      if (!navigator.mediaCapabilities) return Promise.resolve(null);
      return navigator.mediaCapabilities.decodingInfo({type: 'media-source', video: cfg})
        .then(function (r) { return r.supported === true; }, function () { return null; });
    } catch (e) { return Promise.resolve(null); }
  }
  var hevc10 = 'video/mp4; codecs="hvc1.2.4.L153.B0"';
  var av1 = 'video/mp4; codecs="av01.0.13M.10"';
  var uhd = {width: 3840, height: 2160, bitrate: 20000000, framerate: 24};
  function hdr(t, tf, meta) {
    var c = {contentType: t, transferFunction: tf, colorGamut: 'rec2020'};
    if (meta) c.hdrMetadataType = meta;
    for (var k in uhd) c[k] = uhd[k];
    return c;
  }
  var dv5 = can('video/mp4; codecs="dvh1.05.06"');
  var dv8 = can('video/mp4; codecs="dvh1.08.06"');
  var out = {
    ac3: can('audio/mp4; codecs="ac-3"'),
    eac3: can('audio/mp4; codecs="ec-3"'),
    truehd: can('audio/mp4; codecs="mlpa"'),
    dts: can('audio/mp4; codecs="dtsc"') || can('audio/mp4; codecs="dtse"') || can('audio/mp4; codecs="dtsx"'),
    dolbyVision: dv5 || dv8,
    dolbyVision5: dv5,
    dolbyVision8: dv8
  };
  var av1Uhd = {contentType: av1}; for (var k in uhd) av1Uhd[k] = uhd[k];
  // HEVC Main10 level 6.1 at 8K; only consulted on 8K models.
  var hevc8k = {contentType: 'video/mp4; codecs="hvc1.2.4.L183.B0"', width: 7680, height: 4320, bitrate: 80000000, framerate: 24};
  Promise.all([
    decode(hdr(hevc10, 'pq')), decode(av1Uhd),
    decode(hdr(hevc10, 'pq', 'smpteSt2094-40')), decode(hdr(hevc10, 'hlg')),
    decode(hevc8k)
  ]).then(function (r) {
    // Main10 alone does not prove HDR: no mediaCapabilities answer keeps the native flag.
    out.hdr10 = r[0];
    out.hdr10Plus = r[2];
    out.hlg = r[3];
    out.decode8K = r[4];
    // A 2160p "no" can still mean 1080p AV1 works, so fall back to canPlayType.
    out.av1 = r[1] === true ? true : (can(av1) || can('video/mp4; codecs="av01.0.08M.08"'));
    PrairieProbe.postMessage(JSON.stringify(out));
  });
})();
</script></body></html>
''';
