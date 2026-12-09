# One-command pipeline for the NYC taxi star schema.
#   make all      -> start Postgres, download data, load bronze, build silver and gold
#   make help     -> list targets

-include .env

MONTHS   := 2026-01 2026-02 2026-03
BASE_URL := https://d37ci6vzurychx.cloudfront.net
RAW      := data/raw
PY       := .venv/bin/python
PSQL     := docker compose exec -T postgres psql -U $(POSTGRES_USER) -d $(POSTGRES_DB) -v ON_ERROR_STOP=1 -P pager=off

TRIP_FILES := $(foreach m,$(MONTHS),$(RAW)/yellow_tripdata_$(m).parquet)
ZONE_FILE  := $(RAW)/taxi_zone_lookup.csv

.PHONY: all help setup up download bronze silver gold stop analysis test dashboard

all: setup up download bronze silver gold analysis

help:
	@echo "make all       run the whole pipeline end to end"
	@echo "make up        start Postgres (Docker) and wait until healthy"
	@echo "make download  fetch missing TLC files into data/raw"
	@echo "make bronze    load raw files into bronze (COPY)"
	@echo "make silver    build cleaned silver tables"
	@echo "make gold      build the star schema"
	@echo "make stop      stop Postgres (data is kept)"

setup: $(PY)

$(PY): requirements.txt
	python3 -m venv .venv
	.venv/bin/pip install -q -r requirements.txt
	touch $(PY)

up:
	docker compose up -d --wait

download: $(TRIP_FILES) $(ZONE_FILE)

$(RAW)/yellow_tripdata_%.parquet:
	mkdir -p $(RAW)
	curl -fL -o $@ $(BASE_URL)/trip-data/yellow_tripdata_$*.parquet || (rm -f $@; exit 1)

$(ZONE_FILE):
	mkdir -p $(RAW)
	curl -fL -o $@ $(BASE_URL)/misc/taxi_zone_lookup.csv || (rm -f $@; exit 1)

bronze:
	$(PY) src/load_bronze.py $(TRIP_FILES) $(ZONE_FILE)

silver:
	$(PSQL) < sql/silver/01_yellow_trips.sql

gold:
	$(PSQL) < sql/gold/01_star_schema.sql
	$(PSQL) < sql/gold/02_scd2_dim_zone.sql

stop:
	docker compose stop

analysis:
	$(PY) src/run_analysis.py

test:
	$(PY) -m pytest -v

dashboard:
	docker compose --profile dashboard up -d metabase
	@echo "Metabase is starting at http://localhost:3000 (first start takes 1-2 minutes)"
