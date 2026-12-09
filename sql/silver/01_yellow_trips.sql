-- Silver: cleaned yellow taxi trips, plus a data-quality table of what was removed and why.
-- Re-runnable: rebuilds both tables from bronze every time.

CREATE SCHEMA IF NOT EXISTS silver;
DROP TABLE IF EXISTS silver.yellow_trips;
DROP TABLE IF EXISTS silver.dq_rejections;

-- Step 1: tag every bronze row with the FIRST rule it breaks (NULL = clean).
CREATE TEMP TABLE trips_checked AS
WITH typed AS (
    SELECT
        t.*,
        to_date(substring(t._source_file FROM '\d{4}-\d{2}'), 'YYYY-MM') AS file_month,
        EXTRACT(EPOCH FROM (t.tpep_dropoff_datetime - t.tpep_pickup_datetime)) / 60.0 AS duration_min
    FROM bronze.yellow_trips_raw AS t
),
flagged AS (
    SELECT
        typed.*,
        CASE
            WHEN date_trunc('month', typed.tpep_pickup_datetime)::date <> typed.file_month
                THEN 'pickup_outside_file_month'
            WHEN typed.duration_min <= 0                  THEN 'non_positive_duration'
            WHEN typed.duration_min > 360                 THEN 'duration_over_6h'
            WHEN coalesce(typed.trip_distance, 0) <= 0    THEN 'non_positive_distance'
            WHEN typed.trip_distance > 200                THEN 'distance_over_200mi'
            WHEN typed.fare_amount < 0 OR typed.total_amount < 0 THEN 'negative_amount'
            WHEN pu.locationid IS NULL OR dz.locationid IS NULL  THEN 'unknown_zone'
        END AS rule_broken,
        ROW_NUMBER() OVER (
            PARTITION BY typed.vendorid, typed.tpep_pickup_datetime, typed.tpep_dropoff_datetime,
                         typed.pulocationid, typed.dolocationid, typed.total_amount
            ORDER BY typed._loaded_at
        ) AS copy_number
    FROM typed
    LEFT JOIN bronze.taxi_zone_lookup AS pu ON pu.locationid = typed.pulocationid
    LEFT JOIN bronze.taxi_zone_lookup AS dz ON dz.locationid = typed.dolocationid
)
SELECT
    flagged.*,
    coalesce(rule_broken, CASE WHEN copy_number > 1 THEN 'duplicate' END) AS reject_reason
FROM flagged;

-- Step 2: clean rows -> silver, with friendly names and money as NUMERIC.
CREATE TABLE silver.yellow_trips AS
SELECT
    vendorid                                AS vendor_id,
    tpep_pickup_datetime                    AS pickup_at,
    tpep_dropoff_datetime                   AS dropoff_at,
    round(duration_min::numeric, 2)         AS duration_min,
    NULLIF(passenger_count, 0)              AS passenger_count,   -- 0 means "not recorded"
    trip_distance::numeric(8, 2)            AS trip_distance_mi,
    ratecodeid                              AS rate_code_id,
    store_and_fwd_flag,
    pulocationid                            AS pickup_location_id,
    dolocationid                            AS dropoff_location_id,
    payment_type                            AS payment_type_id,
    fare_amount::numeric(10, 2)             AS fare_amount,
    extra::numeric(10, 2)                   AS extra,
    mta_tax::numeric(10, 2)                 AS mta_tax,
    tip_amount::numeric(10, 2)              AS tip_amount,
    tolls_amount::numeric(10, 2)            AS tolls_amount,
    improvement_surcharge::numeric(10, 2)   AS improvement_surcharge,
    congestion_surcharge::numeric(10, 2)    AS congestion_surcharge,
    airport_fee::numeric(10, 2)             AS airport_fee,
    cbd_congestion_fee::numeric(10, 2)      AS cbd_congestion_fee,
    total_amount::numeric(10, 2)            AS total_amount,
    _source_file                            AS source_file
FROM trips_checked
WHERE reject_reason IS NULL;

ALTER TABLE silver.yellow_trips
    ADD COLUMN trip_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY;

-- Step 3: the receipt — how many rows each rule removed, per file.
CREATE TABLE silver.dq_rejections AS
SELECT _source_file AS source_file, reject_reason, count(*) AS rejected_rows
FROM trips_checked
WHERE reject_reason IS NOT NULL
GROUP BY 1, 2;

ANALYZE silver.yellow_trips;

-- Summary printed at the end of the run.
SELECT
    (SELECT count(*) FROM bronze.yellow_trips_raw)   AS bronze_rows,
    (SELECT count(*) FROM silver.yellow_trips)       AS silver_rows,
    (SELECT sum(rejected_rows) FROM silver.dq_rejections) AS rejected_rows;

SELECT reject_reason, sum(rejected_rows) AS rows
FROM silver.dq_rejections
GROUP BY 1
ORDER BY 2 DESC;
