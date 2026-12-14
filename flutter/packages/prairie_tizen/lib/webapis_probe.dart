// Throwaway probe (experiment/tizen-webapis-probe, never merged): checks
// whether a hidden EWK WebView inside the flutter-tizen app can reach
// Samsung's webapis (productinfo/avinfo) and what the web engine reports for
// codec / HDR support. Results are shown on screen (retail TVs block dlog)
// and printed as `prairie.webapis_probe: key=value`.
//
// Never reads or prints device identifiers (DUID, tizenId).

import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus_tizen/device_info_plus_tizen.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

Future<void> runWebapisProbe() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _ProbeApp());
}

class _ProbeApp extends StatefulWidget {
  const _ProbeApp();

  @override
  State<_ProbeApp> createState() => _ProbeAppState();
}

class _ProbeAppState extends State<_ProbeApp> {
  final List<String> _lines = <String>[];
  late final WebViewController _controller;
  bool _gotWebResult = false;

  void _add(String key, Object? value) {
    final line = '$key=$value';
    debugPrint('prairie.webapis_probe: $line');
    if (mounted) setState(() => _lines.add(line));
  }

  @override
  void initState() {
    super.initState();
    _native();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'Probe',
        onMessageReceived: (JavaScriptMessage msg) {
          _gotWebResult = true;
          try {
            final decoded = jsonDecode(msg.message) as Map<String, dynamic>;
            _add('web.${decoded['k']}', decoded['v']);
          } catch (_) {
            _add('web.raw', msg.message);
          }
        },
      )
      ..loadHtmlString(_probeHtml);
    Future<void>.delayed(const Duration(seconds: 15), () {
      if (!_gotWebResult) _add('web.timeout', 'no message from the WebView in 15 s');
    });
    // Retail TVs block dlog, so the lines also go to a collector on the dev PC.
    Future<void>.delayed(const Duration(seconds: 25), () => _report('t25'));
    Future<void>.delayed(const Duration(seconds: 60), () => _report('t60'));
  }

  static const String _collector = 'http://192.168.4.29:8199/probe';

  Future<void> _report(String tag) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await client.postUrl(Uri.parse('$_collector?tag=$tag'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(_lines));
      final res = await req.close();
      await res.drain<void>();
      _add('report.$tag', 'HTTP ${res.statusCode}');
    } catch (err) {
      _add('report.$tag', 'ERR $err');
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _native() async {
    try {
      final info = await DeviceInfoPluginTizen().tizenInfo;
      _add('native.modelName', info.modelName);
      _add('native.platformVersion', info.platformVersion);
      _add('native.screen', '${info.screenWidth}x${info.screenHeight}');
    } catch (err) {
      _add('native.error', err);
    }
    try {
      final dump = await const MethodChannel('org.prairieserver.prairie/probe')
          .invokeListMethod<String>('dump');
      for (final line in dump ?? const <String>[]) {
        final i = line.indexOf('=');
        _add('v2.${i < 0 ? line : line.substring(0, i)}', i < 0 ? '' : line.substring(i + 1));
      }
    } catch (err) {
      _add('v2.error', err);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFF101010),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: DefaultTextStyle(
                  style: const TextStyle(color: Color(0xFFE0E0E0), fontSize: 15),
                  child: ListView(
                    reverse: true,
                    children: [
                      for (final line in _lines.reversed) Text(line),
                      const Text(
                        'Prairie webapis probe',
                        style: TextStyle(fontSize: 22, color: Color(0xFFFFFFFF)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(child: WebViewWidget(controller: _controller)),
          ],
        ),
      ),
    );
  }
}

const String _probeHtml = r'''
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<style>body{background:#202020;color:#ddd;font:14px sans-serif;margin:16px}</style>
</head><body><h3>WebView side</h3><pre id="out"></pre>
<script>
function send(k, v) {
  var s; try { s = typeof v === 'string' ? v : JSON.stringify(v); } catch (e) { s = String(v); }
  document.getElementById('out').textContent += k + '=' + s + '\n';
  try { Probe.postMessage(JSON.stringify({k: k, v: s})); } catch (e) {}
}
function guard(k, f) { try { send(k, f()); } catch (e) { send(k, 'ERR ' + (e && e.message ? e.message : e)); } }

guard('ua', function () { return navigator.userAgent; });
guard('screen', function () { return screen.width + 'x' + screen.height + ' dpr=' + window.devicePixelRatio; });
guard('mq.dynamicRangeHigh', function () { return matchMedia('(dynamic-range: high)').matches; });
guard('mq.videoDynamicRangeHigh', function () { return matchMedia('(video-dynamic-range: high)').matches; });
guard('typeof.webapis', function () { return typeof window.webapis; });
guard('typeof.tizen', function () { return typeof window.tizen; });
guard('typeof.MediaSource', function () { return typeof window.MediaSource; });

var types = {
  'h264.high': 'video/mp4; codecs="avc1.640028"',
  'h264.hi10p': 'video/mp4; codecs="avc1.6E0028"',
  'hevc.main': 'video/mp4; codecs="hvc1.1.6.L153.B0"',
  'hevc.main10': 'video/mp4; codecs="hvc1.2.4.L153.B0"',
  'dv.p5': 'video/mp4; codecs="dvh1.05.06"',
  'dv.p8': 'video/mp4; codecs="dvh1.08.06"',
  'av1.8bit': 'video/mp4; codecs="av01.0.08M.08"',
  'av1.10bit': 'video/mp4; codecs="av01.0.13M.10"',
  'vp9.p0': 'video/webm; codecs="vp09.00.40.08"',
  'vp9.p2': 'video/webm; codecs="vp09.02.40.10"',
  'aac': 'audio/mp4; codecs="mp4a.40.2"',
  'ac3': 'audio/mp4; codecs="ac-3"',
  'eac3': 'audio/mp4; codecs="ec-3"',
  'ac4': 'audio/mp4; codecs="ac-4"',
  'dts': 'audio/mp4; codecs="dtsc"',
  'dtsx': 'audio/mp4; codecs="dtsx"',
  'truehd': 'audio/mp4; codecs="mlpa"',
  'flac': 'audio/mp4; codecs="fLaC"',
  'opus': 'audio/mp4; codecs="Opus"'
};
var v = document.createElement('video');
Object.keys(types).forEach(function (k) {
  guard('codec.' + k, function () {
    var mse = window.MediaSource && MediaSource.isTypeSupported ? MediaSource.isTypeSupported(types[k]) : 'n/a';
    return 'canPlay=' + (v.canPlayType(types[k]) || '""') + ' mse=' + mse;
  });
});

function decodingInfo(k, cfg) {
  try {
    if (!navigator.mediaCapabilities) { send('mc.' + k, 'n/a'); return; }
    navigator.mediaCapabilities.decodingInfo(cfg).then(function (r) {
      send('mc.' + k, 'supported=' + r.supported + ' smooth=' + r.smooth + ' efficient=' + r.powerEfficient);
    }, function (e) { send('mc.' + k, 'ERR ' + e); });
  } catch (e) { send('mc.' + k, 'ERR ' + e); }
}
decodingInfo('hevc.main10.pq', {type: 'media-source', video: {contentType: types['hevc.main10'], width: 3840, height: 2160, bitrate: 20000000, framerate: 24, transferFunction: 'pq', colorGamut: 'rec2020'}});
decodingInfo('h264.hi10p', {type: 'media-source', video: {contentType: types['h264.hi10p'], width: 1920, height: 1080, bitrate: 8000000, framerate: 24}});
decodingInfo('av1.10bit.pq', {type: 'media-source', video: {contentType: types['av1.10bit'], width: 3840, height: 2160, bitrate: 20000000, framerate: 24, transferFunction: 'pq', colorGamut: 'rec2020'}});

function callWebapis() {
  var w = window.webapis;
  if (!w) { send('webapis', 'absent'); return; }
  send('webapis.keys', Object.keys(w).join(','));
  var pi = w.productinfo;
  if (pi) {
    ['getVersion', 'getFirmware', 'getModelCode', 'getRealModel', 'isUdPanelSupported',
     'is8KPanelSupported', 'isUHDAModel', 'isWallModel'].forEach(function (f) {
      guard('productinfo.' + f, function () { return typeof pi[f] === 'function' ? pi[f]() : 'missing'; });
    });
  } else { send('productinfo', 'absent'); }
  var av = w.avinfo;
  if (av) {
    ['getVersion', 'isHdrTvSupport', 'getDolbyDigitalCompMode'].forEach(function (f) {
      guard('avinfo.' + f, function () { return typeof av[f] === 'function' ? av[f]() : 'missing'; });
    });
  } else { send('avinfo', 'absent'); }
  guard('typeof.avplay', function () { return typeof w.avplay; });
}

// webapis.js is injected for web apps via the $WEBAPIS alias. These are
// guesses for a native app's WebView; each reports load/error.
var candidates = [
  '$WEBAPIS/webapis/webapis.js',
  'file:///usr/share/wrt-plugins/webapis/webapis.js',
  'file:///usr/lib/webapis/webapis.js',
  'file:///opt/usr/apps/webapis/webapis.js'
];
var i = 0;
function next() {
  if (window.webapis) { send('webapis.loadedFrom', i === 0 ? 'already present' : candidates[i - 1]); callWebapis(); send('done', true); return; }
  if (i >= candidates.length) { callWebapis(); send('done', true); return; }
  var src = candidates[i++];
  var s = document.createElement('script');
  s.src = src;
  s.onload = function () { send('load.' + src, 'ok webapis=' + typeof window.webapis); next(); };
  s.onerror = function () { send('load.' + src, 'error'); next(); };
  document.head.appendChild(s);
}
next();
</script></body></html>
''';
