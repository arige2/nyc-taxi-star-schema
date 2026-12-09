"""Load one month of NYC yellow taxi trips (Parquet) into bronze.yellow_trips_raw."""
import os
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

import pyarrow.parquet as pq
from dotenv import load_dotenv
from sqlalchemy import create_engine, text
from sqlalchemy.engine import URL

SCHEMA = "bronze"
TABLE = "yellow_trips_raw"


def get_engine():
    load_dotenv()
    url = URL.create(
        "postgresql+psycopg",
        username=os.environ["POSTGRES_USER"],
        password=os.environ["POSTGRES_PASSWORD"],
        host=os.environ["POSTGRES_HOST"],
        port=int(os.environ["POSTGRES_PORT"]),
        database=os.environ["POSTGRES_DB"],
    )
    return create_engine(url)


def load_file(path: Path, batch_size: int = 100_000) -> int:
    engine = get_engine()

    with engine.begin() as conn:
        conn.execute(text(f"CREATE SCHEMA IF NOT EXISTS {SCHEMA}"))
        exists = conn.execute(text(f"SELECT to_regclass('{SCHEMA}.{TABLE}')")).scalar()
        if exists:
            conn.execute(
                text(f"DELETE FROM {SCHEMA}.{TABLE} WHERE _source_file = :f"),
                {"f": path.name},
            )

    loaded_at = datetime.now(timezone.utc)
    total = 0
    start = time.time()

    for batch in pq.ParquetFile(path).iter_batches(batch_size=batch_size):
        df = batch.to_pandas()
        df.columns = [c.lower() for c in df.columns]
        df["_source_file"] = path.name
        df["_loaded_at"] = loaded_at
        df.to_sql(TABLE, engine, schema=SCHEMA, if_exists="append",
                  index=False, method="multi", chunksize=2_000)
        total += len(df)
        print(f"  {total:,} rows loaded ({time.time() - start:.0f}s)")

    print(f"Done: {total:,} rows from {path.name}")
    return total


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: python src/load_bronze.py <path/to/file.parquet>")
    load_file(Path(sys.argv[1]))
