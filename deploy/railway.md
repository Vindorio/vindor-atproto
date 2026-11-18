# Running the finder on Railway

The finder runs in the Railway project `vindor`, environment `production`, next to the Rails app. It has four services in us-west2. They share nothing with the Rails app's services.

| Service | Source | What it does |
|---|---|---|
| `finder` | GitHub `Vindorio/vindor-atproto`, branch `main` (Dockerfile) | The site and XRPC API on port 8080. Follows the Kafka log into Postgres and ingests `io.vindor.*` records from Jetstream. |
| `finder-refresh` | same repo, start command `/app/scripts/refresh.sh` | Cron at `15 6 * * *` (UTC). Fetches the SAM.gov extract and appends what changed to Kafka. |
| `finder-kafka` | image `apache/kafka:4.4.0` | The log, single-node KRaft. Volume `finder-kafka-data` at `/var/lib/kafka/data`. |
| `finder-postgres` | image `postgres:18.7-alpine` | The views. Volume `finder-pg-data` at `/var/lib/postgresql`. |

**Domains:**
- The public URL for now is `https://finder-production-596a9939.up.railway.app`.
- `find.vindor.io` is attached as a custom domain once its CNAME and TXT records are set at Namecheap. When it is, set `VINDOR_PUBLIC_URL` on `finder` to `https://find.vindor.io`. Sign-in and the sitemap use it.

**Code:**
- Tangled is the code's home. `origin` has two push URLs, Tangled and GitHub, so one `git push` updates both.
- Railway deploys `finder` and `finder-refresh` on every push to GitHub `main`.

## Settings that matter

**finder-kafka**

- **`RAILWAY_RUN_UID=0`:** Railway volumes are owned by root, and the image runs as `appuser` otherwise.
- **`KAFKA_LOG_DIRS=/var/lib/kafka/data/logs`:** keeps the log on the volume. The image defaults to `/tmp`, which is lost on every deploy. It is a subfolder because the volume root can hold `lost+found`.
- **`KAFKA_ADVERTISED_LISTENERS=INTERNAL://finder-kafka.railway.internal:9092`:** the private network name. The other `KAFKA_*` variables match `deploy/compose.yml`.
- **The start command creates the topics** after the broker is up, then runs the image's normal entrypoint. They are created with `--if-not-exists`, keep data forever, and have 3 partitions:
  ```
  bash -c '( until /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --list >/dev/null 2>&1; do sleep 3; done; for t in gov.subaward.v1 gov.opportunity.v1 gov.entity.v1 at.record.v1; do /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --create --if-not-exists --topic "$t" --partitions 3 --replication-factor 1 --config retention.ms=-1 --config retention.bytes=-1; done; echo "topics ready" ) & exec /__cacert_entrypoint.sh /etc/kafka/docker/run'
  ```

**finder-postgres**

- `POSTGRES_USER=vindor` and `POSTGRES_DB=vindor`, because the app expects both names (`src/vindor/db.gleam`).
- `POSTGRES_PASSWORD` is a random value. The other services reference it as `${{finder-postgres.POSTGRES_PASSWORD}}`.

**finder**

- **Network:** `PORT=8080` and `VINDOR_BIND=0.0.0.0`.
- **Connections:** `VINDOR_PG_HOST=finder-postgres.railway.internal`, `VINDOR_KAFKA_HOST=finder-kafka.railway.internal`, `VINDOR_KAFKA_PORT=9092`, and `VINDOR_PG_PASSWORD` set as a reference.
- **Public address and sessions:** `VINDOR_PUBLIC_URL` and `VINDOR_SECRET_KEY`. Changing the secret key signs everyone out.
- **Checks:** the healthcheck is `/`, and the restart policy is always.

**finder-refresh**

- The same `VINDOR_PG_*` and `VINDOR_KAFKA_*` variables as `finder`.
- Restart policy never. The cron re-runs it.

## Everyday jobs

- **Run the refresh now:** `finder-refresh` → Deployments → Run now. Or remove the cron schedule and redeploy, which runs it once.
- **Logs:** Railway dashboard, or `railway logs --service finder`.
- **Run a one-off command** such as `stats`, `rebuild notices` or `ingest subawards …`: `railway ssh --service finder`, then `sh /app/entrypoint.sh run <command>`.
- **Never run `seed`** here. The seed file holds made-up members.

## Known gaps

These are the same as in `deploy/README.md`:
- There are no backups of `finder-kafka-data`.
- There is no rate limiting.
- The subaward data isn't loaded yet.
