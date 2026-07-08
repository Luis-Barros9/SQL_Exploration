-- explore step (new schema)
-- Applies join commutativity + associativity over groups of kind 'Join'.
-- New expressions are inserted into expression + expression_input + expression_scalar.

-- set ops for arrays, ordered for presentation

drop function if exists aunion(anyarray, anyarray);
drop function if exists aintersect(anyarray, anyarray);
drop function if exists aexcept(anyarray, anyarray);
drop function if exists get_join_base();
drop function if exists get_assoc_join_base(regclass);
drop function if exists get_base_table(varchar);

CREATE EXTENSION IF NOT EXISTS intarray;


CREATE OR REPLACE FUNCTION aunion(a ANYARRAY, b ANYARRAY) RETURNS ANYARRAY AS $$
BEGIN
    RETURN (select array_agg(u.v) from (select intersection.v from
            (select unnest(a) as v union select unnest(b) as v) as intersection
            order by intersection.v) as u);
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION aintersect(a ANYARRAY, b ANYARRAY) RETURNS ANYARRAY AS $$
BEGIN
    RETURN (select array_agg(u.v) from (select intersection.v from
        (select unnest(a) as v intersect select unnest(b) as v) as intersection
        order by intersection.v) as u);
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION aexcept(a ANYARRAY, b ANYARRAY) RETURNS ANYARRAY AS $$
BEGIN
    RETURN (select array_agg(u.v) from (select v from
        (select unnest(a) as v except select unnest(b) as v) as intersection
        order by intersection.v) as u);
END;
$$ LANGUAGE plpgsql;

-- ALTERADO: root_scalar_id passa de int para uuid



-- Estranhamente alterar funçoes de plpgsql para sql piorou o tempo de execuçao

-- ALTERADO: Tipos de retorno passam de int para uuid
-- ao alterar para sql piorou???, nao percebi pq
create or replace function get_join_base()
returns table(
    expr_id uuid,
    gid uuid,
    kind varchar(50),
    metadata varchar(255),
    lchild uuid,
    rchild uuid
)
language plpgsql
stable
as $$
begin
    return query execute $sql$
        with join_expr_seed as (
            select
                g.id as expr_id, g.id as gid,
                g.kind, g.metadata
            from memo_group g
            where g.kind = 'Join'
            union all
            select
                e.id as expr_id, e.group_id as gid,
                e.kind, coalesce(e.metadata, g.metadata) as metadata
            from expression e
            join memo_group g
                on g.id = e.group_id
               and g.kind = 'Join'
            where e.kind = 'Join'
        ),
        project_expr_seed as (
            select
                g.id as expr_id, g.id as gid,
                g.kind, g.metadata
            from memo_group g
            where g.kind = 'Project'
            union all
            select
                e.id as expr_id, e.group_id as gid,
                e.kind, coalesce(e.metadata, g.metadata) as metadata
            from expression e
            join memo_group g
                on g.id = e.group_id
               and g.kind = 'Project'
            where e.kind = 'Project'
        ),
        project_join_map as (
            select distinct
                p.gid as project_gid, jb.gid as effective_gid
            from project_expr_seed p
            join expression_input pei
                on pei.expression_id = p.expr_id
               and pei.position = 0
            join memo_group childg
                on childg.id = pei.input_group
               and childg.kind = 'Join'
            join join_expr_seed jb
                on jb.gid = childg.id
               and jb.kind = 'Join'
            where p.kind = 'Project'
        )
        select
            s.expr_id, s.gid, s.kind, s.metadata,
            coalesce(pm0.effective_gid, ei0.input_group) as lchild,
            coalesce(pm1.effective_gid, ei1.input_group) as rchild
        from join_expr_seed s
        -- JOIN para obter o filho esquerdo (position = 0)
        join expression_input ei0 
            on ei0.expression_id = s.expr_id 
           and ei0.position = 0
        -- JOIN para obter o filho direito (position = 1)
        join expression_input ei1 
            on ei1.expression_id = s.expr_id 
           and ei1.position = 1
        -- Mapear os projetos (se existirem) para cada lado
        left join project_join_map pm0 
            on pm0.project_gid = ei0.input_group
        left join project_join_map pm1 
            on pm1.project_gid = ei1.input_group
    $sql$;
