-- variables used in optd magic cost model
--\set MAGIC_COMPUTATION_FACTOR 5

-- Cost helpers and recursive recomputation of expression costs.
drop function if exists get_expression_input_cardinalities(uuid);
drop function if exists cost_logical_remap(uuid);
drop function if exists cost_enforcer_sort(uuid);
drop function if exists cost__table_scan(float);
drop function if exists cost__nl_join(uuid);
drop function if exists cost__hash_join(uuid);
drop function if exists cost__filter(uuid);
drop function if exists cost__project(uuid);
drop function if exists cost__hash_aggregate(uuid);
drop function if exists compute_expression_cost(uuid);
drop procedure if exists compute_expression_cost_recursive(uuid, uuid[]);
drop procedure if exists recompute_all_expression_costs();
drop procedure if exists recompute_all_expression_costs_v2();

-- 


create or replace function get_expression_input_cardinalities(p_expression_id uuid)
returns table(
    pos int,
    input_group uuid,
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


create or replace function cost_logical_remap(p_expression_id uuid)
returns float
language sql
stable
as $$
select 1.0::float;
$$;


create or replace function cost_enforcer_sort(p_expression_id uuid)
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


create or replace function cost__nl_join(p_expression_id uuid)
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


create or replace function cost__hash_join(p_expression_id uuid)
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


create or replace function cost__filter(p_expression_id uuid)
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


create or replace function cost__project(p_expression_id uuid)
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


create or replace function cost__hash_aggregate(p_expression_id uuid)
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


create or replace function compute_expression_cost(p_expression_id uuid)
returns float
language plpgsql
volatile
as $$
declare
    expr_kind varchar(32);
    group_cardinality float;
    expr_cost float;
begin
    select e.kind, coalesce(mg.cardinality, 0)::float
    into expr_kind, group_cardinality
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
    p_expression_id uuid,
    p_visited_groups uuid[] default '{}'::uuid[]
)
language plpgsql
as $$
declare
    current_group_id uuid;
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

    if current_group_id = any(coalesce(p_visited_groups, '{}'::uuid[])) then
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
            array_append(coalesce(p_visited_groups, '{}'::uuid[]), current_group_id)
        );
    end loop;

    expr_cost := compute_expression_cost(p_expression_id);
end;
$$;

-- ver forma de alterar tudo isto para language sql e ver se tempo melhora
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


 
--Com a correção do pequeno erro na função compute_expression_cost, esta versão não apresenta ganhos de tempo consideraveis

CREATE OR REPLACE PROCEDURE recompute_all_expression_costs_v2()
LANGUAGE plpgsql
AS $$
BEGIN
    WITH expr_data AS (
        -- 1. Numa única travessia, recolhemos todas as variáveis precisas:
        -- O kind, a cardinalidade do próprio grupo, do filho 0, do filho 1, e o nr de scalars.
        SELECT 
            e.id AS expr_id,
            e.kind,
            COALESCE(mg.cardinality, 0)::float AS my_card,
            COALESCE(i0_mg.cardinality, 0)::float AS c0_card,
            COALESCE(i1_mg.cardinality, 0)::float AS c1_card,
            (SELECT count(*) FROM expression_scalar es WHERE es.expression_id = e.id)::int AS num_scalars
        FROM expression e
        JOIN memo_group mg 
            ON mg.id = e.group_id
        -- Fazemos join direto para o filho esquerdo (position = 0)
        LEFT JOIN expression_input i0 
            ON i0.expression_id = e.id AND i0.position = 0
        LEFT JOIN memo_group i0_mg 
            ON i0_mg.id = i0.input_group
        -- Fazemos join direto para o filho direito (position = 1)
        LEFT JOIN expression_input i1 
            ON i1.expression_id = e.id AND i1.position = 1
        LEFT JOIN memo_group i1_mg 
            ON i1_mg.id = i1.input_group
    ),
    calculated_costs AS (
        -- 2. Embutimos a lógica de todos os "cost__*" num só CASE matemático
        SELECT 
            expr_id,
            CASE kind
                WHEN 'Remap' THEN 1.0
                WHEN 'EnforcerSort' THEN c0_card * GREATEST(ln(1 + c0_card), 1.0)
                WHEN 'TableScan' THEN my_card * 2.0
                WHEN 'NLJoin' THEN c0_card * c1_card * 5.0 + c0_card
                WHEN 'NLJ' THEN c0_card * c1_card * 5.0 + c0_card
                WHEN 'HashJoin' THEN c0_card * 2.0 + c1_card
                WHEN 'HJ' THEN c0_card * 2.0 + c1_card
                WHEN 'PhysicalFilter' THEN c0_card * 5.0
                WHEN 'Filter' THEN c0_card * 5.0
                WHEN 'PhysicalProject' THEN c0_card * 5.0
                WHEN 'Project' THEN c0_card * 5.0
                WHEN 'HashAggregate' THEN c0_card * num_scalars * 5.0
                ELSE NULL
            END AS cost
        FROM expr_data
    )
    -- 3. Injetamos o custo calculado de volta na tabela de expressões
    UPDATE expression
    SET cost = cc.cost
    FROM calculated_costs cc
    WHERE expression.id = cc.expr_id
      AND expression.cost IS DISTINCT FROM cc.cost; -- Só escreve se o valor for diferente
