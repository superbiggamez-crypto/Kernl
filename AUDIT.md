# Kernl codebase audit

Found while reading every file under `lib/` before editing. Line numbers refer to the pre-change files.

## Delay / performance
1. `lib/main.dart:20-57` — startup awaits audio session + media-session init before the first frame; history/cache cleanup also used to gate UI.
2. `lib/main.dart:185-255,324-345` — the whole bottom bar rebuilds on every position tick because `Consumer<AudioPlayerService>` wraps the mini-player progress stream.
3. `lib/services/audio_player_service.dart:144-220` — URL resolution blocks playback; no native queue/gapless source; no next-track prefetch.
4. `lib/services/audio_player_service.dart:223-264` — autoplay waits up to 20 s for a related-song search before advancing.
5. `lib/services/audio_player_service.dart:353-450` — a 5 s/10 s watchdog produced the false “Stream kept dropping…” recovery the user reported.
6. `lib/services/extractor_service.dart:25-180` — shared `http.get` creates a new client per request; heavy JSON decoded on the UI isolate.
7. `lib/services/extractor_service.dart:105-121` — tries every Invidious instance sequentially (15 s each), worst-case very long.
8. `lib/services/extractor_service.dart:219-253` — search waits for both providers instead of showing results progressively.
9. `lib/services/extractor_service.dart:295-316` — `downloadStreamBytes` is dead download-before-play code.
10. `lib/services/extractor_service.dart:695` — empty `dispose()` leaks the HTTP client.
11. `lib/services/history_manager.dart:15-18` — concurrent `_prefs ??=` calls can initialize more than once; all decode work repeats on every read.
12. `lib/services/temp_file_manager.dart:13-106` — dead file-download cache, no scheduled cleanup and no size cap.
13. `lib/ui/player_screen.dart:274-312` — full-resolution `Image.network` plus sigma-70 `BackdropFilter` is expensive and rebuilt often.
14. `lib/ui/player_screen.dart:353-437` — raw `positionStream` rebuilds the seek bar many times per second and fights dragging.
15. `lib/ui/search_screen.dart:224` — `context.watch<AudioPlayerService>()` rebuilds the entire search screen on player notifications.
16. `lib/ui/app_theme.dart:174-210` — `Image.network` without `cacheWidth`/`cacheHeight` decodes huge artwork at full size.
17. `lib/ui/home_screen.dart:44-51` — history load shows a blocking spinner instead of rendering immediately.

## Bugs / races / leaks / correctness
18. `lib/services/audio_player_service.dart:267-270` — Previous always restarts; it must restart only after 3 s and otherwise go back a track.
19. `lib/services/audio_player_service.dart:296-305` — pause does not cancel prefetch work or explicit resume paths; late work can resurrect audio.
20. `lib/services/audio_player_service.dart:481-500` — no expired-URL retry with position restore on a real media error.
21. `lib/services/audio_player_service.dart` — no shuffle/repeat; queue index/reorder boundary rules are incomplete.
22. `lib/services/extractor_service.dart:527-573` — SoundCloud results with empty `id`/`streamUrl` are emitted and become unplayable rows.
23. `lib/services/history_manager.dart:38-41` — `entryFor` throws `StateError` for a missing track instead of returning null.
24. `lib/services/history_manager.dart:54-102` — duplicate entries are keyed by id only, ignoring source; writes can race.
25. `lib/services/media_session_service.dart:24-27` — stream subscription and change-notifier listener are never cancelled (`close()` is never called).
26. `lib/services/smart_dj.dart` — unused dead service.
27. `lib/models/track.dart:56-65` / `lib/models/history_entry.dart:45-57` — `fromJson` casts required fields and crashes on missing/null metadata.
28. `lib/ui/video_player_screen.dart:171-181` — `dispose()` calls `togglePlayPause()` (can pause instead of resume) and starts async work from dispose.
29. `lib/ui/video_player_screen.dart:33-181` — audio/video sync timer and stream subscription are not fully awaited on teardown.
30. `lib/ui/settings_screen.dart:24-31` — `didChangeDependencies` overwrites the client-ID text field on every dependency change.
31. `lib/ui/search_screen.dart:82-109` — identical queries are re-searched; stale requests are guarded but results are not streamed.
32. `lib/ui/queue_screen.dart:159-253` — no swipe-to-remove and no reorder handle; reorder indices are not boundary-normalised.
33. `lib/ui/player_screen.dart` — no swipe-to-skip, drag-to-dismiss, like, shuffle, repeat, video/devices action, or queue navigation.
34. `lib/ui/*` — many `setState` calls are not always guarded by `mounted` after async gaps.
35. Debug `print`/`debugPrint` calls remain in playback, extractor and UI error paths.

## UI / design gaps
36. `lib/main.dart` — five tabs with a Material indicator pill instead of three tabs (Home/Search/Your Library) with a gradient bar and no indicator.
37. `lib/main.dart` — each tab does not keep its own Navigator/scroll position.
38. `lib/ui/app_theme.dart:6-20` — colours do not match the required palette; no bundled font; radius/row/pressed states are off-spec.
39. `lib/ui/home_screen.dart` — no settings icon, no 2-column compact grid, no top gradient, no multiple shelves.
40. `lib/ui/search_screen.dart` — dark field instead of white, no recent searches, no category cards, no ⋮ menu, no shimmer skeleton.
41. No `Your Library` screen existed.
42. `lib/ui/player_screen.dart` — no animated dominant-colour gradient, hero-style mini-player transition, or Spotify-style transport row.
43. `lib/ui/settings_screen.dart` — not sectioned list rows with green switches.
44. Shared widgets were duplicated instead of living under `lib/ui/widgets/`.
