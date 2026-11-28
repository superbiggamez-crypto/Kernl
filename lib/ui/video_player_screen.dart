import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:video_player/video_player.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';
import 'app_theme.dart';

/// Full-screen WATCH side player.
///
/// Invidious instances that expose a progressive MP4 play it directly.
/// Otherwise the video-only MP4 and the AAC audio stream are played together
/// and kept in sync.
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
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    VideoPlayerController? video;
    AudioPlayer? audio;

    try {
      // Never let the LISTEN side play over the video, but resume it when the
      // watch screen is closed if it was playing before.
      _resumeMainOnExit = widget.mainPlayer.isPlaying;
      if (_resumeMainOnExit) {
        await widget.mainPlayer.pause();
      }

      final stream = await widget.extractor.resolveVideoStreamUrl(widget.track);
      video = VideoPlayerController.networkUrl(
        Uri.parse(stream.url),
        httpHeaders: widget.extractor.streamHeaders('youtube'),
      );
      await video.initialize();

      if (!mounted) {
        await video.dispose();
        return;
      }

      if (!stream.hasAudio) {
        final audioUrl = await widget.extractor.resolveStreamUrl(widget.track);
        audio = AudioPlayer();
        await audio.setUrl(
          audioUrl,
          headers: widget.extractor.streamHeaders('youtube'),
        );
        _audioPosition = Duration.zero;
        _audioPositionSub = audio.positionStream.listen((position) {
          _audioPosition = position;
        });
        if (!mounted) {
          await _audioPositionSub?.cancel();
          await video.dispose();
          await audio.dispose();
          return;
        }
      }

      if (!mounted) {
        await _audioPositionSub?.cancel();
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
        const Duration(milliseconds: 700),
        (_) => _syncAudio(),
      );

      await video.play();
      if (audio != null) await audio.play();
    } catch (e) {
      await _audioPositionSub?.cancel();
      await video?.dispose();
      await audio?.dispose();
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _syncAudio() {
    final video = _video;
    final audio = _audio;
    if (video == null || audio == null || !video.value.isPlaying) return;

    final target = video.value.position;
    final drift = (target - _audioPosition).abs().inMilliseconds;
    if (drift > 350) {
      audio.seek(target).catchError((_) => null);
    }
  }

  Future<void> _toggle() async {
    final video = _video;
    if (video == null) return;

    if (video.value.isPlaying) {
      await video.pause();
      await _audio?.pause();
    } else {
      await _audio?.play();
      await video.play();
    }
    if (mounted) setState(() {});
  }

  Future<void> _seek(Duration requested) async {
    final video = _video;
    if (video == null) return;

    var position = requested;
    final duration = video.value.duration;
    if (position < Duration.zero) position = Duration.zero;
    if (duration > Duration.zero && position > duration) position = duration;

    await video.seekTo(position);
    await _audio?.seek(position);
    _audioPosition = position;
    if (mounted) setState(() {});
  }

  String _clock(Duration value) {
    final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _audioPositionSub?.cancel();
    _video?.dispose();
    _audio?.dispose();
    if (_resumeMainOnExit && !widget.mainPlayer.isPlaying) {
      unawaited(widget.mainPlayer.togglePlayPause());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final video = _video;
    final playing = video?.value.isPlaying ?? false;
    final position = video?.value.position ?? Duration.zero;
    final duration = video?.value.duration ?? widget.track.duration;
    final maxMs = duration.inMilliseconds > 0 ? duration.inMilliseconds : 1;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        title: const Text(
          'WATCH',
          style: TextStyle(
            color: AppColors.text,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.4,
          ),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
                            color: AppColors.danger, fontSize: 12),
                      ),
                    ),
                  ),
                )
              else
                AspectRatio(
                  aspectRatio:
                      video!.value.aspectRatio > 0 ? video.value.aspectRatio : 16 / 9,
                  child: GestureDetector(
                    onTap: _toggle,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: VideoPlayer(video),
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              Text(
                widget.track.title,
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.track.artist,
                      style: const TextStyle(
                          color: AppColors.muted, fontSize: 13),
                    ),
                  ),
                  const SourceChip(source: 'youtube'),
                ],
              ),
              const SizedBox(height: 18),
              if (video != null && _error == null) ...[
                Slider(
                  value: (position.inMilliseconds.clamp(0, maxMs) / maxMs)
                      .toDouble(),
                  activeColor: AppColors.green,
                  inactiveColor: AppColors.surfaceLight,
                  onChanged: (value) => _seek(
                    Duration(milliseconds: (value * maxMs).round()),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(_clock(position),
                          style: const TextStyle(
                              color: AppColors.faint, fontSize: 11)),
                      Text(_clock(duration),
                          style: const TextStyle(
                              color: AppColors.faint, fontSize: 11)),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      onPressed: () => _seek(position - const Duration(seconds: 10)),
                      icon: const Icon(Icons.replay_10, color: AppColors.muted),
                      iconSize: 28,
                    ),
                    const SizedBox(width: 12),
                    Container(
                      width: 64,
                      height: 64,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.green,
                      ),
                      child: IconButton(
                        onPressed: _toggle,
                        icon: Icon(
                          playing ? Icons.pause : Icons.play_arrow,
                          color: Colors.black,
                          size: 34,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      onPressed: () => _seek(position + const Duration(seconds: 10)),
                      icon: const Icon(Icons.forward_10, color: AppColors.muted),
                      iconSize: 28,
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
