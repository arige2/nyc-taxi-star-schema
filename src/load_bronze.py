"""Load NYC TLC files into the bronze schema using Postgres COPY (fast bulk load).

Usage:
    python src/load_bronze.py data/raw/yellow_tripdata_2026-01.parquet [more files...]
    python src/load_bronze.py data/raw/taxi_zone_lookup.csv
"""
import io
import os
import sys
import time
from pathlib import Path

import psycopg
import pyarrow as pa
import pyarrow.csv as pacsv
import pyarrow.parquet as pq
from dotenv import load_dotenv

TRIPS_TABLE = "bronze.yellow_trips_raw"
ZONES_TABLE = "bronze.taxi_zone_lookup"

# Target columns (lowercase) -> (Postgres type, Arrow type). Order matters for COPY.
TRIP_COLUMNS = {
    "vendorid": ("INTEGER", pa.int32()),
    "tpep_pickup_datetime": ("TIMESTAMP", pa.timestamp("us")),
    "tpep_dropoff_datetime": ("TIMESTAMP", pa.timestamp("us")),
    "passenger_count": ("BIGINT", pa.int64()),
    "trip_distance": ("DOUBLE PRECISION", pa.float64()),
    "ratecodeid": ("BIGINT", pa.int64()),
    "store_and_fwd_flag": ("TEXT", pa.string()),
    "pulocationid": ("INTEGER", pa.int32()),
    "dolocationid": ("INTEGER", pa.int32()),
    "payment_type": ("BIGINT", pa.int64()),
    "fare_amount": ("DOUBLE PRECISION", pa.float64()),
    "extra": ("DOUBLE PRECISION", pa.float64()),
    "mta_tax": ("DOUBLE PRECISION", pa.float64()),
    "tip_amount": ("DOUBLE PRECISION", pa.float64()),
    "tolls_amount": ("DOUBLE PRECISION", pa.float64()),
    "improvement_surcharge": ("DOUBLE PRECISION", pa.float64()),
    "total_amount": ("DOUBLE PRECISION", pa.float64()),
    "congestion_surcharge": ("DOUBLE PRECISION", pa.float64()),
    "airport_fee": ("DOUBLE PRECISION", pa.float64()),
    "cbd_congestion_fee": ("DOUBLE PRECISION", pa.float64()),
}


def connect() -> psycopg.Connection:
    load_dotenv()
    return psycopg.connect(
        host=os.environ["POSTGRES_HOST"],
        port=int(os.environ["POSTGRES_PORT"]),
        user=os.environ["POSTGRES_USER"],
        password=os.environ["POSTGRES_PASSWORD"],
        dbname=os.environ["POSTGRES_DB"],
    )


def create_tables(conn: psycopg.Connection) -> None:
    trip_cols = ",\n    ".join(f"{name} {pg_type}" for name, (pg_type, _) in TRIP_COLUMNS.items())
    conn.execute("CREATE SCHEMA IF NOT EXISTS bronze")
    conn.execute(f"""
        CREATE TABLE IF NOT EXISTS {TRIPS_TABLE} (
            {trip_cols},
            _source_file TEXT NOT NULL,
            _loaded_at TIMESTAMPTZ NOT NULL DEFAULT now()
        )""")
    conn.execute(f"""
        CREATE TABLE IF NOT EXISTS {ZONES_TABLE} (
            locationid INTEGER,
            borough TEXT,
            zone TEXT,
            service_zone TEXT,
            _loaded_at TIMESTAMPTZ NOT NULL DEFAULT now()
        )""")


def batch_to_csv(batch: pa.RecordBatch, source_file: str) -> bytes:
    """Lowercase names, force our column types, add _source_file, return CSV bytes."""
    table = pa.Table.from_batches([batch])
    table = table.rename_columns([c.lower() for c in table.column_names])
    arrays = [table[name].cast(arrow_type) for name, (_, arrow_type) in TRIP_COLUMNS.items()]
    arrays.append(pa.array([source_file] * table.num_rows, pa.string()))
    out = pa.Table.from_arrays(arrays, names=[*TRIP_COLUMNS, "_source_file"])
    buf = io.BytesIO()
    pacsv.write_csv(out, buf, pacsv.WriteOptions(include_header=False))
    return buf.getvalue()


def load_trips(conn: psycopg.Connection, path: Path, batch_size: int = 250_000) -> int:
    conn.execute(f"DELETE FROM {TRIPS_TABLE} WHERE _source_file = %s", (path.name,))
    columns = ", ".join([*TRIP_COLUMNS, "_source_file"])
    total = 0
    with conn.cursor() as cur:
        with cur.copy(f"COPY {TRIPS_TABLE} ({columns}) FROM STDIN WITH (FORMAT csv)") as copy:
            for batch in pq.ParquetFile(path).iter_batches(batch_size=batch_size):
                copy.write(batch_to_csv(batch, path.name))
                total += batch.num_rows
                print(f"  {total:,} rows sent")
    return total


def load_zones(conn: psycopg.Connection, path: Path) -> int:
    conn.execute(f"TRUNCATE {ZONES_TABLE}")
    with conn.cursor() as cur:
        with cur.copy(
            f"COPY {ZONES_TABLE} (locationid, borough, zone, service_zone) "
            "FROM STDIN WITH (FORMAT csv, HEADER true)"
        ) as copy:
            copy.write(path.read_bytes())
        return cur.execute(f"SELECT count(*) FROM {ZONES_TABLE}").fetchone()[0]


def main(paths: list[str]) -> None:
    with connect() as conn:
        create_tables(conn)
        conn.commit()
        for p in map(Path, paths):
            start = time.time()
            print(f"Loading {p.name} ...")
            rows = load_zones(conn, p) if p.suffix == ".csv" else load_trips(conn, p)
            conn.commit()  # each file is all-or-nothing
            print(f"Done: {rows:,} rows from {p.name} in {time.time() - start:.0f}s")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: python src/load_bronze.py <file.parquet|file.csv> [...]")
    main(sys.argv[1:])
