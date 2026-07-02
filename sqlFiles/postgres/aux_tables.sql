-- Executar ANTES de iniciar o loop de exploração

DROP TABLE IF EXISTS _explore_time;
CREATE UNLOGGED TABLE _explore_time (
    start_ts timestamptz,
    end_ts timestamptz
);

DROP TABLE IF EXISTS _join_base;
CREATE UNLOGGED TABLE _join_base (
    expr_id uuid,
    gid uuid,
    kind varchar(32),
    metadata varchar(64),
    lchild uuid,
    rchild uuid
);

DROP TABLE IF EXISTS _assoc_join_base;
CREATE UNLOGGED TABLE _assoc_join_base (
    expr_id uuid,
    gid uuid,
    kind varchar(32),
    metadata varchar(64),
    lchild uuid,
    rchild uuid
);

DROP TABLE IF EXISTS _assoc_join_refs;
CREATE UNLOGGED TABLE _assoc_join_refs (
    expr_id uuid,
    gid uuid,
    column_refs int[]
);

DROP TABLE IF EXISTS _candidate_expr;
CREATE UNLOGGED TABLE _candidate_expr (
    target_gid uuid,
    kind varchar(32),
    metadata varchar(64),
    lchild uuid,
    rchild uuid,
    scalar_from_expr uuid
);

DROP TABLE IF EXISTS _assoc_rows;
CREATE UNLOGGED TABLE _assoc_rows (
    assoc_id bigint,
    u_expr_id uuid,
    d_expr_id uuid,
    ugid uuid,
    dgid uuid,
    a uuid,
    b uuid,
    c uuid,
    u_metadata varchar(64),
    d_metadata varchar(64)
);

DROP TABLE IF EXISTS _new_assoc_groups;
CREATE UNLOGGED TABLE _new_assoc_groups (
    new_gid uuid,
    assoc_id bigint,
    u_metadata varchar(64)
);

DROP TABLE IF EXISTS _candidate_expr_dedup;
CREATE UNLOGGED TABLE _candidate_expr_dedup (
    target_gid uuid,
    kind varchar(32),
    metadata varchar(64),
    lchild uuid,
    rchild uuid,
    scalar_from_expr uuid
);

DROP TABLE IF EXISTS _new_expr;
CREATE UNLOGGED TABLE _new_expr (
    new_expr_id uuid,
    target_gid uuid,
    kind varchar(32),
    metadata varchar(64),
    lchild uuid,
    rchild uuid,
    scalar_from_expr uuid
);