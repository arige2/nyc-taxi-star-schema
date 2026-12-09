-- Q1. How do trips and revenue change month over month?
WITH monthly AS (
    SELECT d.year, d.month, d.month_name,
           count(*)               AS trips,
           sum(f.total_amount)    AS revenue
    FROM gold.fact_trips f
    JOIN gold.dim_date d ON d.date_key = f.pickup_date_key
    GROUP BY d.year, d.month, d.month_name
)
SELECT month_name,
       trips,
       round(revenue, 0) AS revenue_usd,
       round(100.0 * (trips - lag(trips) OVER (ORDER BY year, month))
             / lag(trips) OVER (ORDER BY year, month), 1) AS trips_mom_pct
FROM monthly
ORDER BY year, month;