end;
$$;

-- ALTERADO: Tipos de retorno passam de int para uuid
create or replace function get_assoc_join_base(join_base_table regclass)
returns table(
    expr_id uuid,
    gid uuid,
    kind varchar(50),
    metadata varchar(255),
    lchild uuid,
    rchild uuid
)
language plpgsql
stable
as $$
begin
    return query execute format($sql$
        select distinct
            jb.expr_id, jb.gid, jb.kind, jb.metadata, jb.lchild, jb.rchild
        from %s jb
        union all
        select distinct
            p.id as expr_id, p.group_id as gid, 'Join' as kind, jb.metadata, jb.lchild, jb.rchild
        from expression p
        join memo_group pg
            on pg.id = p.group_id
           and pg.kind = 'Project'
        join expression_input pei
            on pei.expression_id = p.id
           and pei.position = 0
        join memo_group childg
            on childg.id = pei.input_group
           and childg.kind = 'Join'
        join %s jb
            on jb.gid = childg.id
        where p.kind = 'Project'
    $sql$, join_base_table, join_base_table);
end;
$$;

-- ALTERADO: Tipos de retorno passam de int para uuid
create or replace function get_base_table(kind_filter varchar(50))
returns table(
    expr_id uuid,
    gid uuid,
    kind varchar(50),
    metadata varchar(255)
)
language sql
stable
as $$
    select
        g.id as expr_id, g.id as gid, g.kind, g.metadata
    from memo_group g
    where g.kind = kind_filter;
$$;

begin;

/*
drop table if exists _size_before;
create temp table _size_before as
select 'expression'::text as table_name, count(*)::bigint as rows_before,
       pg_relation_size('expression'::regclass)::bigint as bytes_before
from expression
union all
select 'expression_input', count(*)::bigint, pg_relation_size('expression_input'::regclass)::bigint
from expression_input
union all
select 'expression_scalar', count(*)::bigint, pg_relation_size('expression_scalar'::regclass)::bigint
from expression_scalar
union all
select 'memo_group', count(*)::bigint, pg_relation_size('memo_group'::regclass)::bigint
from memo_group;
*/
TRUNCATE 
    _explore_time, _join_base, _assoc_join_base, _assoc_join_refs, 
    _candidate_expr, _assoc_rows, _new_assoc_groups, 
    _candidate_expr_dedup, _new_expr;

-- measure time of exploration
insert into _explore_time(start_ts, end_ts) values (clock_timestamp(), null);

-- Obtain all join groups and their children, to be used as seeds for transformations.
insert into _join_base
select * from get_join_base();

insert into _assoc_join_base 
select * from get_assoc_join_base('_join_base'::regclass);


-- Inserção direta e vetorizada
INSERT INTO _assoc_join_refs
WITH RECURSIVE scalar_tree AS (
    SELECT
        ajb.expr_id,
        s.id,
        s.kind,
        s.metadata,
        s.parent_scalar
    FROM _assoc_join_base ajb
    JOIN expression_scalar es 
        ON es.expression_id = ajb.expr_id
    JOIN scalar s 
        ON s.id = es.scalar_id
    UNION ALL
    SELECT
        st.expr_id,
        child.id,
        child.kind,
        child.metadata,
        child.parent_scalar
    FROM scalar child
    JOIN scalar_tree st 
        ON child.parent_scalar = st.id
)
SELECT
    ajb.expr_id,
    ajb.gid,
    COALESCE(
        uniq(sort(array_agg(st.metadata::int))),
        '{}'::int[]
    ) AS column_refs
FROM _assoc_join_base ajb
LEFT JOIN scalar_tree st 
    ON st.expr_id = ajb.expr_id 
   AND st.kind = 'ColumnRef' 
   AND st.metadata IS NOT NULL
GROUP BY 
    ajb.expr_id, 
    ajb.gid;



