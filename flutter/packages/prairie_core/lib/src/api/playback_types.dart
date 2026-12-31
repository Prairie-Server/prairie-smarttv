import 'dart:math';

import '../models/watch_detail.dart';

/// Mirrors `PlayMethod`/`ForcedPlayMethod` from src/platform/types.ts.
enum PlayMethod { direct, remux, transcode }

/// Conservative TV capability advertisement for foundation playback. Mirrors
/// `DEFAULT_TV_CAPABILITIES` from src/player/types.ts.
class TvCapabilities {
  static const codecsVideo = ['h264', 'hevc'];
  static const codecsAudio = ['aac', 'ac3', 'eac3', 'mp3'];
  static const containers = ['mp4', 'mpegts', 'hls', 'mkv'];
  static const maxResolution = '2160p';
  static const hdr = true;
  static const maxAudioChannels = 6;
}

/// Mirrors the playback-v3 start contract (`POST /api/v2/playback/start`).

class BuildPlaybackStartInput {
  const BuildPlaybackStartInput({
    required this.fileId,
    required this.profileId,
    this.forcedPlayMethod,
    this.startPosition,
    this.codecsVideo,
    this.codecsAudio,
    this.containers,
    this.maxResolution,
    this.hdr,
    this.hdr10Plus = false,
    this.hlg = false,
    this.dolbyVisionProfiles = const <int>[],
    this.maxAudioChannels,
    this.audioTrackIndex,
    this.playbackAttemptId,
    this.allowAlternateVersions = true,
    this.devicePlatform = 'smarttv',
    this.appVersion = '1.0.0',
    this.appBuild = '',
    this.appChannel = 'release',
  });

  final int fileId;
  final String profileId;
  final PlayMethod? forcedPlayMethod;
  final double? startPosition;
  final List<String>? codecsVideo;
  final List<String>? codecsAudio;
  final List<String>? containers;
  final String? maxResolution;
  final bool? hdr;

  /// HDR formats beyond HDR10, as measured on the device. Off by default, so
  /// a client that never measured them keeps the server on HDR10/SDR.
  final bool hdr10Plus;
  final bool hlg;
  final List<int> dolbyVisionProfiles;
  final int? maxAudioChannels;

  /// Source audio stream ordinal to play; null lets the server choose.
  final int? audioTrackIndex;

  /// Stable identity for retrying one playback start. Generated when omitted.
  final String? playbackAttemptId;

  /// False in a Watch Party: everyone plays the exact file the room picked.
  final bool allowAlternateVersions;
  final String devicePlatform;
  final String appVersion;
  final String appBuild;
  final String appChannel;
}

String _newPlaybackAttemptId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}


