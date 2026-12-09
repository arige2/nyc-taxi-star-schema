-- Q3. Which 10 pickup zones have the most trips, and what share of all trips is that?
WITH by_zone AS (
    SELECT cur.borough, cur.zone, count(*) AS trips
    FROM gold.fact_trips f
    JOIN gold.dim_zone z   ON z.zone_key = f.pickup_zone_key
    JOIN gold.dim_zone cur ON cur.location_id = z.location_id AND cur.is_current  -- report current names
    GROUP BY cur.borough, cur.zone
)
SELECT zone, borough, trips,
       round(100.0 * trips / sum(trips) OVER (), 2) AS pct_of_all_trips,
       round(100.0 * sum(trips) OVER (ORDER BY trips DESC ROWS UNBOUNDED PRECEDING)
             / sum(trips) OVER (), 1)                AS running_pct
FROM by_zone
ORDER BY trips DESC
LIMIT 10;
