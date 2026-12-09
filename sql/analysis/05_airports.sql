-- Q5. How do trips from the three airports compare each month?
SELECT cur.zone                         AS airport,
       d.month_name,
       count(*)                         AS trips,
       round(avg(f.total_amount), 2)    AS avg_total_usd,
       round(avg(f.trip_distance_mi), 1) AS avg_miles,
       round(avg(f.duration_min), 1)    AS avg_minutes
FROM gold.fact_trips f
JOIN gold.dim_zone z   ON z.zone_key = f.pickup_zone_key
JOIN gold.dim_zone cur ON cur.location_id = z.location_id AND cur.is_current
JOIN gold.dim_date d   ON d.date_key = f.pickup_date_key
WHERE z.location_id IN (1, 132, 138)    -- Newark, JFK, LaGuardia
GROUP BY cur.zone, d.month, d.month_name
ORDER BY cur.zone, d.month;