/// Mirrors `buildPlaybackStartRequest`: builds the playback start body (see
/// `startPlayback`, which adapts it for /api/v2).
Map<String, dynamic> buildPlaybackStartRequest(BuildPlaybackStartInput input) {
  final videoCodecs = input.codecsVideo ?? TvCapabilities.codecsVideo;
  final audioCodecs = input.codecsAudio ?? TvCapabilities.codecsAudio;
  final containers = input.containers ?? TvCapabilities.containers;
  final maxResolution = input.maxResolution ?? TvCapabilities.maxResolution;
  final hdr = input.hdr ?? TvCapabilities.hdr;
  // Same facts for decoder and output: a TV's panel is its own output.
  final hdrDetails = {
    'hdr10': hdr,
    'hdr10_plus': hdr && input.hdr10Plus,
    'hlg': input.hlg,
    'dolby_vision_profiles': List<int>.unmodifiable(input.dolbyVisionProfiles),
  };
  final maxAudioChannels = input.maxAudioChannels ?? TvCapabilities.maxAudioChannels;

  // The v3 planner selects the route from the delivery classes the client
  // advertises. Restricting the classes is the protocol-v3 equivalent of the
  // old forceDirectPlay / forceTranscode switches.
  final deliveries = <String, dynamic>{
    'original_http': {
      'enabled': input.forcedPlayMethod != PlayMethod.transcode,
      'supported_on_device': true,
      'containers': containers,
      'video_codecs': videoCodecs,
      'audio_decode_codecs': audioCodecs,
      'audio_passthrough_codecs': const <String>[],
      'max_channels': maxAudioChannels,
      'subtitles': {
        'embedded_text': false,
        'sidecar_text': false,
        'ass_styling': false,
        'embedded_bitmap': false,
        'sidecar_bitmap': false,
        'font_attachments': false,
      },
      'features': const <String>[],
      'auth_header_refresh': false,
      // The native player selects the stream itself, so the original file
      // can be played with a non-default audio track (see selectAudioTrack).
      'validated_claims': const <String>['client_selected_audio_track_v1'],
      'transformations': const <String>[],
    },
    'progressive': {
      'enabled': input.forcedPlayMethod == null || input.forcedPlayMethod == PlayMethod.remux,
      'supported_on_device': true,
      'containers': containers,
      'video_codecs': videoCodecs,
      'audio_decode_codecs': audioCodecs,
      'audio_passthrough_codecs': const <String>[],
      'max_channels': maxAudioChannels,
      'subtitles': {
        'embedded_text': false,
        'sidecar_text': false,
        'ass_styling': false,
        'embedded_bitmap': false,
        'sidecar_bitmap': false,
        'font_attachments': false,
      },
      'features': const <String>[],
      'auth_header_refresh': false,
      'validated_claims': const <String>[],
      'transformations': const <String>[],
    },
    'hls': {
      'enabled': input.forcedPlayMethod != PlayMethod.direct,
      'supported_on_device': true,
      'containers': const <String>['hls'],
      'video_codecs': videoCodecs,
      'audio_decode_codecs': audioCodecs,
      'audio_passthrough_codecs': const <String>[],
      'max_channels': maxAudioChannels,
      'subtitles': {
        'embedded_text': false,
        'sidecar_text': false,
        'ass_styling': false,
        'embedded_bitmap': false,
        'sidecar_bitmap': false,
        'font_attachments': false,
      },
      'features': const <String>[],
      'auth_header_refresh': false,
      'validated_claims': const <String>[],
      'transformations': const <String>[],
    },
  };

  return {
    'protocol_version': 3,
    'client_features': const [
      'playback_plan_v3',
      'neutral_playback_v3_contract_v1',
      'embedded_subtitles_v1',
    ],
    'file_id': input.fileId,
    'profile_id': input.profileId,
    'playback_attempt_id': input.playbackAttemptId ?? _newPlaybackAttemptId(),
    'quality_preference': input.forcedPlayMethod == PlayMethod.direct ? 'original' : 'auto',
    'subtitle_fidelity_preference': 'compatible',
    // Omitting start_position asks the server to resume; an explicit 0 is
    // how Start Over (and any restart at the top) says "from the beginning".
    if (input.startPosition != null) 'start_position': input.startPosition! < 0 ? 0 : input.startPosition,
    'audio_track_index': ?input.audioTrackIndex,
    if (!input.allowAlternateVersions) 'allow_alternate_versions': false,
    'progress_persistence': 'server',
    'metered': false,
    'max_audio_channels': maxAudioChannels,
    'client_capabilities': {
      'video_evidence': 'declared',
      'audio_evidence': 'declared',
      'codecs_video': videoCodecs,
      'codecs_video_hardware': videoCodecs,
      // Tizen and webOS hardware decoders take 8-bit H.264 only. Without this
      // entry the server treats a flat `h264` claim as covering High 10
      // (Hi10P), direct-plays it, and the panel shows a green picture.
      if (videoCodecs.any((c) => c.toLowerCase() == 'h264'))
        'video_decode': const [
          {
            'codec': 'h264',
            'bit_depths': [8],
            'hardware': true,
          },
        ],
      'codecs_audio': audioCodecs,
      'containers': containers,
      'max_resolution': maxResolution,
      'hdr': hdr,
      'hdr_details': hdrDetails,
    },
    'client_playback_context': {
      'protocol_version': 3,
      'form_factor': 'tv',
      'app_version': input.appVersion,
      'app_build': input.appBuild,
      'app_channel': input.appChannel,
      'device': {
        'platform': input.devicePlatform,
      },
      'output': {
        'hdr_details': {...hdrDetails},
        'sink_type': 'display',
      },
      'deliveries': deliveries,
    },
  };
}

/// Picks a source audio track the device can decode when the container
/// default cannot be decoded (mirrors the server's
/// SelectClientPlayableAudioTrack, which the v3 planner does not call).
///
/// Returns null when the default is decodable or nothing better exists, so
/// the server keeps its own choice. Preference: a decodable codec, the
/// default track's language, the most channels within [maxChannels], then the
/// lowest index.
int? selectPlayableAudioTrack(List<AudioTrackInfo> tracks, List<String> decodable, int maxChannels) {
  if (tracks.isEmpty) return null;
  final codecs = decodable.map((c) => c.toLowerCase()).toSet();
  bool canDecode(AudioTrackInfo t) => codecs.contains((t.codec ?? '').toLowerCase());
  var defaultIndex = tracks.indexWhere((t) => t.isDefault == true);
  if (defaultIndex < 0) defaultIndex = 0;
  final fallback = tracks[defaultIndex];
  if (canDecode(fallback)) return null;
  final language = (fallback.language ?? '').toLowerCase();
  int? best;
  (int, int, int)? bestKey;
  for (var i = 0; i < tracks.length; i++) {
    final t = tracks[i];
    if (!canDecode(t)) continue;
    final channels = t.channels ?? 2;
    final key = (
      (t.language ?? '').toLowerCase() == language ? 1 : 0,
      maxChannels <= 0 || channels <= maxChannels ? 1 : 0,
      channels,
    );
    if (bestKey == null || key.$1 > bestKey.$1 || key.$1 == bestKey.$1 && (key.$2 > bestKey.$2 || key.$2 == bestKey.$2 && key.$3 > bestKey.$3)) {
      best = i;
      bestKey = key;
    }
  }
  return best;
}
