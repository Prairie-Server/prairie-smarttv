import 'package:device_info_plus_tizen/device_info_plus_tizen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prairie_core/prairie_core.dart';

import 'platform/tv_device_name_tizen.dart';
import 'platform/videohole_video_backend.dart';
import 'platform/web_media_probe_tizen.dart';
import 'platform/youtube_launcher_tizen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  TvPlaybackCapabilities caps = TvPlaybackCapabilities.defaults;
  TvPlaybackCapabilities liveCaps = caps;
  var firmware = '';
  try {
    final info = await DeviceInfoPluginTizen().tizenInfo;
    final rawVersion = info.platformVersion;
    final version = double.tryParse(rawVersion ?? '') ?? 0;
    final model = parseSamsungModelCode(info.modelName);
    firmware = '${rawVersion ?? ''}|${info.buildRelease ?? ''}';
    caps = buildTizenCapabilities(
      tizenVersion: version,
      screenWidth: info.screenWidth,
      screenHeight: info.screenHeight,
      avplayAvailable: true,
      uhd8K: model.is8K,
    );
    // Last launch's web-engine answer applies now; the probe host re-measures
    // after startup and updates the live capabilities.
    final cachedWeb = await readCachedWebMediaSupport(firmware);
    liveCaps = applyTizenWebMediaSupport(caps, cachedWeb);
    // tizenId is a device identifier: never log it.
    debugPrint(
      describeTvCapabilityProbe(
        platform: 'tizen',
        signals: {
          'modelName': info.modelName,
          'platformVersion': rawVersion,
          'parsedVersion': version,
          'buildRelease': info.buildRelease,
          'cpuArch': info.cpuArch,
          'physicalRamSize': info.physicalRamSize,
          'screen': '${info.screenWidth}x${info.screenHeight}',
          'series': model.series,
          'is8K': model.is8K,
          'cachedWeb': cachedWeb?.describe(),
        },
        caps: liveCaps,
      ),
    );
  } catch (err, stack) {
    // Probe failed (emulator / missing plugin) — keep defaults without AV1.
    // Logged (not swallowed) so a failed probe is distinguishable from a
    // genuinely AV1-incapable TV when diagnosing an unexpected transcode.
    debugPrint('prairie.tv_capabilities: capability probe failed — falling back to defaults (no AV1): $err\n$stack');
  }

  final deviceName = await readTizenDeviceName();

  runApp(
    ProviderScope(
      overrides: [
        videoBackendFactoryProvider.overrideWith(
          (ref) => ({bool enableDiagnostics = false}) => VideoholeVideoBackend(
            beaconClient: enableDiagnostics ? ref.read(apiClientProvider) : null,
            beaconSession: enableDiagnostics ? () => ref.read(sessionProvider) : null,
          ),
        ),
        tizenBaseCapabilitiesProvider.overrideWithValue(caps),
        tizenCapabilitiesProvider.overrideWith((ref) => liveCaps),
        tvCapabilitiesProvider.overrideWith((ref) => ref.watch(tizenCapabilitiesProvider)),
        youTubeLauncherProvider.overrideWithValue(const TizenYouTubeLauncher()),
        clientIdentityProvider.overrideWithValue(
          ClientIdentity.smartTv(
            platformLabel: 'Tizen',
            devicePlatform: 'tizen',
            deviceName: deviceName,
          ),
        ),
      ],
      child: TizenWebMediaProbeHost(firmware: firmware, child: const PrairieApp()),
    ),
  );
}
