-- Q2. What are the 3 busiest pickup hours on weekdays vs weekends?
WITH hourly AS (
    SELECT CASE WHEN d.is_weekend THEN 'Weekend' ELSE 'Weekday' END AS day_type,
           f.pickup_hour,
           count(*) AS trips
    FROM gold.fact_trips f
    JOIN gold.dim_date d ON d.date_key = f.pickup_date_key
    GROUP BY 1, 2
),
ranked AS (
    SELECT *, rank() OVER (PARTITION BY day_type ORDER BY trips DESC) AS hour_rank
    FROM hourly
)
SELECT day_type, hour_rank, pickup_hour || ':00' AS hour, trips
FROM ranked
WHERE hour_rank <= 3
ORDER BY day_type, hour_rank;
