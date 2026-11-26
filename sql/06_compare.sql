-- Before/after table for two benchmark runs, signed-in user only.
-- Usage: psql -v before=naive -v after=optimized -f sql/06_compare.sql

\set ON_ERROR_STOP on

\echo Rows the signed-in user can see (must be identical):
select table_name,
       b.visible_rows as before_rows,
       a.visible_rows as after_rows,
       case when a.fingerprint = b.fingerprint then 'identical' else 'DIFFERENT' end as same_rows
from (select * from bench.visibility where label = :'after') a
join (select * from bench.visibility where label = :'before') b using (table_name)
order by table_name desc;

\echo Signed-in user, milliseconds (median of 8):

select screen,
       b.median_ms as before_ms,
       a.median_ms as after_ms,
       case
         when b.median_ms is null then 'new'
         when a.median_ms <= b.median_ms * 0.5
           then round(b.median_ms / nullif(a.median_ms, 0)) || 'x faster'
         when a.median_ms >= b.median_ms * 2
           then round(a.median_ms / nullif(b.median_ms, 0)) || 'x slower'
         else 'about the same'
       end as change
from (select * from bench.results where label = :'after' and caller = 'signed-in user') a
left join (select * from bench.results where label = :'before' and caller = 'signed-in user') b
  using (screen)
order by a.ord;
