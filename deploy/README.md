# Putting the free finder on find.vindor.io

The free finder is its own site on its own subdomain. `vindor.io` stays the paid Rails app; neither calls the other. The finder links to the paid product, and the paid product may link back.

One server runs everything: Kafka (the log), Postgres (the views), the app, and Caddy in front for HTTPS. Only Caddy is reachable from outside.

Nothing here has been run on a real server yet. The image builds and the site has been exercised locally; the first deployment is the test of the rest.

## You need

- A Linux server with Docker and at least 4 GB of memory. The daily refresh reads a 200 MB file into memory; this size is an estimate, not a measurement.
- A DNS `A` record for `find.vindor.io` pointing at it (at Namecheap: Advanced DNS → Add new record → A Record, host `find`, value the server's IP). Ports 80 and 443 open. Leave the `vindor.io` and `www` records alone: they belong to the Rails app.

## First start

```sh
git clone <this repo> && cd atproto
cp deploy/.env.example deploy/.env      # fill in the two secrets
docker compose -f deploy/compose.yml --env-file deploy/.env up -d --build
```

Caddy fetches the HTTPS certificate on its own once the DNS records resolve.

Then load today's contracts (about 200 MB to download, several minutes to load):

```sh
docker compose -f deploy/compose.yml exec app /app/scripts/refresh.sh
```

The site fills in within a minute or so of that finishing.

**Never run `seed` here.** The seed file holds made-up members for local development. On a public page they would be a lie.

## Every day

Add to the server's crontab:

```
15 6 * * *  cd /path/to/atproto && docker compose -f deploy/compose.yml exec -T app /app/scripts/refresh.sh >> /var/log/vindor-refresh.log 2>&1
```

A second run on the same day appends nothing. A download that looks cut short is refused and yesterday's data stays.

## Check it

- `https://find.vindor.io/` loads and a search returns contracts.
- `https://find.vindor.io/oauth/client-metadata.json` returns JSON. Bluesky reads this when someone signs in.
- Sign in with a real account, click "I'm going for this", see the post appear on the contract page.
- Paste a contract link into a Bluesky draft: the card shows a title, summary and image.
- `docker compose -f deploy/compose.yml exec app sh /app/entrypoint.sh run stats` prints the sources table.

## Search engines

The site publishes everything a crawler needs:

- `/robots.txt` allows contract and industry pages, blocks sign-in and the API, and names the sitemap.
- `/sitemap.xml` is an index of `/sitemaps/notices-<n>.xml` (at most 50,000 contracts each) and `/sitemaps/trades.xml`.
- Listed contracts are the ones a first-timer can bid on: open, reserved for small business, not promised to one company. A contract leaves the sitemap the day it closes; its page stays up for its award history but says `noindex`.
- Industry pages (`/trade/<industry code>`) are listed and indexed once they have 5 such contracts. Searches (`/?q=…`) say `noindex`.
- Contract pages may be cached for 10 minutes, industry pages for an hour and sitemaps for a day. Addresses with a query string are never cached.

Once the site is up, tell Google about it:

1. In Google Search Console, add a **Domain** property for `find.vindor.io`.
2. Google shows a `TXT` record. At Namecheap: Advanced DNS → Add new record → TXT Record, host `find`, value as shown. Click Verify once it's saved (it can take an hour).
3. In Search Console, Sitemaps → submit `https://find.vindor.io/sitemap.xml`.
4. URL Inspection on one contract page and one industry page → Request indexing.
5. At days 7, 30 and 60, note Pages → Indexed and Performance → Clicks. Those replace the guessed visits per page in the growth model.

Bing Webmaster Tools can import the site from Search Console in one step.

## Settings

| Variable | What it does |
|---|---|
| `VINDOR_DOMAIN` | The site's domain. Default `find.vindor.io`. |
| `VINDOR_SECRET_KEY` | Signs session cookies and seals members' stored tokens. Changing it signs everyone out. |
| `POSTGRES_PASSWORD` | Database password, used by Postgres and the app. |

## Known gaps

- **Rebuilding `subs` or `teaming` empties them first.** Teaming takes seconds; during it, contract pages show no teammates. `rebuild notices` is safe to run any time: it folds into a copy and swaps it in at the end.
- **No backups.** The Kafka volume is the system of record for members' posts as vindor saw them (the originals stay in members' own accounts) and for the government data history. Back up the `kafka-data` volume.
- **No rate limiting** on the search endpoint or sign-in.
- **The "companies already subcontracting" section is empty** until subaward data is loaded (`ingest subawards`, see the main README). The rest of the site doesn't depend on it.
- **Sign-in address check.** Sign-in refuses to fetch addresses on private networks, but the name is looked up again when the request is made, so a domain that changes its answer between the two lookups could get through.
