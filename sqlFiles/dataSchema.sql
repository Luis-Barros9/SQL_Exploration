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
