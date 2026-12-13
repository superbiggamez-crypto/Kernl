# Kernl DJ

Kernl DJ is an optional personal DJ layered on top of the existing playback
engine. It never replaces the single logical player; it only supplies track
picks, short spoken lines, and transition parameters.

## Modes

- **No key/network:** Offline DJ uses the rule-based curator from Section I,
  a local intent parser, and scripted lines. It can queue matches for
  play/more-like-this/vibe requests, block an artist for the session, answer
  “who is this?”, and store “remember …” notes locally.
- **Key available:** `AiDjCurator` calls NVIDIA NIM with up to five tool loops.
  Invalid, repeated, or unknown picks are dropped and the rule-based curator
  tops up/falls back. `queue_vibe` turns an open-ended mood into real queued
  songs, so "keep the energy up" acts instead of only talking. Tracks resolved
  by a successful tool call survive a later loop failure.
- Every DJ search uses `songsOnly: true`. The songs filter applies a hard
  45-second/12-minute duration bound and rejects compilations, full albums,
  mixes, livestreams, karaoke, reaction videos, and official music videos.

## Key handling

`ios/scripts/generate_secrets.py` reads the Codemagic secure variable `NVIDIA`,
generates a fresh random mask each build, splits it into three XOR shares, and
writes an ignored generated Swift file. Dart reads it through
`MethodChannel('kernl/secrets')` → `getNimKey`. The value is only held in memory.
Python is used in the Xcode build phase to avoid a Swift toolchain/SDK mismatch
on CI. A custom key may be stored in Keychain via `flutter_secure_storage`.

Settings shows only: `Key: built-in ✓`, `Custom key ••••1234`, or `No key`.
Diagnostics redact Authorization values.

## Scheduling and playback

- Turning the DJ on curates immediately; it no longer waits for the next
  unrelated track change. Buffer three picks; refill below two.
- Automatic AI calls at least 45 seconds apart and capped per hour.
- Backoff is 5s / 15s / 60s; after two failures the status shows
  “Reconnecting…” while rule-based picks continue.
- `TransitionEngine` owns two players behind one API with equal-power
  crossfades, quick blend, fade-out/in, talk-over, and cut. Metadata switches
  at 50%; seek, pause, repeat-one, and failed loads cancel safely.
- The DJ may name a transition in `queue_tracks` or `queue_vibe`. It is applied
  as a one-shot override for the next song; later manual skips keep the style
  chosen in Settings.
- Transition enablement follows the style in Settings. Fixed-length styles
  (quick blend, fade-out/in, talk-over, cut) no longer require a non-zero
  crossfade slider, and a settings refresh no longer consumes a pending DJ
  override.

## Voice and accessibility

Voice uses iOS on-device TTS (`flutter_tts`). Music ducks to 30% over 250 ms
and restores over 400 ms. Reduce Motion disables orb breathing; with
“Reduce work in Low Power” on, Low Power also skips spoken lines and orb motion
while keeping captions. Repeat avoidance uses the last 50 plays. Notes created
by `remember_note` appear in Settings → DJ notes and can be deleted
individually; “Clear chat & memory” clears chat, session preferences, and notes.

## Settings

DJ on/off, voice on/off, voice picker, rate, pitch, talk frequency, crossfade
length, transition style, discovery level, lock-screen credit, key status,
custom key, test connection, usage today, DJ notes, clear chat/memory, model,
and calls/hour are all in Settings → AI DJ.