END;
$$;

/*
CREATE OR REPLACE PROCEDURE recompute_all_expression_costs_v2()
LANGUAGE plpgsql
AS $$
DECLARE
    linha_plano record;
BEGIN
    -- O 'FOR ... IN EXPLAIN ANALYZE' executa a query real e captura o output
    FOR linha_plano IN 
        EXPLAIN ANALYZE
        WITH expr_data AS (
            SELECT 
                e.id AS expr_id,
                e.kind,
                COALESCE(mg.cardinality, 0)::float AS my_card,
                COALESCE(i0_mg.cardinality, 0)::float AS c0_card,
                COALESCE(i1_mg.cardinality, 0)::float AS c1_card,
                (SELECT count(*) FROM expression_scalar es WHERE es.expression_id = e.id)::int AS num_scalars
            FROM expression e
            JOIN memo_group mg ON mg.id = e.group_id
            LEFT JOIN expression_input i0 ON i0.expression_id = e.id AND i0.position = 0
            LEFT JOIN memo_group i0_mg ON i0_mg.id = i0.input_group
            LEFT JOIN expression_input i1 ON i1.expression_id = e.id AND i1.position = 1
            LEFT JOIN memo_group i1_mg ON i1_mg.id = i1.input_group
        ),
        calculated_costs AS (
            SELECT 
                expr_id,
                CASE kind
                    WHEN 'Remap' THEN 1.0
                    WHEN 'EnforcerSort' THEN c0_card * GREATEST(ln(1 + c0_card), 1.0)
                    WHEN 'TableScan' THEN my_card * 2.0
                    WHEN 'NLJoin' THEN c0_card * c1_card * 5.0 + c0_card
                    WHEN 'NLJ' THEN c0_card * c1_card * 5.0 + c0_card
                    WHEN 'HashJoin' THEN c0_card * 2.0 + c1_card
                    WHEN 'HJ' THEN c0_card * 2.0 + c1_card
                    WHEN 'PhysicalFilter' THEN c0_card * 5.0
                    WHEN 'Filter' THEN c0_card * 5.0
                    WHEN 'PhysicalProject' THEN c0_card * 5.0
                    WHEN 'Project' THEN c0_card * 5.0
                    WHEN 'HashAggregate' THEN c0_card * num_scalars * 5.0
                    ELSE NULL
                END AS cost
            FROM expr_data
        )
        UPDATE expression
        SET cost = cc.cost
        FROM calculated_costs cc
        WHERE expression.id = cc.expr_id
          AND expression.cost IS DISTINCT FROM cc.cost
    LOOP
        -- Envia o plano estruturado para o Python apanhar
        IF linha_plano."QUERY PLAN" LIKE 'Planning Time: %' THEN
            RAISE NOTICE 'PLAN_TIME: %', linha_plano."QUERY PLAN";
        
        ELSIF linha_plano."QUERY PLAN" LIKE 'Execution Time: %' THEN
            RAISE NOTICE 'EXEC_TIME: %', linha_plano."QUERY PLAN";
        END IF;
    END LOOP;
END;
$$;
*/





-- pelo que vi no memo final nenhum scalar tem operators como inputs, ignorar para
-- create table scalar_input_operators (
--    input_expression uuid foreign key references expression(id),
--    scalar_id uuid foreign key references scalar(id),
--    primary key (input_expression, scalar_id)
--);