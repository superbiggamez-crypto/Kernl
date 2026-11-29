import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class DjMessage {
  final String role;
  final String text;
  final DateTime timestamp;

  const DjMessage({
    required this.role,
    required this.text,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'role': role,
        'text': text,
        'timestamp': timestamp.toIso8601String(),
      };

  factory DjMessage.fromJson(Map<String, dynamic> json) => DjMessage(
        role: json['role'] as String? ?? 'user',
        text: json['text'] as String? ?? '',
        timestamp: DateTime.tryParse(json['timestamp'] as String? ?? '') ??
            DateTime.now(),
      );
}

/// Chat memory for the current day plus long-term explicit DJ notes.
class DjMemory {
  static const _prefix = 'kernl_dj_memory_';
  static const _maxMessages = 12;
  static const _maxNotes = 20;

  final List<DjMessage> _messages = [];
  final List<String> _notes = [];
  final Map<String, String> _sessionPreferences = {};
  String _summary = '';

  List<DjMessage> get messages => List.unmodifiable(_messages);
  List<String> get notes => List.unmodifiable(_notes);
  Map<String, String> get sessionPreferences =>
      Map.unmodifiable(_sessionPreferences);
  String get summary => _summary;

  void addUserMessage(String text) {
    _messages.add(DjMessage(
      role: 'user',
      text: text.trim(),
      timestamp: DateTime.now(),
    ));
    _trim();
  }

  void addAssistantMessage(String text) {
    _messages.add(DjMessage(
      role: 'assistant',
      text: text.trim(),
      timestamp: DateTime.now(),
    ));
    _trim();
  }

  void setSummary(String text) {
    _summary = text.trim();
    if (_summary.length > 240) {
      _summary = _summary.substring(0, 240);
    }
  }

  void setPreference(String key, String value) {
    _sessionPreferences[key.toLowerCase()] = value;
  }

  bool get hasBlockedArtist => _sessionPreferences.containsKey('no_artist');

  void addNote(String note) {
    final clean = note.trim();
    if (clean.isEmpty || _notes.contains(clean)) return;
    _notes.add(clean);
    if (_notes.length > _maxNotes) _notes.removeAt(0);
  }

  void removeNote(String note) => _notes.remove(note);

  void clearChat() {
    _messages.clear();
    _summary = '';
    _sessionPreferences.clear();
  }

  void clearAll() {
    clearChat();
    _notes.clear();
  }

  String memoryBlock() {
    final recent = _messages
        .map((m) => '${m.role}: ${m.text}')
        .join('\n');
    return [
      if (recent.isNotEmpty) 'Recent chat:\n$recent',
      if (_summary.isNotEmpty) 'Session summary: $_summary',
      if (_sessionPreferences.isNotEmpty)
        'Session preferences: ${_sessionPreferences.entries.map((e) => '${e.key}=${e.value}').join(', ')}',
      if (_notes.isNotEmpty) 'DJ notes: ${_notes.join('; ')}',
    ].join('\n');
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final today = _dateKey(DateTime.now());
    final savedDay = p.getString('${_prefix}day');
    final notes = p.getStringList('${_prefix}notes') ?? const [];
    _notes
      ..clear()
      ..addAll(notes.take(_maxNotes));

    if (savedDay != today) {
      clearChat();
      await _save(p);
      return;
    }

    final raw = p.getStringList('${_prefix}messages') ?? const [];
    _messages
      ..clear()
      ..addAll(raw
          .map((e) => jsonDecode(e) as Map<String, dynamic>?)
          .whereType<Map<String, dynamic>>()
          .map(DjMessage.fromJson)
          .take(_maxMessages));
    _summary = p.getString('${_prefix}summary') ?? '';
    final prefs = p.getString('${_prefix}prefs') ?? '{}';
    final decoded = jsonDecode(prefs) as Map<String, dynamic>? ?? {};
    _sessionPreferences
      ..clear()
      ..addAll(decoded.map((k, v) => MapEntry(k, v.toString())));
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await _save(p);
  }

  Future<void> _save(SharedPreferences p) async {
    await p.setString('${_prefix}day', _dateKey(DateTime.now()));
    await p.setStringList(
      '${_prefix}messages',
      _messages.map((m) => jsonEncode(m.toJson())).toList(),
    );
    await p.setStringList('${_prefix}notes', _notes);
    await p.setString('${_prefix}summary', _summary);
    await p.setString('${_prefix}prefs', jsonEncode(_sessionPreferences));
  }

  String _dateKey(DateTime now) =>
      '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

  void _trim() {
    if (_messages.length <= _maxMessages) return;
    _messages.removeRange(0, _messages.length - _maxMessages);
  }
}
