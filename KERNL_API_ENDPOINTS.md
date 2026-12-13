# kernl App - API Endpoints & Services Analysis

**Analyzed from**: `/tmp/squashfs-root/resources/app-extracted/` (AppImage v1.0.811)
**Package**: `@liner/client` (kernl music player)
**Framework**: Electron + React + youtubei.js

---

## Primary API: YouTube InnerTube (via youtubei.js v18.1.0)

### Base URLs
```
https://youtubei.googleapis.com/youtubei/v1/
https://www.youtube.com/youtubei/v1/
```

### Client Configurations Used
| Client | Name | Version | API Key |
|--------|------|---------|---------|
| WEB | `WEB` | 2.20260623.01.00 | `AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8` |
| ANDROID | `ANDROID` | 21.03.36 | - |
| IOS | `IOS` | 20.11.6 | - |
| TV | `TVHTML5` | 7.20260311.12.00 | - |
| YouTube Music | `WEB_REMIX` | 1.20250219.01.00 | - |
| Mobile Web | `MWEB` | 2.20260205.04.01 | - |

### InnerTube Endpoints Called
- `browse` - Home, Library, Subscriptions, History, Playlists, Channels
- `search` - Search with filters (upload_date, duration, features)
- `watch` - Video info, streaming data, next video
- `next` - Watch next / autoplay
- `comment` - Comments, continuations
- `guide` - Navigation guide
- `continuation` - Pagination for all list endpoints
- `playback` - Streaming URLs with signature decryption

### Related YouTube Services
```
https://www.youtube.com               # Base
https://music.youtube.com             # YouTube Music
https://suggestqueries-clients6.youtube.com  # Autocomplete/suggestions
https://upload.youtube.com/           # Uploads
```

---

## Secondary API Keys Found

### 1. youtubei.js Default (in node_modules)
```
AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8
```

### 2. Preload Script Key (dist-electron/preload.cjs)
```
AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw
```
*Likely for a different Google API service*

---

## Main Process Network Calls (Electron main.js)

### Connectivity Checks
```
GET https://www.google.com/generate_204
GET https://cloudflare.com/cdn-cgi/trace
```
- **User-Agent**: `liner-connectivity/1.0`
- **Purpose**: Network diagnostics, IP detection

### Network Diagnostics IPC (`net:diagnose`)
Performs: DNS lookup, TCP connect (port 443), TLS handshake, HTTP requests, traceroute

---

## Google OAuth (YouTube Premium)
```
Scope: https://www.googleapis.com/auth/youtube-paid-content
Referer: https://www.youtube.com/tv
```

---

## Electron Updater
```
https://github.com/.../releases/  # Or configured update server
```
- Uses `electron-updater` v6.8.9

---

## Discord Rich Presence
```
Local IPC: Unix socket (/tmp/discord-*) or Windows named pipe
```
- Via `@xhayper/discord-rpc` v1.5.1

---

## IPC Handlers Exposed to Renderer (signer service)

| Handler | Purpose |
|---------|---------|
| `signer:sign-cover-url` | Sign cover art URLs |
| `signer:sign-monitor-request` | Sign monitoring/analytics requests |
| `signer:sign-raw-payload` | Sign arbitrary payloads |
| `signer:sync-time` | Sync server time offset |
| `signer:get-time-offset` | Get cached time offset |
| `net:diagnose` | Full network diagnostics |

---

## Dependencies Making Network Calls

| Package | Purpose | Network Usage |
|---------|---------|---------------|
| `youtubei.js` | YouTube InnerTube client | All YouTube data |
| `electron-updater` | Auto-updates | GitHub/releases |
| `@xhayper/discord-rpc` | Discord RPC | Local Discord IPC |
| `yt-dlp` (implied) | Media downloading | Direct media URLs |

---

## Request Headers (InnerTube Standard)

```javascript
{
  'accept': '*/*',
  'accept-encoding': 'gzip, deflate',
  'content-type': 'application/json',
  'origin': 'https://www.youtube.com',
  'referer': 'https://www.youtube.com',
  'user-agent': '<client-specific>',
  'x-goog-authuser': '0',
  'x-origin': 'https://www.youtube.com'
}
```

---

## Streaming / Media

Media URLs are **signed** and returned by InnerTube `playback` endpoint, then accessed directly:
- `googlevideo.com` - Video/audio streams
- `yt3.ggpht.com` - Thumbnails/avatars
- `i.ytimg.com` - Video thumbnails

---

## Summary: All External Domains

| Domain | Purpose |
|--------|---------|
| `youtubei.googleapis.com` | InnerTube API (primary) |
| `www.youtube.com` | InnerTube API alt, base URLs |
| `music.youtube.com` | YouTube Music base |
| `suggestqueries-clients6.youtube.com` | Search suggestions |
| `www.googleapis.com` | OAuth, paid content |
| `www.google.com` | Connectivity check (generate_204) |
| `cloudflare.com` | Connectivity trace (cdn-cgi/trace) |
| `googlevideo.com` | Media streaming |
| `yt3.ggpht.com` | Thumbnails |
| `i.ytimg.com` | Video thumbnails |
| `github.com` | App updates |
| `discord.local` | Discord RPC (local) |

---

*Generated from static analysis of kernl AppImage (v1.0.811) - December 2026*