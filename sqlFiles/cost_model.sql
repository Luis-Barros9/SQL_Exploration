-- variables used in optd magic cost model
\set MAGIC_COMPUTATION_FACTOR 5


-- Cost helpers and recursive recomputation of expression costs.
drop function if exists get_expression_input_cardinalities(int);
drop function if exists cost_logical_remap(int);
drop function if exists cost_enforcer_sort(int);
drop function if exists cost__table_scan(float);
drop function if exists cost__nl_join(int);
drop function if exists cost__hash_join(int);
drop function if exists cost__filter(int);
drop function if exists cost__project(int);
drop function if exists cost__hash_aggregate(int);
drop function if exists compute_expression_cost(int);
drop procedure if exists compute_expression_cost_recursive(int, int[]);
drop procedure if exists recompute_all_expression_costs();



create or replace function get_expression_input_cardinalities(p_expression_id int)
returns table(
    pos int,
    input_group int,
    cardinality float
)
language sql
stable
as $$
select
    ei.position as pos,
    ei.input_group,
    coalesce(mg.cardinality, 0)::float as cardinality
from expression_input ei
join memo_group mg
    on mg.id = ei.input_group
where ei.expression_id = p_expression_id
order by ei.position;
$$;


create or replace function cost_logical_remap(p_expression_id int)
returns float
language sql
stable
as $$
select 1.0::float;
$$;


create or replace function cost_enforcer_sort(p_expression_id int)
returns float
language plpgsql
stable
as $$
declare
    input_card float := 0;
begin
    select coalesce(cardinality, 0)
    into input_card
    from get_expression_input_cardinalities(p_expression_id)
    where pos = 0
    limit 1;

    return input_card * greatest(ln(1 + input_card), 1.0);
end;
$$;


create or replace function cost__table_scan(p_group_cardinality float)
returns float
language sql
stable
as $$
select coalesce(p_group_cardinality, 0)::float * 2.0;
$$;


create or replace function cost__nl_join(p_expression_id int)
returns float
language plpgsql
stable
as $$
declare
    outer_card float := 0;
    inner_card float := 0;
begin
    select coalesce(cardinality, 0)
    into outer_card
    from get_expression_input_cardinalities(p_expression_id)
    where pos = 0
    limit 1;

    select coalesce(cardinality, 0)
    into inner_card
    from get_expression_input_cardinalities(p_expression_id)
    where pos = 1
    limit 1;

    return outer_card * inner_card * 5.0 + outer_card;
end;
$$;


create or replace function cost__hash_join(p_expression_id int)
returns float
language plpgsql
stable
as $$
declare
    build_card float := 0;
    probe_card float := 0;
begin
    select coalesce(cardinality, 0)
    into build_card
    from get_expression_input_cardinalities(p_expression_id)
    where pos = 0
    limit 1;

    select coalesce(cardinality, 0)
    into probe_card
    from get_expression_input_cardinalities(p_expression_id)
    where pos = 1
    limit 1;

    return build_card * 2.0 + probe_card;
end;
$$;


create or replace function cost__filter(p_expression_id int)
returns float
language plpgsql
stable
as $$
declare
    input_card float := 0;
begin
    select coalesce(cardinality, 0)
    into input_card
    from get_expression_input_cardinalities(p_expression_id)
    where pos = 0
    limit 1;

    return input_card * 5.0;
end;
$$;


create or replace function cost__project(p_expression_id int)
returns float
language plpgsql
stable
as $$
declare
    input_card float := 0;
begin
    select coalesce(cardinality, 0)
    into input_card
    from get_expression_input_cardinalities(p_expression_id)
    where pos = 0
    limit 1;

    return input_card * 5.0;
end;
$$;




create or replace function cost__hash_aggregate(p_expression_id int)
returns float
language plpgsql
stable
as $$
declare
    input_card float := 0;
    num_exprs int := 0;
begin
    select coalesce(cardinality, 0)
    into input_card
    from get_expression_input_cardinalities(p_expression_id)
    where pos = 0
    limit 1;

    select count(*)
    into num_exprs
    from expression_scalar
    where expression_id = p_expression_id;

    return input_card * num_exprs * 5.0;
end;
$$;



create or replace function compute_expression_cost(p_expression_id int)
returns float
language plpgsql
volatile
as $$
declare
    expr_kind varchar(32);
    group_cardinality float;
    expr_cost float;
begin
    select e.kind
    into expr_kind
    from expression e
    join memo_group mg
        on mg.id = e.group_id
    where e.id = p_expression_id;

    if expr_kind is null then
        return null;
    end if;

    select coalesce(mg.cardinality, 0)::float
    into group_cardinality
    from expression e
    join memo_group mg
        on mg.id = e.group_id
    where e.id = p_expression_id;

    expr_cost := case expr_kind
        when 'Remap' then cost_logical_remap(p_expression_id)
        when 'EnforcerSort' then cost_enforcer_sort(p_expression_id)
        when 'TableScan' then cost__table_scan(group_cardinality)
        when 'NLJoin' then cost__nl_join(p_expression_id)
        when 'NLJ' then cost__nl_join(p_expression_id)
        when 'HashJoin' then cost__hash_join(p_expression_id)
        when 'HJ' then cost__hash_join(p_expression_id)
        when 'PhysicalFilter' then cost__filter(p_expression_id)
        when 'PhysicalProject' then cost__project(p_expression_id)
        when 'Filter' then cost__filter(p_expression_id)
        when 'Project' then cost__project(p_expression_id)
        when 'HashAggregate' then cost__hash_aggregate(p_expression_id)
        else null
    end;

    update expression
    set cost = expr_cost
    where id = p_expression_id;

    return expr_cost;
end;
$$;


create or replace procedure compute_expression_cost_recursive(
    p_expression_id int,
    p_visited_groups int[] default '{}'::int[]
)
language plpgsql
as $$
declare
    current_group_id int;
    child_expr record;
    expr_cost float;
begin
    select group_id
    into current_group_id
    from expression
    where id = p_expression_id;

    if current_group_id is null then
        return;
    end if;

    if current_group_id = any(coalesce(p_visited_groups, '{}'::int[])) then
        call compute_expression_cost(p_expression_id);
    end if;

    for child_expr in
        select child.id
        from expression_input ei
        join expression child
            on child.group_id = ei.input_group
        where ei.expression_id = p_expression_id
        order by ei.position, child.id
    loop
        perform compute_expression_cost_recursive(
            child_expr.id,
            array_append(coalesce(p_visited_groups, '{}'::int[]), current_group_id)
        );
    end loop;

    expr_cost := compute_expression_cost(p_expression_id);
end;
$$;


create or replace Procedure recompute_all_expression_costs()
language plpgsql
as $$
declare
    expr_row record;
begin
    for expr_row in
        select id
        from expression
    loop
        perform compute_expression_cost(expr_row.id);
    end loop;
end;
$$;


-- pelo que vi no memo final nenhum scalar tem operators como inputs, ignorar para
-- create table scalar_input_operators (
--    input_expression int foreign key references expression(id),
--    scalar_id int foreign key references scalar(id),
--    primary key (input_expression, scalar_id)
--);

