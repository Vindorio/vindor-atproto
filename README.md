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
- **Views are pure folds** (`event → SQL op`), so live consumption, a full replay from offset 0, and tests all run the same code.

Background research: [`research/prior-art.md`](research/prior-art.md).

## Layout

| Path | What |
|---|---|
| `lexicons/io/vindor/teaming/` | `profile`, `lookingFor`, `interest` (plus shared `defs`) |
| `src/vindor/envelope.gleam` | The single event shape written to every topic |
| `src/vindor/ingest/usaspending.gleam` | Subaward CSV row → envelope (drops personal columns) |
| `src/vindor/jetstream.gleam` | Jetstream event decoder, subscribe URL and cursor rewind |
| `src/vindor/teaming.gleam` | Validate-on-read decoders for our lexicons |
| `src/vindor/views/who_subs.gleam` | Prime↔sub edges with data-quality flags |
| `src/vindor/views/teaming_board.gleam` | Looking-for / interest / profile fold, with deletes and deactivations |
| `src/vindor/log.gleam` + `src/vindor_brod_ffi.erl` | Kafka client (brod) |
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
gleam run -- replay-subawards

# dry-run the subaward fold on a file without Kafka
gleam run -- fold-csv path/to/All_Contracts_Subawards_*.csv

# check the Jetstream decoder against live traffic
gleam run -- jetstream-probe app.bsky.feed.post 300
```
