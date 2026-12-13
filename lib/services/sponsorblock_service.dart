// Copyright (c) 2024. SponsorBlock integration for skipping sponsored segments.
// Based on SponsorBlock API (https://sponsor.ajay.app/)

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';

/// SponsorBlock segment types
enum SponsorSegmentType {
  sponsor,
  selfpromo,
  interaction,
  intro,
  outro,
  preview,
  filler,
  chapter,
}

/// SponsorBlock segment
class SponsorSegment {
  final SponsorSegmentType type;
  final double startTime;
  final double endTime;
  final String uuid;
  final int votes;
  final String? category;

  SponsorSegment({
    required this.type,
    required this.startTime,
    required this.endTime,
    required this.uuid,
    required this.votes,
    this.category,
  });

  factory SponsorSegment.fromJson(Map<String, dynamic> json) {
    return SponsorSegment(
      type: _parseType(json['segment'] as String? ?? ''),
      startTime: (json['startTime'] as num).toDouble(),
      endTime: (json['endTime'] as num).toDouble(),
      uuid: json['UUID'] as String? ?? '',
      votes: (json['votes'] as num?)?.toInt() ?? 0,
      category: json['category'] as String?,
    );
  }

  static SponsorSegmentType _parseType(String type) {
    switch (type) {
      case 'sponsor': return SponsorSegmentType.sponsor;
      case 'selfpromo': return SponsorSegmentType.selfpromo;
      case 'interaction': return SponsorSegmentType.interaction;
      case 'intro': return SponsorSegmentType.intro;
      case 'outro': return SponsorSegmentType.outro;
      case 'preview': return SponsorSegmentType.preview;
      case 'filler': return SponsorSegmentType.filler;
      case 'chapter': return SponsorSegmentType.chapter;
      default: return SponsorSegmentType.sponsor;
    }
  }
}

/// SponsorBlock service for fetching and managing sponsored segments
class SponsorBlockService {
  SponsorBlockService({
    http.Client? client,
    Duration? timeout,
  })  : _client = client ?? http.Client(),
        _timeout = timeout ?? const Duration(seconds: 10);

  final http.Client _client;
  final Duration _timeout;
  static const String _apiBase = 'https://sponsor.ajay.app/api';

  final Map<String, List<SponsorSegment>> _cache = {};
  static const Duration _cacheTtl = Duration(hours: 24);

  /// Fetch sponsored segments for a video
  Future<List<SponsorSegment>> getSegments(String videoId, {
    List<SponsorSegmentType> categories = const [
      SponsorSegmentType.sponsor,
      SponsorSegmentType.selfpromo,
      SponsorSegmentType.interaction,
    ],
    int minVotes = 1,
  }) async {
    // Check cache first
    final cached = _cache[videoId];
    if (cached != null) {
      // Simple cache check - we could add timestamp if needed
      return _filterSegments(cached, categories, minVotes);
    }

    try {
      final categoriesStr = categories.map(_typeToString).join(',');
      final uri = Uri.parse('$_apiBase/skipSegments')
          .replace(queryParameters: {
        'videoID': videoId,
        'categories': categoriesStr,
        'requiredSegment': 'sponsor,selfpromo,interaction',
      });

      final response = await http.get(uri).timeout(const Duration(seconds: 10));
      
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as List<dynamic>;
        final segments = data
            .map((json) => SponsorSegment.fromJson(json as Map<String, dynamic>))
            .where((s) => s.votes >= minVotes)
            .toList();
        
        _cache[videoId] = segments;
        return _filterSegments(segments, categories, minVotes);
      }
    } catch (e) {
      debugPrint('[SponsorBlock] Error fetching segments: $e');
    }
    return [];
  }

  List<SponsorSegment> _filterSegments(
    List<SponsorSegment> segments,
    List<SponsorSegmentType> categories,
    int minVotes,
  ) {
    return segments
        .where((s) => categories.contains(s.type) && s.votes >= minVotes)
        .toList();
  }

  String _typeToString(SponsorSegmentType type) {
    switch (type) {
      case SponsorSegmentType.sponsor: return 'sponsor';
      case SponsorSegmentType.selfpromo: return 'selfpromo';
      case SponsorSegmentType.interaction: return 'interaction';
      case SponsorSegmentType.intro: return 'intro';
      case SponsorSegmentType.outro: return 'outro';
      case SponsorSegmentType.preview: return 'preview';
      case SponsorSegmentType.filler: return 'filler';
      case SponsorSegmentType.chapter: return 'chapter';
    }
  }

  /// Submit a segment (for community contribution)
  Future<bool> submitSegment({
    required String videoId,
    required double startTime,
    required double endTime,
    required SponsorSegmentType type,
    required String userId, // SHA256 of user ID
  }) async {
    try {
      final uri = Uri.parse('$_apiBase/segment');
      final response = await http.post(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'videoID': videoId,
          'startTime': startTime,
          'endTime': endTime,
          'segment': _typeToString(SponsorSegmentType.sponsor), // always sponsor for submit
          'category': _typeToString(SponsorSegmentType.sponsor),
          'userID': userId,
          'service': 'YouTube',
        }),
      ).timeout(const Duration(seconds: 10));

      return response.statusCode == 200;
    } catch (e) {
      debugPrint('[SponsorBlock] Submit failed: $e');
      return false;
    }
  }

  void clearCache() => _cache.clear();

  void dispose() => _client.close();
}