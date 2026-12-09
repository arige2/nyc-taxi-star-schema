-- Q8. How does the payment mix (card, cash, other) shift by month?
WITH by_type AS (
    SELECT d.month, d.month_name, p.payment_type_name, count(*) AS trips
    FROM gold.fact_trips f
    JOIN gold.dim_date d         ON d.date_key = f.pickup_date_key
    JOIN gold.dim_payment_type p ON p.payment_type_id = f.payment_type_id
    GROUP BY 1, 2, 3
)
SELECT month_name, payment_type_name, trips,
       round(100.0 * trips / sum(trips) OVER (PARTITION BY month), 1) AS pct_of_month
FROM by_type
ORDER BY month, trips DESC;
