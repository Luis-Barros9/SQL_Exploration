-- select A.a, B.c, C.d from A
--    join B on A.b = B.b
--    join C on B.c = C.c
-- where B.b = 4;
create table A (
    a int,
    b int
);

create table B (
    b int,
    c int
);

create table C (
    c int,
    d int
);

-- create indexes on the join keys to speed up the joins, avoiding tableScans
create index idx_a_b on A(b);
create index idx_b_b on B(b);
create index idx_c_c on C(c);
