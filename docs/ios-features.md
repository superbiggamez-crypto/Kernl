# iOS system features

All features below are iOS 15+, entitlement-free, and local/optional. They are
initialised after the first frame through `KernlFeatures.instance.init()`.

## Home Screen Quick Actions

`QuickActionsHandler.swift` installs Play/Pause, Search, and DJ shortcuts and
caches a cold-launch action until Dart installs its method-channel handler.

## CoreSpotlight

`SpotlightHandler.swift` indexes history tracks and playlists with
`CSSearchableIndex.default()`. Nothing is uploaded. Opening an indexed track
(`track:<source>:<id>`) resumes it from history without a network lookup.

## Handoff

`HandoffHandler.swift` publishes `com.kernl.playing` NSUserActivity with the
current title/artist. No `webpageURL` is set, so no Associated Domains
entitlement is required.

## Share sheet

`ShareHandler.swift` presents `UIActivityViewController` for the current track.
No extra package is needed.

## Local notifications

`NotificationHandler.swift` requests permission only the first time a next-track
notification is scheduled. Only one pending notification is kept.

## Picture in Picture

`PiPHandler.swift` uses `AVPictureInPictureController` where supported. It is
available only on a physical iOS 15+ device with a video layer; unsupported
devices receive a safe no-op.

## State restoration

Last tab, route, and player position are stored as one JSON blob in
SharedPreferences and restored after `KernlFeatures.init()`.

## Accessibility and layout

- `KernlVoiceOverActions` exposes Play/Pause, Next, and Open queue as VoiceOver
  custom actions on the mini player and full player.
- `KernlHoverCard` adds pointer-hover affordances without changing touch input.
- `KernlResponsiveShell` switches to a two-column NavigationRail on iPad/wide
  windows while keeping bottom navigation on compact screens.
- `KernlStatusBarStyle` applies light status-bar content on dark player surfaces.
- `showKernlDetentSheet` uses native iOS 15 detents where available and falls
  back to a Material bottom sheet elsewhere.

## Version gating

`KernlVersionGate.detect()` asks the native helper for OS version and device
type. Features are individually gated so older versions and simulators fail
softly.
