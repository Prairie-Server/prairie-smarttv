import 'package:device_info_plus_tizen/device_info_plus_tizen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prairie_core/prairie_core.dart';

import 'platform/tv_device_name_tizen.dart';
import 'platform/videohole_video_backend.dart';
import 'platform/youtube_launcher_tizen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  TvPlaybackCapabilities caps = TvPlaybackCapabilities.defaults;
  try {
    final info = await DeviceInfoPluginTizen().tizenInfo;
    final rawVersion = info.platformVersion;
    final version = double.tryParse(rawVersion ?? '') ?? 0;
    caps = buildTizenCapabilities(
      tizenVersion: version,
      screenWidth: info.screenWidth,
      screenHeight: info.screenHeight,
      avplayAvailable: true,
    );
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
        },
        caps: caps,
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
        tvCapabilitiesProvider.overrideWithValue(caps),
        youTubeLauncherProvider.overrideWithValue(const TizenYouTubeLauncher()),
        clientIdentityProvider.overrideWithValue(
          ClientIdentity.smartTv(
            platformLabel: 'Tizen',
            devicePlatform: 'tizen',
            deviceName: deviceName,
          ),
        ),
      ],
      child: const PrairieApp(),
    ),
  );
}
