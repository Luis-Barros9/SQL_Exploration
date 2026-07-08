
-- Applies join commutativity + associativity over groups of kind 'Join'.
-- New expressions are inserted into expression + expression_input + expression_scalar.

-- 1. MACROS DE LISTAS (Substituem as antigas funções de array PL/pgSQL)
-- Usamos lambdas do DuckDB para filtrar e cruzar arrays a uma velocidade incrível
DROP MACRO IF EXISTS aunion;
DROP MACRO IF EXISTS aintersect;
DROP MACRO IF EXISTS aexcept;

CREATE MACRO aunion(a, b) AS list_sort(list_distinct(list_concat(a, b)));
CREATE MACRO aintersect(a, b) AS list_sort(list_distinct(list_filter(a, x -> list_contains(b, x))));
CREATE MACRO aexcept(a, b) AS list_sort(list_distinct(list_filter(a, x -> NOT list_contains(b, x))));

-- 2. MACROS DE TABELAS (Substituem as funções PL/pgSQL de setup)
DROP MACRO IF EXISTS get_join_base;
CREATE MACRO get_join_base() AS TABLE
WITH join_expr_seed AS (
    SELECT g.id as expr_id, g.id as gid, g.kind, g.metadata
    FROM memo_group g WHERE g.kind = 'Join'
    UNION ALL
    SELECT e.id as expr_id, e.group_id as gid, e.kind, coalesce(e.metadata, g.metadata) as metadata
    FROM expression e
    JOIN memo_group g ON g.id = e.group_id AND g.kind = 'Join'
    WHERE e.kind = 'Join'
),
project_expr_seed AS (
    SELECT g.id as expr_id, g.id as gid, g.kind, g.metadata
    FROM memo_group g WHERE g.kind = 'Project'
    UNION ALL
    SELECT e.id as expr_id, e.group_id as gid, e.kind, coalesce(e.metadata, g.metadata) as metadata
    FROM expression e
    JOIN memo_group g ON g.id = e.group_id AND g.kind = 'Project'
    WHERE e.kind = 'Project'
),
project_join_map AS (
    SELECT DISTINCT p.gid as project_gid, jb.gid as effective_gid
    FROM project_expr_seed p
    JOIN expression_input pei ON pei.expression_id = p.expr_id AND pei.position = 0
    JOIN memo_group childg ON childg.id = pei.input_group AND childg.kind = 'Join'
    JOIN join_expr_seed jb ON jb.gid = childg.id AND jb.kind = 'Join'
    WHERE p.kind = 'Project'
)
SELECT s.expr_id, s.gid, s.kind, s.metadata,
       coalesce(pm0.effective_gid, ei0.input_group) as lchild,
       coalesce(pm1.effective_gid, ei1.input_group) as rchild
FROM join_expr_seed s
JOIN expression_input ei0 ON ei0.expression_id = s.expr_id AND ei0.position = 0
JOIN expression_input ei1 ON ei1.expression_id = s.expr_id AND ei1.position = 1
LEFT JOIN project_join_map pm0 ON pm0.project_gid = ei0.input_group
LEFT JOIN project_join_map pm1 ON pm1.project_gid = ei1.input_group;


DROP MACRO IF EXISTS get_assoc_join_base;
CREATE MACRO get_assoc_join_base() AS TABLE
SELECT DISTINCT jb.expr_id, jb.gid, jb.kind, jb.metadata, jb.lchild, jb.rchild 
FROM get_join_base() jb
UNION ALL
SELECT DISTINCT p.id as expr_id, p.group_id as gid, 'Join' as kind, jb.metadata, jb.lchild, jb.rchild
FROM expression p
JOIN memo_group pg ON pg.id = p.group_id AND pg.kind = 'Project'
JOIN expression_input pei ON pei.expression_id = p.id AND pei.position = 0
JOIN memo_group childg ON childg.id = pei.input_group AND childg.kind = 'Join'
JOIN get_join_base() jb ON jb.gid = childg.id
WHERE p.kind = 'Project';


DROP MACRO IF EXISTS get_base_table;
CREATE MACRO get_base_table(kind_filter) AS TABLE
SELECT g.id as expr_id, g.id as gid, g.kind, g.metadata
FROM memo_group g
WHERE g.kind = kind_filter;


-- 3. INÍCIO DO WORKFLOW DE EXPLORAÇÃO
DROP TABLE IF EXISTS size_before;
CREATE TABLE size_before AS
SELECT 'expression'::text as table_name, count(*)::BIGINT as rows_before FROM expression
UNION ALL SELECT 'expression_input', count(*) FROM expression_input
UNION ALL SELECT 'expression_scalar', count(*) FROM expression_scalar
UNION ALL SELECT 'memo_group', count(*) FROM memo_group;