-- ALTERADO: cast explícito de null para null::uuid para evitar conflitos no Postgres
insert into _candidate_expr
select
    a.gid,
    'TableScan',
    a.metadata,
    null::uuid,
    null::uuid,
    null::uuid
from get_base_table('Get') a;

insert into _candidate_expr
select
    a.gid,
    'HashAggregate',
    a.metadata,
    ei.input_group,
    null::uuid,
    a.gid
from get_base_table('Aggregate') a
join expression_input ei on ei.expression_id = a.expr_id;

insert into _candidate_expr
select
    a.gid,
    'PhysicalFilter',
    a.metadata,
    ei.input_group,
    null::uuid,
    a.gid
from get_base_table('Select') a
join expression_input ei on ei.expression_id = a.expr_id;

insert into _candidate_expr
select
    a.gid,
    'PhysicalProject',
    a.metadata,
    ei.input_group,
    null::uuid,
    a.gid
from get_base_table('Project') a
join expression_input ei on ei.expression_id = a.expr_id;

-- Join commutativity
insert into _candidate_expr
select b.gid, b.kind, b.metadata, b.rchild, b.lchild, b.expr_id
from _join_base b;

-- Join associativity:
insert into _assoc_rows
select
    row_number() over (order by u.expr_id, d.expr_id) as assoc_id,
    u.expr_id as u_expr_id, d.expr_id as d_expr_id, u.gid as ugid, d.gid as dgid,
    d.lchild as a, d.rchild as b, u.rchild as c, u.metadata as u_metadata, d.metadata as d_metadata
from _assoc_join_base u
join _assoc_join_base d on u.lchild = d.gid
join _assoc_join_refs ur on ur.expr_id = u.expr_id
join _assoc_join_refs dr on dr.expr_id = d.expr_id
where coalesce(cardinality(aintersect(ur.column_refs, dr.column_refs)), 0) > 0;

-- ALTERADO: Em vez de somar ao MAX(id), geramos um novo UUID diretamente.
insert into _new_assoc_groups
select
    gen_random_uuid() as new_gid, assoc_id, u_metadata
from _assoc_rows;

insert into memo_group (id, kind, metadata, cardinality, columns)
select ng.new_gid, 'Join', ng.u_metadata, 0, null
from _new_assoc_groups ng;

-- top expression in original u-group: (A join (B join C)) shape
insert into _candidate_expr
select a.ugid, 'Join', a.d_metadata, a.a, ng.new_gid, a.d_expr_id
from _assoc_rows a
join _new_assoc_groups ng on ng.assoc_id = a.assoc_id;

-- new intermediate group expression: (B join C)
insert into _candidate_expr
select ng.new_gid, 'Join', a.d_metadata, a.b, a.c, a.d_expr_id
from _assoc_rows a
join _new_assoc_groups ng on ng.assoc_id = a.assoc_id;

with join_impl_source as (
    select
        c.target_gid,
        c.metadata,
        c.lchild,
        c.rchild,
        c.scalar_from_expr
    from _candidate_expr c
    where c.kind = 'Join'
    union all
    select
        jb.gid as target_gid,
        jb.metadata,
        jb.lchild,
        jb.rchild,
        jb.expr_id as scalar_from_expr
    from _join_base jb
    where jb.kind = 'Join'
)

INSERT INTO _candidate_expr
SELECT
    s.target_gid,
    v.tipo_join,
    s.metadata,
    s.lchild,
    s.rchild,
    v.scalar_val
FROM join_impl_source s
CROSS JOIN LATERAL (
    VALUES
        ('HJ', null::uuid),
        ('NLJ', s.scalar_from_expr)
) AS v(tipo_join, scalar_val);
/*
insert into _candidate_expr
select
    s.target_gid,
    'HJ',
    s.metadata,
    s.lchild,
    s.rchild,
    null::uuid, -- CAST adicionado
from join_impl_source s;

with join_impl_source as (
    select
        c.target_gid,
        c.metadata,
        c.lchild,
        c.rchild,
        c.scalar_from_expr
    from _candidate_expr c
    where c.kind = 'Join'
    union all
    select
        jb.gid as target_gid,
        jb.metadata,
        jb.lchild,
        jb.rchild,
        jb.expr_id as scalar_from_expr
    from _join_base jb
    where jb.kind = 'Join'
)
insert into _candidate_expr
select
    s.target_gid,
    'NLJ',
    s.metadata,
    s.lchild,
    s.rchild,
    s.scalar_from_expr,
from join_impl_source s;
*/


