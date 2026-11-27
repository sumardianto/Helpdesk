#!/bin/sh
# Uji database di PostgreSQL lokal (tanpa Supabase)
DIR=$(cd "$(dirname "$0")/.." && pwd)
"$DIR/test/reset-db.sh" && su postgres -c "psql -X -d ${DB:-hdweb}" < "$DIR/test/db-test.sql"