-- Timer do DuckDB
DROP TABLE IF EXISTS optimize_time;
CREATE TABLE optimize_time(start_ts TIMESTAMP, end_ts TIMESTAMP);
INSERT INTO optimize_time VALUES (current_timestamp, NULL);


-- Construção das Tabelas Base
DROP TABLE IF EXISTS _join_base;
CREATE TEMP TABLE _join_base AS SELECT * FROM get_join_base();

DROP TABLE IF EXISTS _assoc_join_base;
CREATE TEMP TABLE _assoc_join_base AS SELECT * FROM get_assoc_join_base();

-- O MILAGRE VETORIZADO: Processa a árvore de todos os scalars numa única CTE
DROP TABLE IF EXISTS _assoc_join_refs;
CREATE TEMP TABLE _assoc_join_refs AS
WITH RECURSIVE scalar_tree AS (
    -- Raízes: Apenas os scalars das expressões que estamos a analisar
    SELECT s.id as root_id, s.id, s.kind, s.metadata, s.parent_scalar
    FROM scalar s
    WHERE s.id IN (SELECT es.scalar_id FROM expression_scalar es JOIN _assoc_join_base ajb ON es.expression_id = ajb.expr_id)
    UNION ALL
    -- Filhos
    SELECT st.root_id, child.id, child.kind, child.metadata, child.parent_scalar
    FROM scalar child
    JOIN scalar_tree st ON child.parent_scalar = st.id
)
SELECT ajb.expr_id, ajb.gid,
       coalesce(list_sort(list_distinct(list(refs.metadata::INTEGER))), []) as column_refs
FROM _assoc_join_base ajb
LEFT JOIN expression_scalar es ON es.expression_id = ajb.expr_id
LEFT JOIN scalar_tree refs ON refs.root_id = es.scalar_id AND refs.kind = 'ColumnRef' AND refs.metadata IS NOT NULL
GROUP BY ajb.expr_id, ajb.gid;


-- Tabela de candidatos
DROP TABLE IF EXISTS _candidate_expr;
CREATE TEMP TABLE _candidate_expr (
    target_gid UUID,
    kind VARCHAR,
    metadata VARCHAR,
    lchild UUID,
    rchild UUID,
    scalar_from_expr UUID,
    origin VARCHAR
);

-- Popular bases de Get/Agg/Select/Project
DROP TABLE IF EXISTS _get_base; CREATE TEMP TABLE _get_base AS SELECT * FROM get_base_table('Get');
DROP TABLE IF EXISTS _aggregate_base; CREATE TEMP TABLE _aggregate_base AS SELECT * FROM get_base_table('Aggregate');
DROP TABLE IF EXISTS _select_base; CREATE TEMP TABLE _select_base AS SELECT * FROM get_base_table('Select');
DROP TABLE IF EXISTS _project_base; CREATE TEMP TABLE _project_base AS SELECT * FROM get_base_table('Project');

INSERT INTO _candidate_expr SELECT g.gid, 'TableScan', g.metadata, CAST(NULL AS UUID), CAST(NULL AS UUID), CAST(NULL AS UUID), 'impl_get' FROM _get_base g;
INSERT INTO _candidate_expr SELECT a.gid, 'HashAggregate', a.metadata, ei.input_group, CAST(NULL AS UUID), a.gid, 'impl_aggregate' FROM _aggregate_base a JOIN expression_input ei ON ei.expression_id = a.expr_id;
INSERT INTO _candidate_expr SELECT a.gid, 'PhysicalFilter', a.metadata, ei.input_group, CAST(NULL AS UUID), a.gid, 'impl_select' FROM _select_base a JOIN expression_input ei ON ei.expression_id = a.expr_id;
INSERT INTO _candidate_expr SELECT a.gid, 'PhysicalProject', a.metadata, ei.input_group, CAST(NULL AS UUID), a.gid, 'impl_project' FROM _project_base a JOIN expression_input ei ON ei.expression_id = a.expr_id;

-- Join commutativity
INSERT INTO _candidate_expr SELECT b.gid, b.kind, b.metadata, b.rchild, b.lchild, b.expr_id, 'commutativity' FROM _join_base b;

-- Join associativity
DROP TABLE IF EXISTS _assoc_rows;
CREATE TEMP TABLE _assoc_rows AS
SELECT row_number() over (order by u.expr_id, d.expr_id) as assoc_id,
       u.expr_id as u_expr_id, d.expr_id as d_expr_id, u.gid as ugid, d.gid as dgid,
       d.lchild as a, d.rchild as b, u.rchild as c, u.metadata as u_metadata, d.metadata as d_metadata
