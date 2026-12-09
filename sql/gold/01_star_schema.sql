-- Gold: star schema for analytics.
--   fact_trips (one row per trip)  ->  dim_date, dim_zone, dim_payment_type, dim_vendor
-- Re-runnable: rebuilds everything from silver.

CREATE SCHEMA IF NOT EXISTS gold;
DROP TABLE IF EXISTS gold.fact_trips;
DROP TABLE IF EXISTS gold.dim_date;
DROP TABLE IF EXISTS gold.dim_zone;
DROP TABLE IF EXISTS gold.dim_payment_type;
DROP TABLE IF EXISTS gold.dim_vendor;

-- dim_date: one row per calendar day covered by the data.
CREATE TABLE gold.dim_date AS
SELECT
    to_char(d, 'YYYYMMDD')::int          AS date_key,
    d::date                              AS full_date,
    extract(year FROM d)::int            AS year,
    extract(quarter FROM d)::int         AS quarter,
    extract(month FROM d)::int           AS month,
    to_char(d, 'FMMonth')                AS month_name,
    extract(day FROM d)::int             AS day_of_month,
    extract(isodow FROM d)::int          AS day_of_week,   -- 1 = Monday ... 7 = Sunday
    to_char(d, 'FMDay')                  AS day_name,
    extract(isodow FROM d) IN (6, 7)     AS is_weekend
FROM generate_series(
    (SELECT min(pickup_at)::date FROM silver.yellow_trips),
    (SELECT max(pickup_at)::date FROM silver.yellow_trips),
    interval '1 day'
) AS d;
ALTER TABLE gold.dim_date ADD PRIMARY KEY (date_key);

-- dim_zone: built with SCD Type 2 columns from day one (history is added on Day 3).
CREATE TABLE gold.dim_zone (
    zone_key      INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- surrogate key
    location_id   INT  NOT NULL,                                   -- natural key from TLC
    borough       TEXT,
    zone          TEXT,
    service_zone  TEXT,
    valid_from    DATE NOT NULL,
    valid_to      DATE NOT NULL,
    is_current    BOOLEAN NOT NULL
);
INSERT INTO gold.dim_zone (location_id, borough, zone, service_zone, valid_from, valid_to, is_current)
SELECT locationid, borough, zone, service_zone, DATE '1900-01-01', DATE '9999-12-31', TRUE
FROM bronze.taxi_zone_lookup;

-- dim_payment_type: codes from the TLC data dictionary, plus any unexpected code found in the data.
CREATE TABLE gold.dim_payment_type AS
WITH known(payment_type_id, payment_type_name) AS (
    VALUES (0, 'Flex Fare trip'), (1, 'Credit card'), (2, 'Cash'),
           (3, 'No charge'), (4, 'Dispute'), (5, 'Unknown'), (6, 'Voided trip')
)
SELECT payment_type_id::bigint AS payment_type_id, payment_type_name FROM known
UNION
SELECT DISTINCT s.payment_type_id, 'Unlisted code ' || s.payment_type_id
FROM silver.yellow_trips AS s
WHERE s.payment_type_id IS NOT NULL
  AND s.payment_type_id NOT IN (SELECT payment_type_id FROM known);
ALTER TABLE gold.dim_payment_type ADD PRIMARY KEY (payment_type_id);

-- dim_vendor: technology providers that send the trip records.
CREATE TABLE gold.dim_vendor AS
WITH known(vendor_id, vendor_name) AS (
    VALUES (1, 'Creative Mobile Technologies, LLC'), (2, 'Curb Mobility, LLC'),
           (6, 'Myle Technologies Inc'), (7, 'Helix')
)
SELECT vendor_id, vendor_name FROM known
UNION
SELECT DISTINCT s.vendor_id, 'Unlisted vendor ' || s.vendor_id
FROM silver.yellow_trips AS s
WHERE s.vendor_id IS NOT NULL
  AND s.vendor_id NOT IN (SELECT vendor_id FROM known);
ALTER TABLE gold.dim_vendor ADD PRIMARY KEY (vendor_id);

-- fact_trips: measures + foreign keys. Zone keys are looked up "as of" the pickup date (SCD2-aware).
CREATE TABLE gold.fact_trips AS
SELECT
    s.trip_id,
    to_char(s.pickup_at, 'YYYYMMDD')::int  AS pickup_date_key,
    extract(hour FROM s.pickup_at)::int    AS pickup_hour,
    pz.zone_key                            AS pickup_zone_key,
    dz.zone_key                            AS dropoff_zone_key,
    s.payment_type_id,
    s.vendor_id,
    s.rate_code_id,
    s.pickup_at,
    s.dropoff_at,
    s.passenger_count,
    s.trip_distance_mi,
    s.duration_min,
    s.fare_amount,
    s.tip_amount,
    s.tolls_amount,
    coalesce(s.extra, 0) + coalesce(s.mta_tax, 0) + coalesce(s.improvement_surcharge, 0)
      + coalesce(s.congestion_surcharge, 0) + coalesce(s.airport_fee, 0)
      + coalesce(s.cbd_congestion_fee, 0)  AS surcharges_amount,
    s.total_amount
FROM silver.yellow_trips AS s
JOIN gold.dim_zone AS pz
  ON pz.location_id = s.pickup_location_id
 AND s.pickup_at::date >= pz.valid_from AND s.pickup_at::date < pz.valid_to
JOIN gold.dim_zone AS dz
  ON dz.location_id = s.dropoff_location_id
 AND s.pickup_at::date >= dz.valid_from AND s.pickup_at::date < dz.valid_to;

ALTER TABLE gold.fact_trips
    ADD PRIMARY KEY (trip_id),
    ADD FOREIGN KEY (pickup_date_key)  REFERENCES gold.dim_date (date_key),
    ADD FOREIGN KEY (pickup_zone_key)  REFERENCES gold.dim_zone (zone_key),
    ADD FOREIGN KEY (dropoff_zone_key) REFERENCES gold.dim_zone (zone_key),
    ADD FOREIGN KEY (payment_type_id)  REFERENCES gold.dim_payment_type (payment_type_id),
    ADD FOREIGN KEY (vendor_id)        REFERENCES gold.dim_vendor (vendor_id);

CREATE INDEX ON gold.fact_trips (pickup_date_key);
CREATE INDEX ON gold.fact_trips (pickup_zone_key);
ANALYZE gold.fact_trips;

-- Summary
SELECT 'fact_trips' AS table_name, count(*) AS rows FROM gold.fact_trips
UNION ALL SELECT 'dim_date', count(*) FROM gold.dim_date
UNION ALL SELECT 'dim_zone', count(*) FROM gold.dim_zone
UNION ALL SELECT 'dim_payment_type', count(*) FROM gold.dim_payment_type
UNION ALL SELECT 'dim_vendor', count(*) FROM gold.dim_vendor
UNION ALL SELECT 'silver.yellow_trips', count(*) FROM silver.yellow_trips;
