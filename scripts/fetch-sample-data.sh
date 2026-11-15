#!/usr/bin/env bash
# Fetch the POC sample data into ./data (gitignored). No API keys needed.
#   1. USAspending: all-agency procurement subawards for one month (~17k rows, ~30 MB)
#   2. SAM.gov: the public Contract Opportunities extract (~70k active notices, ~210 MB)
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p data
START=${START:-2025-09-01}
END=${END:-2025-09-30}

echo "requesting USAspending subawards $START..$END (takes ~5-10 min to generate)"
req=$(curl -sf -X POST https://api.usaspending.gov/api/v2/bulk_download/awards/ \
  -H 'Content-Type: application/json' \
  -d "{\"filters\":{\"sub_award_types\":[\"procurement\"],\"date_type\":\"action_date\",\"date_range\":{\"start_date\":\"$START\",\"end_date\":\"$END\"},\"agencies\":[{\"type\":\"awarding\",\"tier\":\"toptier\",\"name\":\"All\"}]},\"file_format\":\"csv\"}")
status_url=$(jq -r .status_url <<<"$req")
file_url=$(jq -r .file_url <<<"$req")

echo "downloading SAM.gov opportunities extract"
curl -sfL 'https://sam.gov/api/prod/fileextractservices/v1/api/download/Contract%20Opportunities/datagov/ContractOpportunitiesFullCSV.csv?privacy=Public' \
  -o data/opportunities.cp1252.csv
# SAM publishes this file in Windows-1252; Gleam needs UTF-8.
iconv -c -f WINDOWS-1252 -t UTF-8 data/opportunities.cp1252.csv > data/opportunities.utf8.csv
rm data/opportunities.cp1252.csv

until [ "$(curl -sf "$status_url" | jq -r .status)" = finished ]; do sleep 15; done
dir="data/subawards-${START:0:7}"
curl -sf "$file_url" -o "$dir.zip"
mkdir -p "$dir" && unzip -oq "$dir.zip" -d "$dir"
ls -la "$dir" data/opportunities.utf8.csv
