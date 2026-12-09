# NYC Taxi Trips → PostgreSQL Star Schema

An end-to-end batch data pipeline that loads **10.5 million NYC yellow taxi trips** (January–March 2026, public NYC TLC data) into PostgreSQL running in Docker, cleans them with SQL, and models them as a **star schema** for analytics, all rebuildable with one command: `make all`.

> **Status:** bronze, silver, gold and the one-command pipeline are done.
> In progress: SCD Type 2 zone history, business-question SQL (CTEs + window functions), tests, GitHub Actions CI.

## The problem

The TLC publishes every taxi trip as monthly Parquet files. The raw data is large (3–4M rows a month) and messy: trips dated outside their month, end times before start times, zero-mile trips, negative fares, duplicates. Analysts need a **clean, trusted, query-friendly model** to answer questions like *"Where and when is demand highest?"* or *"How do tips differ by borough and payment type?"*

## Architecture

```mermaid
flowchart LR
    A["TLC yellow taxi Parquet<br/>Jan–Mar 2026"] -->|"Python + Postgres COPY"| B
    Z["Taxi zone lookup CSV"] -->|"COPY"| B
    subgraph PG["PostgreSQL 17 in Docker"]
        B[("bronze<br/>raw, as delivered")] -->|"SQL cleaning rules"| C[("silver<br/>clean trips + DQ receipts")]
        C -->|"SQL dimensional model"| D[("gold<br/>star schema")]
    end
```

| Layer | Tables | What happens |
|---|---|---|
| **Bronze** | `yellow_trips_raw`, `taxi_zone_lookup` | Files loaded as-is, plus `_source_file` and `_loaded_at` audit columns |
| **Silver** | `yellow_trips`, `dq_rejections` | Bad rows removed by explicit rules; every removal counted per rule and file |
| **Gold** | `fact_trips` + 4 dimensions | Star schema with surrogate keys and enforced foreign keys |

## Star schema (gold)

- **`fact_trips`**: one row per clean trip (10,491,023 rows). Measures: distance, duration, fare, tip, tolls, surcharges, total.
- **`dim_date`**: one row per day (year, quarter, month, weekday, weekend flag).
- **`dim_zone`**: 265 NYC taxi zones with surrogate `zone_key` and SCD Type 2 columns (`valid_from`, `valid_to`, `is_current`). Facts join to the zone version valid on the pickup date.
- **`dim_payment_type`** and **`dim_vendor`**: codes from the official TLC data dictionary.

## Data quality rules (silver)

Each raw row is tagged with the first rule it breaks; clean rows go to `silver.yellow_trips`, and counts per rule go to `silver.dq_rejections`:

pickup outside the file's month · non-positive duration · duration over 6 hours · non-positive distance · distance over 200 miles · negative fare/total · unknown zone · exact duplicate (`ROW_NUMBER()`)

## Results so far

| Metric | Value |
|---|---|
| Clean trips in `fact_trips` | **10,491,023** |
| Bronze load: pandas `INSERT` → Postgres `COPY` | **17 min for 1 month → 41 s for 3 months** (~75× faster per row) |
| Gold star schema build | 1 min 15 s |
| Full rebuild with `make all` | **4 min 20 s** |

## How to run

**Prerequisites:** Docker Desktop, Python 3.10+, `make`.

```bash
git clone https://github.com/arige2/nyc-taxi-star-schema.git
cd nyc-taxi-star-schema
cp .env.example .env        # then set your own POSTGRES_PASSWORD
make all                    # venv, Postgres, download, bronze, silver, gold
make help                   # list all targets
```

Postgres is exposed on **localhost:5433** (5433 avoids clashing with a local Postgres on 5432).

## Project structure

```
├── docker-compose.yml          # Postgres 17 + healthcheck + volume
├── Makefile                    # one-command pipeline
├── requirements.txt
├── .env.example                # copy to .env (never committed)
├── src/load_bronze.py          # Parquet/CSV → bronze via COPY, batched + idempotent
└── sql/
    ├── silver/01_yellow_trips.sql
    └── gold/01_star_schema.sql
```

## Tech

Python 3.10 · PyArrow · psycopg 3 · PostgreSQL 17 · Docker Compose · SQL (CTEs, window functions) · Make

## Data source

[NYC Taxi & Limousine Commission Trip Record Data](https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page): public data. No credentials are stored in this repo.