FROM _assoc_join_base u
JOIN _assoc_join_base d ON u.lchild = d.gid
JOIN _assoc_join_refs ur ON ur.expr_id = u.expr_id
JOIN _assoc_join_refs dr ON dr.expr_id = d.expr_id
WHERE len(aintersect(ur.column_refs, dr.column_refs)) > 0;

DROP TABLE IF EXISTS _new_assoc_groups;
CREATE TEMP TABLE _new_assoc_groups AS SELECT uuid() as new_gid, assoc_id, u_metadata FROM _assoc_rows;

INSERT INTO memo_group (id, kind, metadata, cardinality, columns)
SELECT ng.new_gid, 'Join', ng.u_metadata, 0, NULL FROM _new_assoc_groups ng;

INSERT INTO _candidate_expr SELECT a.ugid, 'Join', a.d_metadata, a.a, ng.new_gid, a.d_expr_id, 'associativity_top' FROM _assoc_rows a JOIN _new_assoc_groups ng ON ng.assoc_id = a.assoc_id;
INSERT INTO _candidate_expr SELECT ng.new_gid, 'Join', a.d_metadata, a.b, a.c, a.d_expr_id, 'associativity_new' FROM _assoc_rows a JOIN _new_assoc_groups ng ON ng.assoc_id = a.assoc_id;


WITH join_impl_source AS (
    SELECT c.target_gid, c.metadata, c.lchild, c.rchild, c.scalar_from_expr FROM _candidate_expr c WHERE c.kind = 'Join'
    UNION ALL SELECT jb.gid as target_gid, jb.metadata, jb.lchild, jb.rchild, jb.expr_id as scalar_from_expr FROM _join_base jb WHERE jb.kind = 'Join'
)
INSERT INTO _candidate_expr SELECT s.target_gid, 'HJ', s.metadata, s.lchild, s.rchild, CAST(NULL AS UUID), 'join_impl_hj' FROM join_impl_source s;

WITH join_impl_source AS (
    SELECT c.target_gid, c.metadata, c.lchild, c.rchild, c.scalar_from_expr FROM _candidate_expr c WHERE c.kind = 'Join'
    UNION ALL SELECT jb.gid as target_gid, jb.metadata, jb.lchild, jb.rchild, jb.expr_id as scalar_from_expr FROM _join_base jb WHERE jb.kind = 'Join'
)
INSERT INTO _candidate_expr SELECT s.target_gid, 'NLJ', s.metadata, s.lchild, s.rchild, s.scalar_from_expr, 'join_impl_nlj' FROM join_impl_source s;

DROP TABLE IF EXISTS _candidate_expr_dedup;
CREATE TEMP TABLE _candidate_expr_dedup AS
WITH ranked AS (
    SELECT c.*, row_number() over (partition by c.target_gid, c.kind, c.metadata, c.lchild, c.rchild, c.scalar_from_expr order by c.origin) as rn
    FROM _candidate_expr c
)
SELECT target_gid, kind, metadata, lchild, rchild, scalar_from_expr, origin
FROM ranked
WHERE rn = 1
  AND NOT EXISTS (
      SELECT 1 FROM _join_base jb
      WHERE jb.gid = ranked.target_gid AND jb.kind = ranked.kind AND coalesce(jb.metadata, '') = coalesce(ranked.metadata, '')
        AND jb.lchild = ranked.lchild AND jb.rchild = ranked.rchild
        AND NOT EXISTS (
            (SELECT scalar_id, position FROM expression_scalar es WHERE es.expression_id = jb.expr_id
             EXCEPT SELECT scalar_id, position FROM expression_scalar src WHERE src.expression_id = ranked.scalar_from_expr)
            UNION ALL
            (SELECT scalar_id, position FROM expression_scalar src WHERE src.expression_id = ranked.scalar_from_expr
             EXCEPT SELECT scalar_id, position FROM expression_scalar es WHERE es.expression_id = jb.expr_id)
        )
  );


DROP TABLE IF EXISTS _new_expr;
CREATE TEMP TABLE _new_expr AS SELECT uuid() as new_expr_id, target_gid, kind, metadata, lchild, rchild, scalar_from_expr, origin FROM _candidate_expr_dedup;

INSERT INTO expression (id, group_id, kind, metadata, cost)
SELECT ne.new_expr_id, ne.target_gid, ne.kind, ne.metadata, NULL FROM _new_expr ne;

