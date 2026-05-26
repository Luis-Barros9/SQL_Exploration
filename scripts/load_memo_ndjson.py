"""
Load NDJSON memo files into Postgres tables defined in `sqlFiles/memo.sql`.

Usage:
  Set env vars: PGHOST, PGPORT, PGUSER, PGPASSWORD, PGDATABASE (or DATABASE_URL)
  python scripts/load_memo_ndjson.py --dir data/memoData

This script maps known NDJSON filenames to the tables/columns in the fixed schema
and inserts records in batches using psycopg2.
"""
import os
import json
import argparse
import subprocess
from pathlib import Path
from psycopg2 import connect
from psycopg2.extras import execute_values

# mapping: filename -> (table_name, [column order])
MAPPING = {
    "memo_group.ndjson": ("memo_group", ["id", "kind", "metadata", "cardinality", "columns"]),
    "expression.ndjson": ("expression", ["id", "group_id", "kind", "metadata"]),
    "expression_input.ndjson": ("expression_input", ["expression_id", "input_group", "position"]),
    "expression_scalar.ndjson": ("expression_scalar", ["expression_id", "scalar_id", "position"]),
    "scalar.ndjson": ("scalar", ["id", "kind", "metadata", "referenced", "parent_scalar", "position"]),
}

BATCH_SIZE = 1000


def get_conn(host=None, port=None):
    dsn = os.environ.get("DATABASE_URL")
    if dsn:
        return connect(dsn)
    params = {
        "host": host or os.environ.get("PGHOST", "localhost"),
        "port": int(port or os.environ.get("PGPORT", 5432)),
        "user": os.environ.get("PGUSER"),
        "password": os.environ.get("PGPASSWORD"),
        "dbname": os.environ.get("PGDATABASE"),
    }
    return connect(**{k: v for k, v in params.items() if v is not None})


def get_container_host_port(container_name: str) -> int | None:
    """Try to discover the host port mapped to container's 5432/tcp using `docker inspect`.
    Returns the host port as int or None if detection fails.
    """
    try:
        out = subprocess.check_output([
            "docker",
            "inspect",
            "--format",
            "{{(index (index .NetworkSettings.Ports \"5432/tcp\") 0).HostPort}}",
            container_name,
        ], text=True)
        port_str = out.strip()
        if port_str:
            return int(port_str)
    except Exception:
        return None
    return None


def normalize_value(val):
    # Keep None as None, booleans and numbers as-is, everything else -> str
    if val is None:
        return None
    if isinstance(val, (bool, int, float)):
        return val
    return str(val)


def load_file(conn, path: Path, table: str, cols: list):
    cur = conn.cursor()
    batch = []
    inserted = 0
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            obj = json.loads(line)
            row = []
            for c in cols:
                # obj keys may not exactly match column names (e.g., "id" -> "id")
                val = obj.get(c)
                # fallback: some files use slightly different key names
                if val is None:
                    alt = c
                    val = obj.get(alt)
                row.append(normalize_value(val))
            batch.append(tuple(row))
            if len(batch) >= BATCH_SIZE:
                cols_sql = ",".join(cols)
                sql = f"INSERT INTO {table} ({cols_sql}) VALUES %s ON CONFLICT DO NOTHING"
                execute_values(cur, sql, batch)
                conn.commit()
                inserted += len(batch)
                print(f"Inserted {inserted} rows into {table}")
                batch = []
    if batch:
        cols_sql = ",".join(cols)
        sql = f"INSERT INTO {table} ({cols_sql}) VALUES %s ON CONFLICT DO NOTHING"
        execute_values(cur, sql, batch)
        conn.commit()
        inserted += len(batch)
        print(f"Inserted {inserted} rows into {table}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dir", default="data/memoData", help="Directory with NDJSON files")
    parser.add_argument("--docker", action="store_true", help="Auto-detect Docker container port for postgres (uses localhost)")
    parser.add_argument("--container", default="postgres-optd", help="Docker container name to inspect when --docker is set")
    args = parser.parse_args()
    base = Path(args.dir)
    if not base.exists():
        print("Directory not found:", base)
        return

    host = None
    port = None
    if args.docker:
        detected = get_container_host_port(args.container)
        if detected:
            host = "localhost"
            port = detected
            print(f"Detected Docker container '{args.container}' mapped to host port {port}")
        else:
            print(f"Could not detect port for container '{args.container}', falling back to localhost:5432")

    conn = get_conn(host=host, port=port)
    try:
        for fname, (table, cols) in MAPPING.items():
            path = base / fname
            if not path.exists():
                print(f"Skipping missing file: {path}")
                continue
            print(f"Loading {path} -> {table} ({', '.join(cols)})")
            load_file(conn, path, table, cols)
    finally:
        conn.close()


if __name__ == "__main__":
    main()
