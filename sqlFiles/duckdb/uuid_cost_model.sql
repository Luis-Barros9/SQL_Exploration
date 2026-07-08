-- Vectorized Cost Model para DuckDB
-- Substitui todas as pequenas funções e procedimentos por um único UPDATE em massa.


-- Timer do DuckDB
DROP TABLE IF EXISTS _cost_time;
CREATE TEMP TABLE _cost_time(start_ts TIMESTAMP, end_ts TIMESTAMP);
INSERT INTO _cost_time VALUES (current_timestamp, NULL);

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


-- Apuramento do tempo final
UPDATE _cost_time SET end_ts = current_timestamp;

-- O DuckDB imprime a diferença exata do tempo com date_diff
SELECT date_diff('microsecond', start_ts, end_ts) / 1000000.0 AS cost_estimation_time_seconds FROM _cost_time;