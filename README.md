# NYC Taxi Trips → PostgreSQL Star Schema

[![CI](https://github.com/arige2/nyc-taxi-star-schema/actions/workflows/ci.yml/badge.svg)](https://github.com/arige2/nyc-taxi-star-schema/actions/workflows/ci.yml)

An end-to-end batch data pipeline that loads **10.5 million NYC yellow taxi trips** (January–March 2026, public NYC TLC data) into PostgreSQL running in Docker, cleans them with SQL, models them as a **star schema with SCD Type 2 history**, answers 8 business questions with advanced SQL, and serves a **Metabase dashboard**. Everything rebuilds with one command: `make all`.

![Metabase dashboard](docs/images/metabase_dashboard.png)

## The problem

The TLC publishes every taxi trip as monthly Parquet files. The raw data is large (3–4M rows a month) and messy: trips dated outside their month, end times before start times, zero-mile trips, negative fares, duplicates. Analysts need a **clean, trusted, query-friendly model** to answer questions like *"Where and when is demand highest?"* or *"How do tips differ by borough?"*, and they need history to stay correct when reference data (like zone names) changes.

## Architecture

```mermaid
flowchart LR
    A["TLC yellow taxi Parquet<br/>Jan–Mar 2026"] -->|"Python + Postgres COPY"| B
    Z["Taxi zone lookup CSV"] -->|"COPY"| B
    subgraph PG["PostgreSQL 17 in Docker"]
        B[("bronze<br/>raw, as delivered")] -->|"SQL cleaning rules"| C[("silver<br/>clean trips + DQ receipts")]
        C -->|"SQL dimensional model<br/>+ SCD Type 2"| D[("gold<br/>star schema")]
    end
    D --> M["Metabase dashboard"]
    D --> R["docs/results.md<br/>8 business answers"]
```

| Layer | Tables | What happens |
|---|---|---|
| **Bronze** | `yellow_trips_raw`, `taxi_zone_lookup` | Files loaded as-is via `COPY`, plus `_source_file` / `_loaded_at` audit columns. Idempotent per file. |
| **Silver** | `yellow_trips`, `dq_rejections` | Bad rows removed by explicit rules; every removal counted per rule and file. Money stored as `NUMERIC`. |
| **Gold** | `fact_trips` + 4 dimensions, `zone_change_log` | Star schema with surrogate keys, enforced foreign keys, and SCD Type 2 on zones. |

## Star schema (gold)

```mermaid
flowchart TB
    D["dim_date<br/>date_key · full_date · month · day_name · is_weekend"]
    V["dim_vendor<br/>vendor_id · vendor_name"]
    F{{"fact_trips<br/>one row per trip<br/>distance · duration · fare · tip · total"}}
    Z["dim_zone (SCD2)<br/>zone_key · location_id · borough · zone<br/>valid_from · valid_to · is_current"]
    P["dim_payment_type<br/>payment_type_id · payment_type_name"]
    D ---|pickup_date_key| F
    V ---|vendor_id| F
    F ---|"pickup_zone_key<br/>dropoff_zone_key"| Z
    F ---|payment_type_id| P
```

- **`fact_trips`**: grain = one row per clean trip (**10,491,023 rows**). Measures: distance, duration, fare, tip, tolls, surcharges, total.
- **`dim_date`**: one row per day (year, quarter, month, weekday, weekend flag).
- **`dim_zone`**: 265 NYC taxi zones, surrogate `zone_key`, **SCD Type 2** (`valid_from`, `valid_to`, `is_current`).
- **`dim_payment_type`**, **`dim_vendor`**: codes from the official TLC data dictionary; unexpected codes get an "Unlisted" row instead of breaking the load.

## SCD Type 2 on zones

TLC zones rarely change, so the project **simulates** three changes effective **2026-02-01** (stored in `gold.zone_change_log`). Instead of overwriting, the current version is closed and a new one inserted, then facts on/after the change date are re-pointed to the new version, all in one transaction:

| location_id | zone | service_zone | valid_from | valid_to | is_current | pickup trips |
|---|---|---|---|---|---|---|
| 1 | Newark Airport | EWR | 1900-01-01 | 2026-02-01 | false | 116 |
| 1 | Newark Airport | Airports | 2026-02-01 | 9999-12-31 | true | 211 |
| 7 | Astoria | Boro Zone | 1900-01-01 | 2026-02-01 | false | 9,369 |
| 7 | Astoria | Yellow Zone | 2026-02-01 | 9999-12-31 | true | 16,314 |
| 239 | Upper West Side South | Yellow Zone | 1900-01-01 | 2026-02-01 | false | 92,408 |
| 239 | Upper West Side South / Lincoln Square | Yellow Zone | 2026-02-01 | 9999-12-31 | true | 179,252 |

January trips keep the zone as it was in January; February–March trips use the new version. Reports that want today's names join to the `is_current` row.

## Data quality (silver)

Each raw row is tagged with the **first** rule it breaks; clean rows go to `silver.yellow_trips`, counts go to `silver.dq_rejections`:

pickup outside the file's month · non-positive duration · duration over 6 h · non-positive distance · distance over 200 mi · negative fare/total · unknown zone · exact duplicate (`ROW_NUMBER()`)

**586,183 of 11,077,206 raw rows (5.3%) were removed**, mostly zero-distance trips (366,293), non-positive durations (134,800) and negative amounts (81,464); only 3 exact duplicates. Full table: **Q0** in [docs/results.md](docs/results.md). A test proves **silver + rejected = bronze**, so no row disappears unexplained.

## Business questions (advanced SQL)

Each question is one file in [`sql/analysis/`](sql/analysis); `make analysis` runs them all and writes **[docs/results.md](docs/results.md)**.

| # | Question | SQL technique | Finding |
|---|---|---|---|
| 1 | Month-over-month trips and revenue | CTE + `LAG()` | Feb −8.7% (shorter month), Mar +17.2% |
| 2 | Top 3 pickup hours, weekday vs weekend | `RANK() OVER (PARTITION BY …)` | 6 PM peaks both; weekends stay busy past midnight |
| 3 | Top 10 pickup zones and share of trips | `SUM() OVER ()`, running total | Top 10 zones = 33% of all trips; UES South #1 |
| 4 | Tip % by pickup borough (card trips) | CTE + aggregates | Manhattan 23% of fare, Queens 19% |
| 5 | Airports by month | joins to current SCD2 version | JFK avg $80 / 15 mi; LaGuardia avg $70 / 10 mi |
| 6 | Busiest days vs 7-day rolling average | window frame `ROWS BETWEEN 6 PRECEDING` | Busiest day Thu 2026-03-12: 150,090 trips |
| 7 | Top 3 destinations per borough | `ROW_NUMBER()` top-N per group | Queens riders most often go to Times Sq |
| 8 | Payment mix by month | `PARTITION BY` percent of total | Card 62–68%, new "Flex Fare" code 23–29% |

**Open question (flagged, not hidden):** card tips look very low for Brooklyn (2.2% of fare) and the Bronx (0.4%) versus Manhattan (23%). This may reflect app-dispatched trips recording tips elsewhere; it needs a check against vendor and rate code before drawing conclusions.

## Performance

| Step | Result |
|---|---|
| Bronze load: pandas `INSERT` → Postgres `COPY` | **17 min for 1 month → 41 s for 3 months** (~75× faster per row) |
| Gold star schema build (10.5M facts) | 1 min 15 s |
| Full rebuild with `make all` | **4 min 20 s** |
| CI (one month, pipeline + tests) | ~2.5 min |

## Tests and CI

`make test` runs **11 pytest tests**: a unit test for the loader's type-casting, plus data tests on the live database: bronze/silver/rejection reconciliation, cleaning rules hold, no duplicates, fact = silver row count, all 5 foreign keys exist, no gaps in `dim_date`, and SCD2 integrity (one current row per zone, no overlapping versions, every fact points to the version valid at pickup).

GitHub Actions ([`ci.yml`](.github/workflows/ci.yml)) builds the whole pipeline from scratch on a clean Ubuntu runner for one month and runs the tests on every push.

## How to run

**Prerequisites:** Docker Desktop, Python 3.10+, `make`.

```bash
git clone https://github.com/arige2/nyc-taxi-star-schema.git
cd nyc-taxi-star-schema
cp .env.example .env        # then set your own POSTGRES_PASSWORD (letters, digits, - and _)
make all                    # venv, Postgres, download, bronze, silver, gold, analysis
make test                   # 11 tests
make dashboard              # optional: Metabase at http://localhost:3000
make help                   # list all targets
```

- Postgres is on **localhost:5433** (avoids clashing with a local Postgres on 5432).
- In Metabase, connect with host **`postgres`**, port **5432** (the Docker-internal network).
- Load more months: `make all MONTHS="2026-01 2026-02 2026-03 2026-04"`.

## Project structure

```
├── .github/workflows/ci.yml    # CI: full pipeline + tests on one month
├── docker-compose.yml          # Postgres 17 (+ Metabase under the "dashboard" profile)
├── Makefile                    # one-command pipeline
├── requirements.txt
├── .env.example                # copy to .env (never committed)
├── src/
│   ├── load_bronze.py          # Parquet/CSV → bronze via COPY, batched + idempotent
│   └── run_analysis.py         # runs sql/analysis → docs/results.md
├── sql/
│   ├── silver/01_yellow_trips.sql
│   ├── gold/01_star_schema.sql
│   ├── gold/02_scd2_dim_zone.sql
│   └── analysis/00–08_*.sql
├── tests/test_pipeline.py
└── docs/
    ├── results.md
    └── images/metabase_dashboard.png
```

## What I learned

- Why bulk loads use `COPY`, and how to measure before optimizing.
- Designing idempotent, re-runnable steps (delete-by-file, rebuild-from-source, transactions).
- Dimensional modeling: grain, surrogate keys, foreign keys, and SCD Type 2 with as-of joins.
- Window functions (`LAG`, `RANK`, `ROW_NUMBER`, running totals, rolling frames) and CTEs.
- Data tests that reconcile layers, and CI that proves the project runs on a clean machine.

## Tech

Python 3.10 · PyArrow · psycopg 3 · PostgreSQL 17 · Docker Compose · SQL · pytest · GitHub Actions · Metabase · Make

## Data source

[NYC Taxi & Limousine Commission Trip Record Data](https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page): public data. Zone changes in `gold.zone_change_log` are simulated for the SCD2 demo. No credentials are stored in this repo.
