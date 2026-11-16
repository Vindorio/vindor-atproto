# vindor

A way in for **first-time government contractors**: the people on Reddit who can't land their first contract. Winning a federal contract mostly depends on having won one before. vindor shows newcomers the contracts where that matters least, and helps them team up for the rest.

**What a visitor does:**

1. Types what they do in plain words ("office cleaning"), picks a state and any certifications. No login.
2. Gets today's open federal contracts a company with no track record has a real shot at, each with reasons ("reserved for SDVOSBs like you", "the notice summary doesn't mention past performance", "similar awards are small: median $214K") and cautions ("closes in 4 days", "mentions a sole source").
3. Opens a contract's page: what similar work sold for, who's already looking to team on it, which companies subcontract this kind of work. The page is server-rendered so the link previews properly when shared.
4. Clicks "I'm going for this", signs in with Bluesky, and posts. The post is a record in their own atproto repo; it shows up on the contract page for anyone to find.

Reasons describe what a notice says. They never predict who wins. Teaming means one team submitting one offer; the product never carries prices between companies. That's the legal line: no price fields in public records, and no coordinating prices between bidders.

## How it works

Built on the [AT Protocol](https://atproto.com/articles/atproto-for-distsys-engineers) with a Kappa-style stream-processing backend:

```
USAspending / SAM.gov / Jetstream ──► ingesters ──► Kafka (canonical, retention = forever)
                                                       │ replayable consumers
                                                       ▼
                                          views in Postgres (rebuildable)
                                                       │
                                     site + XRPC API ──► members write records to their own PDS
```

- **Everything members post is public by default.** Posts are atproto records in the member's own repo (`io.vindor.teaming.*`, see `lexicons/`). Anyone can build another view on them.
- **Government data is free and fetched ourselves:** USAspending bulk subaward files and the SAM.gov public opportunities extract. No API keys.
- **Plain words become industry codes** through the Census Bureau's NAICS index (`priv/reference/`), cross-checked against what open notices are actually titled, so nobody has to know what NAICS is.
- **Everything explains itself:** `findNotices` and `searchPartners` return a reason for every point of score.
- **Teaming is a public two-sided handshake:** post `lookingFor` → others raise a hand (`interest`) → the lead writes a `team` listing members → each member writes a `membership` pointing back. Only both sides together count as confirmed.
- **Views are pure folds** (`event → SQL op`), so live consumption, a full replay from offset 0, and tests all run the same code.

## Layout

| Path | What |
|---|---|
| `lexicons/io/vindor/breakin/` | Query `findNotices` |
| `lexicons/io/vindor/teaming/` | Records `profile`, `lookingFor`, `interest`, `team`, `membership`; queries `searchPartners`, `getNotice`, `listNotifications` (not built yet); shared `defs` |
| `priv/static/` | The finder page (plain HTML, CSS, JS over the public API) |
| `priv/reference/` | Census NAICS 2022 index and code titles |
| `src/vindor/breakin.gleam` | Pure, explainable scoring for `findNotices` |
| `src/vindor/signals.gleam`, `price.gleam` | Wording signals in notice text; outlier-safe award price summaries |
| `src/vindor/match.gleam`, `setaside.gleam` | Scoring for `searchPartners`; set-aside codes → which certifications can prime them |
| `src/vindor/views/` | Folds: `notices` (SAM notices), `who_subs` (prime↔sub edges), `teaming_board` (member records, deletes, deactivations) |
| `src/vindor/consumer.gleam`, `store.gleam`, `db.gleam` | Kafka → Postgres views, offsets committed with each batch |
| `src/vindor/ingest/` | `sam_opportunities` and `usaspending` (CSV → envelopes), `jetstream_live` (network → log), `state` (change detection for daily snapshots) |
| `src/vindor/auth/` | atproto OAuth: handle/DID resolution, PAR + PKCE + DPoP, sessions, `vault` (stored tokens are encrypted) |
| `src/vindor/picks.gleam`, `stats.gleam` | Post drafts about a contract (Bluesky, Reddit); which posts bring members |
| `src/vindor/api/` | `router`, `finder` + `search` (queries), `pages` (contract, industry and join pages), `seo` (robots.txt, sitemaps), `account` (sign-in and posting) |
| `src/vindor/envelope.gleam`, `jetstream.gleam`, `teaming.gleam`, `log.gleam` | Event shape, Jetstream decoder, validate-on-read record decoders, Kafka client (brod) |
| `seed/teaming.jsonl` | Synthetic Jetstream events for the demo (profiles, posts, interest, a team) |
| `scripts/` | `fetch-sample-data.sh` (first load), `refresh.sh` (daily) |
| `docker-compose.yml` | Kafka (KRaft) and Postgres for local dev |
| `Dockerfile`, `deploy/` | The production image and one-server stack; see [`deploy/README.md`](deploy/README.md) |
| `design/card.html` | Source of the link-preview image `priv/static/card.png` (render at 1200×630) |

## Dev

Toolchain is pinned in `mise.toml` (Gleam 1.18.1, Erlang/OTP 29.1.2, rebar3, cmake).

```sh
mise install
gleam test

# sample data (no API keys): one month of all-agency subawards + SAM.gov opportunities
scripts/fetch-sample-data.sh

# load it into Kafka
docker compose up -d
gleam run -- ingest subawards data/subawards-2025-09/*.csv
gleam run -- ingest opportunities data/opportunities.utf8.csv
gleam run -- seed seed/teaming.jsonl        # synthetic teaming records (fake did:plc:seed… DIDs)

# build the Postgres views (rebuild = replay from offset 0; notices are
# folded into a copy and swapped in, so pages stay up meanwhile)
gleam run -- consume
gleam run -- rebuild notices

# run the site and API; also ingests io.vindor.* records from Jetstream and
# keeps the views following the log (--offline skips that)
gleam run -- serve
open http://127.0.0.1:8080/?q=janitorial&state=CO&certifications=sdvosb

curl 'localhost:8080/xrpc/io.vindor.breakin.findNotices?q=office+cleaning&certifications=small'
curl 'localhost:8080/xrpc/io.vindor.teaming.searchPartners?notice=abb4d95176944adfa211a5832b0901cc&seeking=prime'
curl 'localhost:8080/xrpc/io.vindor.teaming.getNotice?notice=abb4d95176944adfa211a5832b0901cc'

# every day: fetch the new SAM.gov extract, append only what changed
scripts/refresh.sh

# post drafts for today's best first-timer contracts, counts for a numbers
# post, and which posts bring members
gleam run -- picks --trade janitorial --state CO
gleam run -- numbers janitorial landscaping
gleam run -- stats

# dry-run the subaward fold on a file without Kafka
gleam run -- fold-csv path/to/All_Contracts_Subawards_*.csv
```

### Signing in locally

Use `http://127.0.0.1:8080`, not `localhost`: atproto's development OAuth client only redirects back to the loopback IP. Sign-in asks Bluesky for one permission, writing `io.vindor.teaming.*` records. If an account's server doesn't support granular permissions yet, set `VINDOR_OAUTH_SCOPE="atproto transition:generic"`.

| Variable | For |
|---|---|
| `VINDOR_PUBLIC_URL` | e.g. `https://vindor.io`. Switches sign-in to the hosted client (`/oauth/client-metadata.json`). |
| `VINDOR_SECRET_KEY` | Signs session cookies and encrypts stored tokens. Without it, every restart signs everyone out. |
| `VINDOR_OAUTH_SCOPE` | Overrides the permissions requested at sign-in. |
| `VINDOR_PG_HOST`, `VINDOR_PG_PASSWORD`, `VINDOR_KAFKA_HOST`, `VINDOR_KAFKA_PORT`, `VINDOR_BIND` | Where Postgres and Kafka are and which address to listen on. Defaults suit local dev; `deploy/compose.yml` sets them. |

### Sharing and measuring

Every page carries link-preview tags, so a link pasted into Bluesky or Reddit shows a title, a summary and `priv/static/card.png`. A link to a search (`/?q=janitorial&state=CO`) previews as what the search found.

Links in posts carry `?from=reddit` or `?from=bluesky`. The first tag a visitor arrives with is kept in a cookie and recorded at their first sign-in; `gleam run -- stats` shows arrivals, members and posts per source.

### Before this goes on the public internet

Done:

- Members' tokens and keys are encrypted before they are stored (`auth/vault.gleam`), with a key derived from `VINDOR_SECRET_KEY`.
- Sign-in only fetches `https` addresses that resolve to public internet addresses, so a crafted handle can't point vindor at its own network. The name is looked up again when the request is made, so a domain that changes its answer between the two lookups could still get through.
- The join page shows fixed messages chosen by an error code, never text from the address.
- `rebuild notices` folds into a copy in a `rebuild` schema and swaps it in with one transaction, so contract pages never 404 mid-rebuild (`db.start_shadow` / `db.swap_shadow`).
- Search engines get `robots.txt`, a sitemap of open first-timer contracts and industry pages (`api/seo.gleam`), and `noindex` on closed contracts, thin industry pages and searches. See `deploy/README.md`.

Still open:

- Rebuilding `subs` or `teaming` still empties them first (teaming takes seconds).
- No rate limiting, and no backups of the Kafka volume.
- The local seed members must never be loaded into a public deployment.
