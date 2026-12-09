-- SCD Type 2 on gold.dim_zone.
-- The TLC zone list rarely changes, so we SIMULATE a reclassification effective 2026-02-01
-- (documented in the README). When a zone's attributes change we do NOT overwrite the row:
--   1) close the current version (valid_to = effective date, is_current = false)
--   2) insert a new version (valid_from = effective date, valid_to = 9999-12-31, is_current = true)
--   3) re-point facts on/after the effective date to the new version's zone_key
-- Re-runnable: running it twice changes nothing the second time.

-- The change log: what changed, and from when (simulated for this portfolio project).
DROP TABLE IF EXISTS gold.zone_change_log;
CREATE TABLE gold.zone_change_log (
    location_id     INT  NOT NULL,
    borough         TEXT,
    zone            TEXT,
    service_zone    TEXT,
    effective_date  DATE NOT NULL,
    change_note     TEXT
);
INSERT INTO gold.zone_change_log VALUES
    (1,   'EWR',       'Newark Airport',                          'Airports',    DATE '2026-02-01', 'service_zone EWR -> Airports'),
    (7,   'Queens',    'Astoria',                                 'Yellow Zone', DATE '2026-02-01', 'service_zone Boro Zone -> Yellow Zone'),
    (239, 'Manhattan', 'Upper West Side South / Lincoln Square',  'Yellow Zone', DATE '2026-02-01', 'zone renamed');

BEGIN;

-- 1) Close the current version of every zone whose attributes really changed.
UPDATE gold.dim_zone AS d
SET    valid_to = c.effective_date,
       is_current = FALSE
FROM   gold.zone_change_log AS c
WHERE  d.location_id = c.location_id
  AND  d.is_current
  AND  d.valid_from < c.effective_date
  AND  (d.borough, d.zone, d.service_zone) IS DISTINCT FROM (c.borough, c.zone, c.service_zone);

-- 2) Insert the new version for zones that no longer have a current row.
INSERT INTO gold.dim_zone (location_id, borough, zone, service_zone, valid_from, valid_to, is_current)
SELECT c.location_id, c.borough, c.zone, c.service_zone, c.effective_date, DATE '9999-12-31', TRUE
FROM   gold.zone_change_log AS c
WHERE  NOT EXISTS (
    SELECT 1 FROM gold.dim_zone AS d
    WHERE d.location_id = c.location_id AND d.is_current
);

-- 3) Re-point facts to the zone version that was valid on the pickup date.
UPDATE gold.fact_trips AS f
SET    pickup_zone_key = v.zone_key
FROM   gold.dim_zone AS old, gold.dim_zone AS v
WHERE  f.pickup_zone_key = old.zone_key
  AND  v.location_id = old.location_id
  AND  f.pickup_at::date >= v.valid_from AND f.pickup_at::date < v.valid_to
  AND  v.zone_key <> old.zone_key;

UPDATE gold.fact_trips AS f
SET    dropoff_zone_key = v.zone_key
FROM   gold.dim_zone AS old, gold.dim_zone AS v
WHERE  f.dropoff_zone_key = old.zone_key
  AND  v.location_id = old.location_id
  AND  f.pickup_at::date >= v.valid_from AND f.pickup_at::date < v.valid_to
  AND  v.zone_key <> old.zone_key;

COMMIT;

-- Show the history for the changed zones, and how many trips point at each version.
SELECT d.location_id, d.zone_key, d.zone, d.service_zone, d.valid_from, d.valid_to, d.is_current,
       (SELECT count(*) FROM gold.fact_trips f WHERE f.pickup_zone_key = d.zone_key) AS pickup_trips
FROM gold.dim_zone AS d
WHERE d.location_id IN (SELECT location_id FROM gold.zone_change_log)
ORDER BY d.location_id, d.valid_from;
