-- Q4. What tip percentage do riders leave by pickup borough (credit card trips)?
WITH card_trips AS (
    SELECT z.borough, f.tip_amount, f.fare_amount
    FROM gold.fact_trips f
    JOIN gold.dim_zone z ON z.zone_key = f.pickup_zone_key
    WHERE f.payment_type_id = 1          -- credit card: tips are recorded
      AND f.fare_amount > 0
)
SELECT borough,
       count(*)                                              AS card_trips,
       round(100.0 * sum(tip_amount) / sum(fare_amount), 1)  AS tip_pct_of_fare,
       round(avg(tip_amount), 2)                             AS avg_tip_usd
FROM card_trips
GROUP BY borough
HAVING count(*) >= 1000
ORDER BY tip_pct_of_fare DESC;