INSERT INTO expression_input (expression_id, input_group, position)
SELECT new_expr_id, lchild, 0 FROM _new_expr WHERE lchild IS NOT NULL
UNION ALL SELECT new_expr_id, rchild, 1 FROM _new_expr WHERE rchild IS NOT NULL
ON CONFLICT DO NOTHING;

INSERT INTO expression_scalar (expression_id, scalar_id, position)
SELECT ne.new_expr_id, es.scalar_id, es.position FROM _new_expr ne
JOIN expression_scalar es ON es.expression_id = ne.scalar_from_expr
WHERE ne.scalar_from_expr IS NOT NULL
ON CONFLICT DO NOTHING;



UPDATE expression
SET cost = novos_custos.calculated_cost
FROM (
    WITH input_cards AS (
        -- 1. Pré-calcula as cardinalidades de todos os inputs de uma vez (substitui a função get_expression_input_cardinalities)
        SELECT
            ei.expression_id,
            ei.position,
            ei.input_group,
            COALESCE(mg.cardinality, 0.0) AS card
        FROM expression_input ei
        JOIN memo_group mg ON mg.id = ei.input_group
    ),
    agg_counts AS (
        -- 2. Pré-calcula o número de expressões escalares para o HashAggregate
        SELECT expression_id, COUNT(*) as num_exprs
        FROM expression_scalar
        GROUP BY expression_id
    ),
    matriz_custos AS (
        -- 3. Achata os dados: coloca o filho esquerdo (card_0) e o filho direito (card_1) na mesma linha da expressão pai
        SELECT
            e.id AS expr_id,
            e.kind,
            COALESCE(mg.cardinality, 0.0) AS group_card,
            COALESCE(i0.card, 0.0) AS card_0,
            COALESCE(i1.card, 0.0) AS card_1,
            COALESCE(ac.num_exprs, 0) AS num_exprs
        FROM expression e
        JOIN memo_group mg ON mg.id = e.group_id
        LEFT JOIN input_cards i0 ON i0.expression_id = e.id AND i0.position = 0
        LEFT JOIN input_cards i1 ON i1.expression_id = e.id AND i1.position = 1
        LEFT JOIN agg_counts ac ON ac.expression_id = e.id
    )
    -- 4. Aplica as fórmulas matemáticas (Substitui o compute_expression_cost e as funções cost__)
    SELECT
        expr_id,
        CASE kind
            WHEN 'Remap' THEN 1.0
            WHEN 'EnforcerSort' THEN card_0 * GREATEST(ln(1.0 + card_0), 1.0)
            WHEN 'TableScan' THEN group_card * 2.0
            WHEN 'NLJoin' THEN (card_0 * card_1 * 5.0) + card_0
            WHEN 'NLJ' THEN (card_0 * card_1 * 5.0) + card_0
            WHEN 'HashJoin' THEN (card_0 * 2.0) + card_1
            WHEN 'HJ' THEN (card_0 * 2.0) + card_1
            WHEN 'PhysicalFilter' THEN card_0 * 5.0
            WHEN 'Filter' THEN card_0 * 5.0
            WHEN 'PhysicalProject' THEN card_0 * 5.0
            WHEN 'Project' THEN card_0 * 5.0
            WHEN 'HashAggregate' THEN card_0 * num_exprs * 5.0
            ELSE NULL
        END AS calculated_cost
    FROM matriz_custos
) AS novos_custos
WHERE expression.id = novos_custos.expr_id;

-- Limpeza
DELETE FROM memo_group mg WHERE mg.id IN (SELECT new_gid FROM _new_assoc_groups) AND NOT EXISTS (SELECT 1 FROM expression e WHERE e.group_id = mg.id);

-- Apuramento do tempo final
UPDATE optimize_time SET end_ts = current_timestamp;

-- O DuckDB imprime a diferença exata do tempo com date_diff
SELECT date_diff('microsecond', start_ts, end_ts) / 1000000.0 AS optimization_time_seconds FROM optimize_time;

-- Apresentar Delatório de linhas (Sem bytes, porque o DuckDB trata a memória de forma global)
Create TABLE size_summary AS
WITH size_after AS (
    SELECT 'expression'::text as table_name, count(*)::BIGINT as rows_after FROM expression
    UNION ALL SELECT 'expression_input', count(*) FROM expression_input
    UNION ALL SELECT 'expression_scalar', count(*) FROM expression_scalar
    UNION ALL SELECT 'memo_group', count(*) FROM memo_group
)
SELECT b.table_name, b.rows_before, a.rows_after, (a.rows_after - b.rows_before) as delta_rows
FROM size_before b JOIN size_after a USING (table_name)
ORDER BY b.table_name;
