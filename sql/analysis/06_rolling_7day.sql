-- Q6. Which were the 10 busiest days, and how did each compare to its 7-day rolling average?
WITH daily AS (
    SELECT d.full_date, d.day_name, count(*) AS trips
    FROM gold.fact_trips f
    JOIN gold.dim_date d ON d.date_key = f.pickup_date_key
    GROUP BY d.full_date, d.day_name
),
with_avg AS (
    SELECT *,
           round(avg(trips) OVER (ORDER BY full_date ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 0)
               AS rolling_7day_avg
    FROM daily
)
SELECT full_date, day_name, trips, rolling_7day_avg,
       round(100.0 * (trips - rolling_7day_avg) / rolling_7day_avg, 1) AS pct_above_avg
FROM with_avg
ORDER BY trips DESC
LIMIT 10;
