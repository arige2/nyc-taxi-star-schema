-- Q0. Data quality: how many raw rows did each silver rule remove?
SELECT reject_reason,
       sum(rejected_rows) AS rows_removed,
       round(100.0 * sum(rejected_rows) / (SELECT count(*) FROM bronze.yellow_trips_raw), 2) AS pct_of_raw
FROM silver.dq_rejections
GROUP BY reject_reason
ORDER BY rows_removed DESC;
