# vindor

An open teaming network for **first-time government contractors**: the people on Reddit who can't land their first contract. It shows where newcomers can realistically get in (as subs, micro-purchase vendors, or small-dollar primes) and lets them post "looking for a prime / sub / partner" and find each other.

Built on the [AT Protocol](https://atproto.com/articles/atproto-for-distsys-engineers) with a Kappa-style stream-processing backend:

```
USAspending / SAM.gov / Jetstream ──► ingesters ──► Kafka (canonical, retention = forever)
                                                       │ replayable consumers
                                                       ▼
                                          views in Postgres (rebuildable)
                                                       │
                                          query API + web UI ──► users write records to their own PDS
```

- **Everything users post is public by default.** Posts are atproto records in the user's own repo (`io.vindor.teaming.*`, see `lexicons/`). Anyone can build another view on them.
- **Government data is free and fetched ourselves:** USAspending bulk subaward files, the SAM.gov subcontract API and the SAM.gov opportunities API.
- **Teaming is a public two-sided handshake:** post `lookingFor` → others raise a hand (`interest`) → the lead writes a `team` listing members → each member writes a `membership` pointing back. Only both sides together count as confirmed.
- **Search explains itself:** `searchPartners` ranks vindor members *and* real primes that subcontract in your NAICS (from subaward data), and every result lists why it matched.
- **Views are pure folds** (`event → SQL op`), so live consumption, a full replay from offset 0, and tests all run the same code.

Background research: [`research/prior-art.md`](research/prior-art.md).

## Layout

| Path | What |
|---|---|
| `lexicons/io/vindor/teaming/` | Records `profile`, `lookingFor`, `interest`, `team`, `membership`; queries `searchPartners`, `getNotice`, `listNotifications`; shared `defs` |
| `src/vindor/envelope.gleam` | The single event shape written to every topic |
| `src/vindor/ingest/usaspending.gleam` | Subaward CSV row → envelope (drops personal columns) |
| `src/vindor/jetstream.gleam` | Jetstream event decoder, subscribe URL and cursor rewind |
| `src/vindor/teaming.gleam` | Validate-on-read decoders for our lexicons |
| `src/vindor/views/who_subs.gleam` | Prime↔sub edges with data-quality flags |
| `src/vindor/views/teaming_board.gleam` | Looking-for / interest / profile fold, with deletes and deactivations |
| `src/vindor/log.gleam` + `src/vindor_brod_ffi.erl` | Kafka client (brod) |
| `src/vindor/setaside.gleam` | SAM set-aside codes → which certifications can prime them |
| `src/vindor/match.gleam` | Pure, explainable scoring for searchPartners |
| `src/vindor/consumer.gleam` + `store.gleam` + `db.gleam` | Kafka → Postgres views, offsets committed with each batch |
| `src/vindor/api/` | XRPC endpoints (`searchPartners`, `getNotice`) |
| `seed/teaming.jsonl` | Synthetic Jetstream events for the demo (profiles, posts, interest, a team) |
| `docker-compose.yml` | Kafka (KRaft) and Postgres for local dev |

## Dev

Toolchain is pinned in `mise.toml` (Gleam 1.18.1, Erlang/OTP 29.1.2, rebar3, cmake).

```sh
mise install
gleam test

# sample data (no API keys): one month of all-agency subawards + SAM.gov opportunities
scripts/fetch-sample-data.sh

# load it into Kafka, then replay the subaward topic from offset 0
docker compose up -d
gleam run -- ingest subawards data/subawards-2025-09/*.csv
gleam run -- ingest opportunities data/opportunities.utf8.csv
gleam run -- seed seed/teaming.jsonl        # synthetic teaming records (fake did:plc:seed… DIDs)

# build the Postgres views (rebuild = wipe and replay from offset 0)
gleam run -- consume
gleam run -- rebuild teaming

# serve the XRPC queries on :8080
gleam run -- serve
curl 'localhost:8080/xrpc/io.vindor.teaming.searchPartners?notice=abb4d95176944adfa211a5832b0901cc&seeking=prime'
curl 'localhost:8080/xrpc/io.vindor.teaming.getNotice?notice=abb4d95176944adfa211a5832b0901cc'

# dry-run the subaward fold on a file without Kafka
gleam run -- fold-csv path/to/All_Contracts_Subawards_*.csv

# check the Jetstream decoder against live traffic
gleam run -- jetstream-probe app.bsky.feed.post 300
```
