#!/bin/sh
# Buat ulang database uji lokal: stub Supabase + 01-setup.sql
set -e
DB=${DB:-hdweb}
DIR=$(cd "$(dirname "$0")/.." && pwd)
su postgres -c "psql -q -c 'drop database if exists $DB' -c 'create database $DB'" >/dev/null
su postgres -c "psql -q -v ON_ERROR_STOP=1 -d $DB" < "$DIR/test/supabase-stub.sql"
su postgres -c "psql -q -v ON_ERROR_STOP=1 -d $DB" < "$DIR/supabase/01-setup.sql"
