#!/usr/bin/env bash
# Builds the schema, loads the synthetic volume, and measures the screens with
# the naive policies and then with the optimized ones.
#
# Uses the standard libpq variables: PGHOST, PGPORT, PGUSER, PGDATABASE.
# Run it against a disposable local database: it drops the app and bench schemas.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p results
export PGOPTIONS="-c client_min_messages=warning"

PSQL="psql -X -q -v ON_ERROR_STOP=1"

$PSQL -f sql/01_schema.sql
$PSQL -f sql/02_policies_naive.sql
$PSQL -f sql/03_volume.sql
$PSQL -v label=naive -f sql/05_benchmark.sql | tee results/naive.txt
$PSQL -f sql/04_policies_optimized.sql
$PSQL -v label=optimized -f sql/05_benchmark.sql | tee results/optimized.txt
$PSQL -v before=naive -v after=optimized -f sql/06_compare.sql | tee results/comparison.txt
