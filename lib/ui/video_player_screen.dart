// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:video_player/video_player.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';
import '../services/features/features.dart';
import 'app_theme.dart';
import 'widgets/features/status_bar_style.dart';

/// Full-screen video view. Progressive MP4 plays directly; otherwise the
/// video-only MP4 and the AAC stream are kept in sync.
class VideoPlayerScreen extends StatefulWidget {
  final Track track;
  final ExtractorService extractor;
  final AudioPlayerService mainPlayer;

  const VideoPlayerScreen({
    super.key,
    required this.track,
    required this.extractor,
    required this.mainPlayer,
  });

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  VideoPlayerController? _video;
  AudioPlayer? _audio;
  StreamSubscription<Duration>? _audioPositionSub;
  Duration _audioPosition = Duration.zero;
  Timer? _syncTimer;
  bool _resumeMainOnExit = false;
  bool _ended = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    VideoPlayerController? video;
    AudioPlayer? audio;

    try {
      _resumeMainOnExit = widget.mainPlayer.isPlaying;
      if (_resumeMainOnExit) await widget.mainPlayer.pause();

      final stream = await widget.extractor.resolveVideoStreamUrl(widget.track);
      video = VideoPlayerController.networkUrl(
        Uri.parse(stream.url),
      );
      await video.initialize();
      unawaited(KernlFeatures.instance.pictureInPicture.setVideoUrl(stream.url));
      unawaited(KernlFeatures.instance.pictureInPicture.checkAvailability());
      video.addListener(_onVideoTick);
      if (!mounted) {
        video.removeListener(_onVideoTick);
        await video.dispose();
        return;
      }

      if (!stream.hasAudio) {
        final audioUrl = await widget.extractor.resolveStreamUrl(widget.track);
        audio = AudioPlayer();
        await audio.setUrl(audioUrl);
        _audioPosition = Duration.zero;
        _audioPositionSub = audio.positionStream.listen((position) {
          _audioPosition = position;
          if (mounted) setState(() {});
        });
      }

      if (!mounted) {
        await _audioPositionSub?.cancel();
        video.removeListener(_onVideoTick);
        await video.dispose();
        await audio?.dispose();
        return;
      }

      setState(() {
        _video = video;
        _audio = audio;
        _loading = false;
      });

      _syncTimer = Timer.periodic(
        const Duration(milliseconds: 250),
        (_) => _syncAudio(),
      );
      await video.play();
      if (audio != null) {
        unawaited(audio.play().catchError((e, st) {
          debugPrint('KERNL_VIDEO_AUDIO_PLAY: $e\n$st');
        }));
      }
    } catch (e) {
      await _audioPositionSub?.cancel();
      video?.removeListener(_onVideoTick);
      await video?.dispose();
      await audio?.dispose();
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _onVideoTick() {
    if (mounted) setState(() {});
  }

  void _syncAudio() {
    final video = _video;
    final audio = _audio;
    if (video == null) return;
    if (audio != null && video.value.isPlaying) {
      final target = video.value.position;
      if ((target - _audioPosition).abs().inMilliseconds > 350) {
        unawaited(audio.seek(target).catchError((_) => Duration.zero));
      }
    }
    if (video.value.isCompleted && !_ended) {
      _ended = true;
      unawaited(audio?.pause());
    }
  }

  Future<void> _toggle() async {
    final video = _video;
    if (video == null) return;
    HapticFeedback.lightImpact();
    if (video.value.isPlaying) {
      await video.pause();
      await _audio?.pause();
    } else {
      await _audio?.play();
      await video.play();
    }
    if (mounted) setState(() {});
  }

  Future<void> _togglePiP() async {
    final pip = KernlFeatures.instance.pictureInPicture;
    if (pip.isAvailable) {
      await pip.stop();
    } else {
      final url = _video?.dataSource;
      if (url != null) await pip.setVideoUrl(url);
      await pip.checkAvailability();
      await pip.start();
    }
  }

  Future<void> _seek(Duration requested) async {
    final video = _video;
    if (video == null) return;
    HapticFeedback.selectionClick();
    var position = requested;
    final duration = video.value.duration;
    if (position < Duration.zero) position = Duration.zero;
    if (duration > Duration.zero && position > duration) position = duration;
    await video.seekTo(position);
    await _audio?.seek(position);
    _audioPosition = position;
    _ended = false;
    if (mounted) setState(() {});
  }

  String _clock(Duration value) {
    final hours = value.inHours;
    final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    unawaited(_audioPositionSub?.cancel());
    _video?.removeListener(_onVideoTick);
    _video?.dispose();
    _audio?.dispose();
    if (_resumeMainOnExit) unawaited(widget.mainPlayer.resumeFromVideo());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    final playing = video?.value.isPlaying ?? false;
    final position = video?.value.position ?? Duration.zero;
    final duration = video?.value.duration ?? widget.track.duration;
    final maxMs = duration.inMilliseconds > 0 ? duration.inMilliseconds : 1;

    return KernlStatusBarStyle.light(
      child: Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_down),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const Text('WATCH', style: AppFont.eyebrow),
                  const Spacer(),
                  if (KernlFeatures.instance.gate.supportsPiP && video != null)
                    IconButton(
                      tooltip: 'Picture in picture',
                      icon: const Icon(Icons.picture_in_picture_alt),
                      onPressed: _togglePiP,
                    ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.highlight,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: const Text(
                      'AD-FREE',
                      style: TextStyle(
                        fontFamily: AppFont.family,
                        color: AppColors.green,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (_loading)
                const AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Center(
                    child: CircularProgressIndicator(color: AppColors.green),
                  ),
                )
              else if (_error != null)
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        'Video failed to load: $_error',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontFamily: AppFont.family,
                          color: AppColors.danger,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                )
              else
                AspectRatio(
                  aspectRatio: video!.value.aspectRatio > 0
                      ? video.value.aspectRatio
                      : 16 / 9,
                  child: GestureDetector(
                    onTap: _toggle,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(AppRadius.card),
                      child: Container(
                        color: Colors.black,
                        child: VideoPlayer(video),
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 18),
              Text(
                widget.track.displayTitle,
                style: const TextStyle(
                  fontFamily: AppFont.family,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(widget.track.displayArtist, style: AppFont.subtitle),
              const SizedBox(height: 18),
              if (video != null && _error == null) ...[
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: AppColors.text,
                    inactiveTrackColor: const Color(0xFF4D4D4D),
                    thumbColor: AppColors.text,
                  ),
                  child: Slider(
                    value: (position.inMilliseconds.clamp(0, maxMs) / maxMs)
                        .toDouble(),
                    onChanged: (value) => unawaited(
                      _seek(Duration(milliseconds: (value * maxMs).round())),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_clock(position), style: AppFont.caption),
                      Text(_clock(duration), style: AppFont.caption),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _VideoControl(
                      icon: Icons.replay_10,
                      onPressed: () => unawaited(
                        _seek(position - const Duration(seconds: 10)),
                      ),
                    ),
                    const SizedBox(width: 20),
                    GestureDetector(
                      onTap: _toggle,
                      child: Container(
                        width: 64,
                        height: 64,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white,
                        ),
                        child: Icon(
                          playing ? Icons.pause : Icons.play_arrow,
                          color: Colors.black,
                          size: 30,
                        ),
                      ),
                    ),
                    const SizedBox(width: 20),
                    _VideoControl(
                      icon: Icons.forward_10,
                      onPressed: () => unawaited(
                        _seek(position + const Duration(seconds: 10)),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
  }
}

class _VideoControl extends StatelessWidget {
  final IconData icon;
  final VoidCallback onPressed;

  const _VideoControl({required this.icon, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, color: AppColors.text, size: 24),
      onPressed: onPressed,
    );
  }
}
