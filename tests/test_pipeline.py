"""Data tests for the NYC taxi pipeline.
 
Run after `make all` (they query the live Postgres from .env):  pytest -v
The first test is a pure unit test and needs no database.
"""
import sys
from pathlib import Path
 
import pyarrow as pa
import pytest
 
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
from load_bronze import TRIP_COLUMNS, batch_to_csv, connect  # noqa: E402
 
 
# ---------- unit test (no database) ----------
 
def test_batch_to_csv_lowercases_casts_and_tags_source():
    n = 2
    data = {name.upper() if name == "vendorid" else name: pa.nulls(n, typ) for name, (_, typ) in TRIP_COLUMNS.items()}
    data["VENDORID"] = pa.array([1, 2], pa.int64())       # wrong case + wrong type on purpose
    batch = pa.RecordBatch.from_pydict(data)
 
    lines = batch_to_csv(batch, "yellow_tripdata_2026-01.parquet").decode().strip().splitlines()
 
    assert len(lines) == n
    assert lines[0].startswith("1,")                         # vendorid first, cast to int
    assert lines[0].endswith('"yellow_tripdata_2026-01.parquet"')
    assert lines[0].count(",") == len(TRIP_COLUMNS)          # 20 columns + _source_file
 
 
# ---------- data tests (need the database) ----------
 
@pytest.fixture(scope="module")
def db():
    with connect() as conn:
        yield conn
 
 
def scalar(db, sql):
    return db.execute(sql).fetchone()[0]
 
 
def test_bronze_has_rows_for_every_file(db):
    rows = db.execute("SELECT _source_file, count(*) FROM bronze.yellow_trips_raw GROUP BY 1").fetchall()
    assert rows, "bronze is empty"
    assert all(count > 0 for _, count in rows)
    assert scalar(db, "SELECT count(*) FROM bronze.taxi_zone_lookup") >= 260
 
 
def test_silver_plus_rejections_reconciles_to_bronze(db):
    bronze = scalar(db, "SELECT count(*) FROM bronze.yellow_trips_raw")
    silver = scalar(db, "SELECT count(*) FROM silver.yellow_trips")
    rejected = scalar(db, "SELECT coalesce(sum(rejected_rows), 0) FROM silver.dq_rejections")
    assert silver + rejected == bronze
 
 
def test_silver_rows_obey_cleaning_rules(db):
    bad = scalar(db, """
        SELECT count(*) FROM silver.yellow_trips
        WHERE dropoff_at <= pickup_at
           OR duration_min > 360
           OR trip_distance_mi <= 0 OR trip_distance_mi > 200
           OR fare_amount < 0 OR total_amount < 0
           OR date_trunc('month', pickup_at)::date
              <> to_date(substring(source_file FROM '\\d{4}-\\d{2}'), 'YYYY-MM')
    """)
    assert bad == 0
 
 
def test_silver_has_no_duplicate_trips(db):
    dupes = scalar(db, """
        SELECT count(*) FROM (
            SELECT 1 FROM silver.yellow_trips
            GROUP BY vendor_id, pickup_at, dropoff_at, pickup_location_id, dropoff_location_id, total_amount
            HAVING count(*) > 1
        ) d
    """)
    assert dupes == 0
 
 
def test_fact_has_one_row_per_silver_trip(db):
    assert scalar(db, "SELECT count(*) FROM gold.fact_trips") == scalar(db, "SELECT count(*) FROM silver.yellow_trips")
 
 
def test_fact_foreign_keys_are_enforced(db):
    fk_count = scalar(db, """
        SELECT count(*) FROM pg_constraint
        WHERE conrelid = 'gold.fact_trips'::regclass AND contype = 'f'
    """)
    assert fk_count == 5
 
 
def test_dim_date_has_no_gaps(db):
    days, span = db.execute(
        "SELECT count(*), max(full_date) - min(full_date) + 1 FROM gold.dim_date"
    ).fetchone()
    assert days == span
 
 
def test_scd2_one_current_row_per_zone(db):
    bad = scalar(db, """
        SELECT count(*) FROM (
            SELECT location_id FROM gold.dim_zone
            GROUP BY location_id HAVING count(*) FILTER (WHERE is_current) <> 1
        ) z
    """)
    assert bad == 0
 
 
def test_scd2_versions_do_not_overlap(db):
    overlaps = scalar(db, """
        SELECT count(*) FROM (
            SELECT valid_to, lead(valid_from) OVER (PARTITION BY location_id ORDER BY valid_from) AS next_from
            FROM gold.dim_zone
        ) v
        WHERE next_from IS NOT NULL AND next_from <> valid_to
    """)
    assert overlaps == 0
 
 
def test_scd2_facts_point_to_version_valid_at_pickup(db):
    wrong = scalar(db, """
        SELECT count(*) FROM gold.fact_trips f
        JOIN gold.dim_zone z ON z.zone_key = f.pickup_zone_key
        WHERE NOT (f.pickup_at::date >= z.valid_from AND f.pickup_at::date < z.valid_to)
    """)
    assert wrong == 0
 