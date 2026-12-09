-- Q7. For each pickup borough, what are the top 3 drop-off zones?
WITH pairs AS (
    SELECT pz.borough AS pickup_borough, dcur.zone AS dropoff_zone, count(*) AS trips
    FROM gold.fact_trips f
    JOIN gold.dim_zone pz   ON pz.zone_key = f.pickup_zone_key
    JOIN gold.dim_zone dz   ON dz.zone_key = f.dropoff_zone_key
    JOIN gold.dim_zone dcur ON dcur.location_id = dz.location_id AND dcur.is_current
    WHERE pz.borough NOT IN ('Unknown', 'N/A')
    GROUP BY 1, 2
),
ranked AS (
    SELECT *, row_number() OVER (PARTITION BY pickup_borough ORDER BY trips DESC) AS rn
    FROM pairs
)
SELECT pickup_borough, rn AS rank, dropoff_zone, trips
FROM ranked
WHERE rn <= 3
ORDER BY pickup_borough, rn;
