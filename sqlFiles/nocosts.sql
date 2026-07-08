-- explore step (new schema)
-- Applies join commutativity + associativity over groups of kind 'Join'.
-- New expressions are inserted into expression + expression_input + expression_scalar.

-- set ops for arrays, ordered for presentation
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


create or replace function get_column_refs(root_scalar_id int)
returns int[]
language sql
stable
as $$
with recursive scalar_tree as (
    select
        s.id,
        s.kind,
        s.metadata,
        s.parent_scalar
    from scalar s
    where s.id = root_scalar_id

    union all

    select
        child.id,
        child.kind,
        child.metadata,
        child.parent_scalar
    from scalar child
    join scalar_tree parent
        on child.parent_scalar = parent.id
)
select coalesce(
    array_agg(column_id order by column_id),
    '{}'::int[]
)
from (
    select distinct
                metadata::int as column_id
    from scalar_tree
    where kind = 'ColumnRef'
      and metadata is not null
) refs;
$$;


create or replace function get_join_base()
returns table(
    expr_id int,
    gid int,
    kind varchar(50),
    metadata varchar(255),
    lchild int,
    rchild int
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
            max(case when ei.position = 0 then coalesce(pm0.effective_gid, ei.input_group) end) as lchild,
            max(case when ei.position = 1 then coalesce(pm1.effective_gid, ei.input_group) end) as rchild
        from join_expr_seed s
        join expression_input ei on ei.expression_id = s.expr_id
        left join project_join_map pm0
            on pm0.project_gid = ei.input_group
           and ei.position = 0
        left join project_join_map pm1
            on pm1.project_gid = ei.input_group
           and ei.position = 1
        group by s.expr_id, s.gid, s.kind, s.metadata
        having count(*) filter (where ei.position in (0, 1)) = 2
    $sql$;
end;
$$;


create or replace function get_assoc_join_base(join_base_table regclass)
returns table(
    expr_id int,
    gid int,
    kind varchar(50),
    metadata varchar(255),
    lchild int,
    rchild int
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



create or replace function get_base_table(kind_filter varchar(50))
returns table(
    expr_id int,
    gid int,
    kind varchar(50),
    metadata varchar(255)
)
language plpgsql
stable
as $$
begin
    return query execute format($sql$
        select
            g.id as expr_id, g.id as gid, g.kind, g.metadata
        from memo_group g
        where g.kind = %L
    $sql$, kind_filter, kind_filter, kind_filter);
end;
$$;


begin;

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



-- measure time of exploration

drop table if exists _explore_time;
create temp table _explore_time(
    start_ts timestamptz,
    end_ts timestamptz
);
insert into _explore_time(start_ts, end_ts) values (clock_timestamp(), null);

-- Obtain all join groups and their children, to be used as seeds for transformations.
drop table if exists _join_base;
create temp table _join_base as
select * from get_join_base();

drop table if exists _assoc_join_base;
create temp table _assoc_join_base as
select * from get_assoc_join_base('_join_base'::regclass);

drop table if exists _assoc_join_refs;
create temp table _assoc_join_refs as
select
    ajb.expr_id,
    ajb.gid,
    coalesce(
        array_agg(distinct ref.column_id order by ref.column_id),
        '{}'::int[]
    ) as column_refs
from _assoc_join_base ajb
left join expression_scalar es
    on es.expression_id = ajb.expr_id
left join lateral unnest(get_column_refs(es.scalar_id)) as ref(column_id)
    on true
group by ajb.expr_id, ajb.gid;

drop table if exists _candidate_expr;
create temp table _candidate_expr (
    target_gid int,
    kind varchar(50),
    metadata varchar(255),
    lchild int,
    rchild int,
    scalar_from_expr int,
    origin varchar(32) -- DEBUG
);

drop table if exists _get_base;
create temp table _get_base as
select * from get_base_table('Get');

drop table if exists _aggregate_base;
create temp table _aggregate_base as
select * from get_base_table('Aggregate');


drop table if exists _select_base;
create temp table _select_base as
select * from get_base_table('Select');

drop table if exists _project_base;
create temp table _project_base as
select * from get_base_table('Project');




insert into _candidate_expr
select
    g.gid,
    'TableScan',
    g.metadata,
    null,
    null,
    null,
    'impl_get'
from _get_base g;


-- Aggregate implementation: logical Aggregate becomes HashAggregate.
insert into _candidate_expr
select
    a.gid,
    'HashAggregate',
    a.metadata,
    ei.input_group,
    null,
    a.gid,
    'impl_aggregate'
from _aggregate_base a
join expression_input ei on ei.expression_id = a.expr_id;


-- Aggregate implementation: logical Aggregate becomes HashAggregate.
insert into _candidate_expr
select
    a.gid,
    'PhysicalFilter',
    a.metadata,
    ei.input_group,
    null,
    a.gid,
    'impl_select'
from _select_base a
join expression_input ei on ei.expression_id = a.expr_id;



-- Aggregate implementation: logical Aggregate becomes HashAggregate.
insert into _candidate_expr
select
    a.gid,
    'PhysicalProject',
    a.metadata,
    ei.input_group,
    null,
    a.gid,
    'impl_project'
from _project_base a
join expression_input ei on ei.expression_id = a.expr_id;


-- Join commutativity: (A join B) -> (B join A), stays in same group.
insert into _candidate_expr
select b.gid, b.kind, b.metadata, b.rchild, b.lchild, b.expr_id, 'commutativity'
from _join_base b;

-- Join associativity:
drop table if exists _assoc_rows;
create temp table _assoc_rows as
select
    row_number() over (order by u.expr_id, d.expr_id) as assoc_id,
    u.expr_id as u_expr_id, d.expr_id as d_expr_id, u.gid as ugid, d.gid as dgid,
    d.lchild as a, d.rchild as b, u.rchild as c, u.metadata as u_metadata, d.metadata as d_metadata
from _assoc_join_base u
join _assoc_join_base d on u.lchild = d.gid
join _assoc_join_refs ur on ur.expr_id = u.expr_id
join _assoc_join_refs dr on dr.expr_id = d.expr_id
where coalesce(cardinality(aintersect(ur.column_refs, dr.column_refs)), 0) > 0;

drop table if exists _new_assoc_groups;
create temp table _new_assoc_groups as
select
    (select coalesce(max(id), 0) from memo_group) + assoc_id as new_gid, assoc_id, u_metadata
from _assoc_rows;

insert into memo_group (id, kind, metadata, cardinality, columns)
select ng.new_gid, 'Join', ng.u_metadata, 0, null
from _new_assoc_groups ng;



-- top expression in original u-group: (A join (B join C)) shape
insert into _candidate_expr
select a.ugid, 'Join', a.d_metadata, a.a, ng.new_gid, a.d_expr_id, 'associativity_top'
from _assoc_rows a
join _new_assoc_groups ng on ng.assoc_id = a.assoc_id;

-- new intermediate group expression: (B join C)
-- Copy scalars from d (the bottom join being restructured), not from u (the top)
insert into _candidate_expr
select ng.new_gid, 'Join', a.d_metadata, a.b, a.c, a.d_expr_id, 'associativity_new'
from _assoc_rows a
join _new_assoc_groups ng on ng.assoc_id = a.assoc_id;

-- Join implementation: logical joins can also become physical joins.
-- HJ keeps the same inputs but has no scalars; NLJ keeps the same inputs and scalars.
--- TODO alterar para fazer as duas implementaçoes em um unico passo.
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
    'HJ',
    s.metadata,
    s.lchild,
    s.rchild,
    null,
    'join_impl_hj'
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
    'join_impl_nlj'
from join_impl_source s;
-- TODO add Merge Join, check if the input is already sorted on the join keys, if not add a sort expression as new candidate




drop table if exists _candidate_expr_dedup;
create temp table _candidate_expr_dedup as
with ranked as (
    select
        c.*,
        row_number() over (
            partition by c.target_gid, c.kind, c.metadata, c.lchild, c.rchild, c.scalar_from_expr
            order by c.origin
        ) as rn
    from _candidate_expr c
)
select
    target_gid,
    kind,
    metadata,
    lchild,
    rchild,
    scalar_from_expr,
    origin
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

drop table if exists _new_expr;
create temp table _new_expr as
select
    (select greatest(coalesce((select max(id) from expression), 0), coalesce((select max(id) from memo_group), 0))) + row_number() over (order by target_gid, origin, lchild, rchild) as new_expr_id,
    target_gid, kind, metadata, lchild, rchild, scalar_from_expr, origin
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



-- Measure final time
update _explore_time set end_ts = clock_timestamp() where end_ts is null;

select
    extract(epoch from end_ts - start_ts) as total_time_secondss
from _explore_time;

-- Remove intermediate groups that ended up with no new expression.
delete from memo_group mg
where mg.id in (select new_gid from _new_assoc_groups) and not exists (select 1 from expression e where e.group_id = mg.id);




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


commit;
