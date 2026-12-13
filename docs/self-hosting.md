# Self-hosting proxy servers

KERNL is **proxy-only**. Audio is never fetched directly from YouTube or
SoundCloud CDN hosts: `assertNotDirectYouTube(Uri)` rejects direct
`youtube.com`, `googlevideo.com`, `sndcdn.com` and similar hosts before a stream
URL is accepted. There is no direct `youtube_explode_dart` fallback and no
setting that enables one. Search and DJ discovery are YouTube-only; SoundCloud
playlist import parsing still exists, but SoundCloud is never a search source
or a playback tier.

## Tier order

Resolution starts all tiers together (bounded to 3 seconds) so the app can
compare real streams instead of blindly taking the first tier that answers:

0. **Personal** servers you add in Settings (all types raced together).
1. **Invidious** instances (four healthiest, raced).
2. **Piped** instances (up to two).
3. **cobalt** public seeds, rotated in order:
   - `https://cobaltapi.cjs.nz`
   - `https://api.cobalt.liubquanti.click`
   - `https://rue-cobalt.xenon.zone`

Every resolved URL then gets a short parallel range probe (1.2s budget). The
fastest working stream is placed first in the candidate list; failed or slow
probes sink behind it. When two streams are within 120ms, AAC-LC in MP4 wins
over a cobalt MP3 transcode. Results are cached for 8 minutes so only the first
play of a track pays this cost. A failed personal server is skipped for **2 minutes**
but is never removed by discovery or cooldown. cobalt servers that ask for
authentication are excluded for the lifetime of the app session.

When every tier is busy, KERNL shows **“All servers are busy. Retrying…”** and
retries in the background after **5 seconds**, then **15 seconds**. Playback's
first frame is never held up by those waits. The state is exposed through
`ExtractorService.busyRetryStatus` and `ExtractorService.retryWhenServersBusy`.

## Adding a personal server

In **Settings → Proxy servers**:

1. Enter the base URL (e.g. `https://inv.example.com`). Do not append API
   paths.
2. Pick the type: `invidious`, `piped` or `cobalt`.
3. Optionally enter an API key. It is stored in the iOS Keychain via
   `flutter_secure_storage`. Only the URL and type are kept in
   SharedPreferences — **keys are never written to SharedPreferences**.
4. Tap **Validate & add server**. The app probes the endpoint before saving;
   an unreachable server, a wrong type, or one that returns 401/402/403
   (auth-required) shows an error and is not saved.

Saved servers appear in the same section with a remove button. Removing a
server also deletes its Keychain entry.

## Verified public hosts (2026-11-29)

Live probes against the health-sorted Invidious registry and the public cobalt
instance lists found no faster replacement for the seeds above:

- `yt.chocolatemoo53.com` is the only official clearnet Invidious instance
  currently advertising API/CORS access. It resolved a video in ~1.4s and
  returned a relayed `audio/mp4` stream with a ~0.6s first byte.
- `inv.nadeko.net` answered the API but its relayed media URL returned 403;
  `invidious.nerdvpn.de` required auth; `invidious.tiekoetter.com`, `yewtu.be`
  and `invidious.f5.si` were blocked or unavailable.
- The high-scoring cobalt instances (`meowing.de`, `canine.tools`, `imput.net`,
  `3kh0.net`, etc.) require a JWT and are skipped per the no-auth rule. All three
  required seeds work with the exact payload when `Accept: application/json` is
  sent. In-app live tests resolved them in ~1.8–2.9s against a warm tunnel; cold
  standalone probes took ~8–13s. They remain slower fallbacks behind Invidious.
- Public Piped APIs are shut down or dead; Piped is retained only for personal
  servers.

If a cobalt instance returns `error.api.header.accept`, the caller is sending a
generic browser `Accept` value. KERNL overrides it to exactly
`application/json`.

## Discovery and artist pages

- Search uses only Invidious video results. The **Songs** tab applies a strict
  filter: official videos, VEVO uploads, live performances, karaoke, shorts,
  trailers and spoken uploads stay out; official audio, lyrics and normal-length
  uploads remain.
- Tapping an artist name on a result, in the queue or in the full player opens a
  Spotify-style artist page backed by `/api/v1/channels/{id}` and
  `/api/v1/channels/{id}/videos`. Only the same songs-only filter is shown, so
  you can pick a track the artist actually uploaded.
- A channel ID is carried from search results. Older tracks without one resolve
  it on demand via `/api/v1/search?...&type=channel`.

## Hosting notes

- Serve HTTPS. iOS App Transport Security rejects plain HTTP stream URLs, so
  an `http://` instance may probe but will not play.
- **Invidious**: expose `/api/v1/instance` for probing and
  `/api/v1/videos/{id}?local=true` for audio. `local=true` is required so the
  instance relays media instead of handing the client a signed
  `googlevideo.com` URL (which KERNL rejects).
- **Piped**: expose `/api/v1/search` for probing and
  `/api/v1/streams/{id}`. Return instance-proxied AAC/MP4 adaptive formats.
- **cobalt**: KERNL `POST`s directly to the **server base URL** (`/`) with
  exactly:

  ```json
  {
    "url": "https://www.youtube.com/watch?v=VIDEO_ID",
    "downloadMode": "audio",
    "audioFormat": "mp3",
    "alwaysProxy": true
  }
  ```

  Redirects are followed manually and only to cobalt hosts; redirects to a
  direct CDN are rejected. Do not use an instance that requires a token unless
  you saved its key in Settings.
- Stream URLs are cached in memory for 8 minutes only, never on disk.
