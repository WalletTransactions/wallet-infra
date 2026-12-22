#!/bin/sh
# Роли и базы спутника: wallet-ai и wallet-docs. Те же права, что в
# infra/db/init-db.sh: владелец — мигратор, у сервисов только DML. Идемпотентен.
set -eu
psql -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d postgres \
     -v dumpuser="$DUMPER_POSTGRES_USER" -v dumppass="$DUMPER_POSTGRES_PASSWORD" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'dumpuser', :'dumppass')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'dumpuser')\gexec
GRANT pg_read_all_data TO :"dumpuser";
SQL
create() {
    psql -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d postgres \
         -v u="$1" -v p="$2" -v db="$3" -v dumpuser="$DUMPER_POSTGRES_USER" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'u', :'p')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'u')\gexec
SELECT format('CREATE DATABASE %I', :'db')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db')\gexec
REVOKE CONNECT ON DATABASE :"db" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"db" TO :"u", :"dumpuser";
SQL
    psql -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d "$3" -v u="$1" <<'SQL'
GRANT USAGE ON SCHEMA public TO :"u";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO :"u";
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE ON SEQUENCES TO :"u";
SQL
}
create "$AI_POSTGRES_USER" "$AI_POSTGRES_PASSWORD" "$AI_POSTGRES_DB"
create "$DOCS_POSTGRES_USER" "$DOCS_POSTGRES_PASSWORD" "$DOCS_POSTGRES_DB"
psql -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d "$DOCS_POSTGRES_DB" -c 'CREATE EXTENSION IF NOT EXISTS vector'
# Пустая база под реплику prod и роль отчётов: wallet-report стартует и до первой копии.
# Наполняет и пересоздаёт её replica.sh.
psql -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d postgres -v p="$READER_POSTGRES_PASSWORD" <<'SQL'
SELECT 'CREATE ROLE wallet_reader' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'wallet_reader')\gexec
ALTER ROLE wallet_reader LOGIN PASSWORD :'p';
SELECT 'CREATE DATABASE wallet_replica' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'wallet_replica')\gexec
REVOKE CONNECT ON DATABASE wallet_replica FROM PUBLIC;
GRANT CONNECT ON DATABASE wallet_replica TO wallet_reader;
SQL
