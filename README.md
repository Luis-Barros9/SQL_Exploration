# SQL_Exploration

Currently working on the presistence of the search space of optds`s query optimizer. This projects aims to execute some phases of the optimization process inside a sql database, such as postgres. Executing transformation rules such as join reordering inside sql 


## Setup

In this project we will use a postgres database, for a simple deployment the showcase will use a docker container

```bash
docker run --name postgres-optd -e POSTGRES_USER=optd -e POSTGRES_PASSWORD=password -e POSTGRES_DB=optd -p 5432:5432 -d postgres:18
```

### Copy files into Docker

Copy SQL scripts into the container:

```bash
docker cp sqlFiles postgres-optd:/tmp/
docker cp data postgres-optd:/tmp/
```


### Execute SQL files in Docker

Connect to the PostgreSQL database inside the container and run a script:

```bash
docker exec -it postgres-optd psql -U optd -d optd -f /tmp/optdLogical.sql
```



Access the PostgreSQL console inside the container:

```bash
docker exec -it postgres-optd psql -U optd -d optd
```


## Loader: NDJSON memo files → Postgres

This workspace includes a small loader script that imports NDJSON memo files in `data/memoData` into Postgres tables defined in `sqlFiles/memo.sql`.


1. Install Python dependencies:

```powershell
python -m pip install -r scripts/requirements.txt
```

2. (Docker) Run Postgres as above and ensure the container exposes port `5432` to the host (the example does).

3. Create tables using the schema in `sqlFiles/memo.sql`:

```powershell
docker cp sqlFiles/memo.sql postgres-optd:/tmp/
docker exec -it postgres-optd psql -U optd -d optd -f /tmp/memo.sql
```

Alternatively run `psql` from the host if you have it and the container maps port 5432:

```powershell
psql -h localhost -U optd -d optd -f sqlFiles/memo.sql
```

4. Configure connection environment variables and run the loader. Example using host-mapped port:

```powershell
$env:PGHOST = "localhost"
$env:PGPORT = "5432"
$env:PGUSER = "optd"
$env:PGPASSWORD = "password"
$env:PGDATABASE = "optd"

# Run loader (auto-uses env vars):
python scripts/load_memo_ndjson.py --dir data/memoData

# Or let the script inspect the Docker container to discover the mapped port:
python scripts/load_memo_ndjson.py --dir data/memoData --docker --container postgres-optd
```