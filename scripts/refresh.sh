#!/usr/bin/env bash
# Daily refresh of open contract notices. Downloads today's SAM.gov extract
# and appends only what changed to Kafka; a running `gleam run -- serve`
# picks the changes up within a minute. Safe to run as often as you like:
# a second run on the same day appends nothing.
#
#   crontab:  15 6 * * *  /path/to/repo/scripts/refresh.sh >> /var/log/vindor-refresh.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p data
tmp=data/opportunities.download.csv

curl -sfL 'https://sam.gov/api/prod/fileextractservices/v1/api/download/Contract%20Opportunities/datagov/ContractOpportunitiesFullCSV.csv?privacy=Public' -o "$tmp"

# A short file means the download failed part-way; keep yesterday's data.
size=$(stat -c %s "$tmp")
if [ "$size" -lt 50000000 ]; then
  echo "refresh: download is only $size bytes, keeping the previous snapshot" >&2
  rm -f "$tmp"
  exit 1
fi

# SAM publishes this file in Windows-1252; Gleam needs UTF-8.
iconv -c -f WINDOWS-1252 -t UTF-8 "$tmp" > data/opportunities.utf8.csv
rm -f "$tmp"

# In the deployed container there is no gleam, only the built app.
${VINDOR_CMD:-gleam run --} ingest opportunities data/opportunities.utf8.csv
