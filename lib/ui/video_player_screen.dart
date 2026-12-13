// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/track.dart';
import '../services/audio_player_service.dart';
import '../services/extractor_service.dart';
import '../services/features/features.dart';
import 'app_theme.dart';
import 'widgets/features/status_bar_style.dart';

/// Full-screen video view placeholder.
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
  bool _loaded = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      await widget.extractor.resolveStreamUrl(widget.track);
      if (mounted) setState(() => _loaded = true);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  @override
  void dispose() {
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(widget.track.title),
        backgroundColor: AppColors.background,
        elevation: 0,
      ),
      body: Center(
        child: _error != null
            ? Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.error_outline, size: 64, color: AppColors.danger),
                  const SizedBox(height: 16),
                  Text(
                    _error!,
                    style: TextStyle(color: AppColors.danger, fontSize: 16),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton(
                    onPressed: () {
                      setState(() => _error = null);
                      unawaited(_init());
                    },
                    child: const Text('Retry'),
                  ),
                ],
              )
            : _loaded
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.video_library, size: 64, color: AppColors.text),
                      const SizedBox(height: 16),
                      Text(
                        widget.track.title,
                        style: TextStyle(color: AppColors.text, fontSize: 18),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        widget.track.artist,
                        style: TextStyle(color: AppColors.secondaryText, fontSize: 14),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 24),
                      ElevatedButton(
                        onPressed: () {
                          // Audio playback handled by main player
                          Navigator.of(context).pop();
                        },
                        child: const Text('Play via Audio Player'),
                      ),
                    ],
                  )
                : const Center(
                    child: CircularProgressIndicator(),
                  ),
      ),
    );
  }
}