-- Отпечаток базы для сверки переноса: число строк каждой таблицы, версия миграций,
-- все головы change_stream и хеш содержимого операций. Одинаков в Postgres 16 и 17.
\set QUIET on
\pset format unaligned
\pset tuples_only on
set timezone = 'UTC';
set datestyle = 'ISO';
set extra_float_digits = 1;
select format('select %L, count(*) from public.%I', tablename, tablename)
  from pg_tables where schemaname = 'public' order by tablename collate "C" \gexec
select 'migration', version, dirty from schema_migrations;
select to_regclass('public.change_stream') is not null as wallet \gset
\if :wallet
select 'head', kind, md5(id::text), seq, purged_seq from change_stream order by kind collate "C", id;
select 'operations', count(*), md5(string_agg(md5(o::text), '' order by md5(o::text))) from operation o;
\endif
