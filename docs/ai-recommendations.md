# AI recommendations (Section I)

KERNL's recommendation engine is fully on-device. It learns from listening
events, keeps a small derived taste profile, ranks candidates with an
interpretable linear formula, and applies diversity constraints before tracks
are added to the queue.

## Components

| File | Responsibility |
| --- | --- |
| `lib/services/reco/listening_log.dart` | Append-only SQLite event log, 12-month retention, daily/weekly roll-ups |
| `lib/services/reco/taste_profile.dart` | Decayed affinities, time-of-day/weekday patterns, co-listening graph, discovery appetite, explicit "not interested" feedback |
| `lib/services/reco/ranker.dart` | `RecoConfig`, score formula, 48h repeat penalty, MMR, artist cap, exploration quota, `why()` explanations |
| `lib/services/reco/queue_curator.dart` | Source aggregation, hard exclusions, segment assembly, "Why this?" reasons |

## Storage

Events are written to `kernl_listening_events.db` in the app's databases
directory. Table `listening_events` has indexes on:

- `last_played DESC` (retention and recency queries)
- `(track_id, source, last_played DESC)` (per-track affinity)
- `(artist, last_played DESC)` (artist affinity)

Columns mirror `ListeningEvent`: track/source/title/artist, listen percent,
completion, timestamp (epoch ms), surface, early-skip/replay/playlist flags and
`not_interested`.

`ListeningLog.compactOldEvents()` deletes rows older than **365 days** on
startup. There is no longer a 5,000-event SharedPreferences cap: the legacy
`kernl_listening_log` preference is imported once into SQLite (then removed)
when the new database is empty. The in-memory cache is rebuilt from SQLite on
`init()`; `recordPlay()` calls `init()` automatically and serialises writes.

`dailyAggregates()` and `weeklyAggregates()` return local-time buckets with
plays, completions, skips, explicit exclusions, unique tracks/artists and
average listen percentage. The pure helper `aggregateListeningEvents()` is used
for both the log methods and tests.

## Taste profile

Each event contributes a decayed score (30-day half-life):

| Outcome | Weight |
| --- | --- |
| Completed play (>=80%) | +1.0 |
| Skipped early | -1.0 |
| Skipped mid-way | -0.5 |
| Replay | +0.5 (added) |
| Added to playlist | +0.5 (added) |
| Explicit "not interested" | -2.0 (and hard-excluded) |

Derived signals cached in `TasteProfile`:

- **Artist/track affinity**: decayed sums, normalised to `[0, 1]`.
- **Time-of-day and weekday patterns**: positive listens per hour/weekday,
  normalised around a neutral `0.5`.
- **Co-listening graph**: pairwise track co-occurrence within the same day and
  surface, normalised as `count / (count + 4)`.
- **Discovery appetite**: share of novel tracks/artists in recent history,
  blended to `[0.05, 0.95]` (`0.35` with no history).
- **Not-interested set**: explicit feedback plus legacy 7-day early skips.

The cache is rebuilt on first use and after every **10** new plays. Explicit
feedback forces an immediate rebuild.

## Ranking formula

`RecoConfig` exposes all weights. Default weights (each component is `[0, 1]`):

| Component | Weight |
| --- | ---: |
| Artist affinity | 18 |
| Track affinity | 12 |
| Co-listening with seed | 14 |
| Time of day | 8 |
| Weekday | 6 |
| Discovery appetite ↔ novelty fit | 8 |
| Recency | 8 |
| Novelty | 10 |
| Seed title similarity | 10 |
| Seed artist similarity | 10 |
| Duration fit | 6 |
| Source confidence | 4 |

```
score = Σ(weightᵢ × componentᵢ)
      + keyword bonus (4)
      - keyword penalties (8 each)
      - repeat penalty (60 if last play < 48h ago)
```

`RecoScore` exposes `values`, `contributions`, `adjustments` and `total` so
every decision can be audited. `StreamRanker.why(trackId)` (and `whyFor`) turn
the largest contributions into human-readable reasons such as "Because you
often listen to Fav Artist and it suits your listening at this hour".

## Diversity and constraints

- **MMR**: `λ = 0.7`, relevance minus title similarity to already-selected
  tracks.
- **Hard artist cap**: at most **2** tracks per canonical artist per ranked
  segment. The curator re-checks the cap while assembling the queue.
- **Exploration share**: default **25%**; `StreamRanker` swaps low-ranked
  familiar picks for novel ones, and `RuleBasedCurator` reserves the same share
  inside each segment.
- **48-hour penalty**: a repeated track is scored 60 points lower; the curator
  also hard-filters tracks played in the last 48 hours, explicit
  "not interested" tracks, disliked tracks and tracks already in the queue.
- **Max results** 50, **segment size** 3 by default.

## Privacy

- No listening event, inferred profile or reason is uploaded by this module.
- Candidate sources (Invidious/Deezer) are only queried for public track
  metadata; they receive the current track's title/artist, never the event log.
- Explicit "not interested" is stored locally alongside other events and can
  be removed with `ListeningLog.clear()`.
- Retention is bounded at 12 months; daily/weekly aggregates are computed on
  demand and are not persisted separately.
- Tests use `ListeningLog.withStore(InMemoryListeningEventStore(), clock: ...)`,
  so no plugin, network or user data is needed to verify the algorithm.