insert into _candidate_expr_dedup 
with ranked as (
    select
        c.*,
        row_number() over (
            partition by c.target_gid, c.kind, c.metadata, c.lchild, c.rchild, c.scalar_from_expr
        ) as rn
    from _candidate_expr c
)
select
    target_gid,
    kind,
    metadata,
    lchild,
    rchild,
    scalar_from_expr
from ranked
where rn = 1
  and not exists (
      select 1
            from _join_base jb
            where jb.gid = ranked.target_gid
                and jb.kind = ranked.kind
                and coalesce(jb.metadata, '') = coalesce(ranked.metadata, '')
                and jb.lchild = ranked.lchild
                and jb.rchild = ranked.rchild
        and not exists (
            (
                select scalar_id, position
                from expression_scalar es
                                where es.expression_id = jb.expr_id
                except
                select scalar_id, position
                from expression_scalar src
                where src.expression_id = ranked.scalar_from_expr
            )
            union all
            (
                select scalar_id, position
                from expression_scalar src
                where src.expression_id = ranked.scalar_from_expr
                except
                select scalar_id, position
                from expression_scalar es
                where es.expression_id = jb.expr_id
            )
        )
  );



insert into _new_expr
select
    gen_random_uuid() as new_expr_id, target_gid, kind, metadata, lchild, rchild, scalar_from_expr
from _candidate_expr_dedup;

insert into expression (id, group_id, kind, metadata, cost)
select ne.new_expr_id, ne.target_gid, ne.kind, ne.metadata, null
from _new_expr ne;

insert into expression_input (expression_id, input_group, position)
select new_expr_id, lchild, 0 from _new_expr where lchild is not null
union all
select new_expr_id, rchild, 1 from _new_expr where rchild is not null
on conflict do nothing;

insert into expression_scalar (expression_id, scalar_id, position)
select ne.new_expr_id, es.scalar_id, es.position
from _new_expr ne
join expression_scalar es on es.expression_id = ne.scalar_from_expr
where ne.scalar_from_expr is not null
on conflict do nothing;

CALL recompute_all_expression_costs_v2();

-- Measure final time
update _explore_time set end_ts = clock_timestamp() where end_ts is null;

select
    extract(milliseconds from (end_ts - start_ts)) as total_time_miliseconds
from _explore_time;
DO $$
DECLARE
    t_miliseconds float;
BEGIN
    SELECT extract(milliseconds from (end_ts - start_ts)) INTO t_miliseconds FROM _explore_time;
    -- Gera uma mensagem de output no formato "TIME_RESULT: 0.015"
    RAISE NOTICE 'TIME_RESULT:%', t_miliseconds;
END $$;

-- Remove intermediate groups that ended up with no new expression.
delete from memo_group mg
where mg.id in (select new_gid from _new_assoc_groups) and not exists (select 1 from expression e where e.group_id = mg.id);


/*
with size_after as (
    select 'expression'::text as table_name, count(*)::bigint as rows_after,
           pg_relation_size('expression'::regclass)::bigint as bytes_after
    from expression
    union all
    select 'expression_input', count(*)::bigint, pg_relation_size('expression_input'::regclass)::bigint
    from expression_input
    union all
    select 'expression_scalar', count(*)::bigint, pg_relation_size('expression_scalar'::regclass)::bigint
    from expression_scalar
    union all
    select 'memo_group', count(*)::bigint, pg_relation_size('memo_group'::regclass)::bigint
    from memo_group
)
select
    b.table_name,
    b.rows_before,
    a.rows_after,
    a.rows_after - b.rows_before as delta_rows,
    b.bytes_before,
    a.bytes_after,
    a.bytes_after - b.bytes_before as delta_bytes
from _size_before b
join size_after a using (table_name)
order by b.table_name;
*/

rollback;