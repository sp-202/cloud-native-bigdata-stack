# Lakehouse guide: how data is written and read (Spark 4.2.1 + Iceberg + Gravitino)

For anyone (people or Claude in another repo) who writes or reads platform tables. It covers what
the new stack is, how the old tables map to the new ones, how to write data, and how to query it from
Spark, StarRocks and Superset. The column lists of every table are in the appendix.

Status (2026-12-04): the old and new stacks run side by side. The Airflow jobs listed in section 3
have been migrated and checked against the old tables. Airflow still runs the old jobs; the new ones
run as batch jobs (section 5). Nothing in the old stack has been changed.

## 1. Old stack vs new stack

| | Old (still running) | New |
|---|---|---|
| Engine | Spark 4.0.1 (namespace `default`) | Spark 4.2.1 (namespaces `spark`: Connect + History; `spark-jobs`: Airflow jobs) |
| Table format | Delta Lake | Apache Iceberg (format v2, zstd Parquet) |
| Catalog | Hive Metastore (`thrift://hive-metastore.default.svc.cluster.local:9083`) | Apache Gravitino 1.3.1, Iceberg REST API (`http://gravitino.gravitino.svc.cluster.local:9001/iceberg/`) |
| Catalog name | Spark: `spark_catalog` (implicit, so tables are `<schema>.<table>`) | `lakehouse` in Spark, StarRocks and Gravitino |
| Table name in Spark | `nav_raw_data.raw_data` | `lakehouse.nav_raw_data.raw_data` |
| Table name in StarRocks / Superset | `delta_test.nav_raw_data.raw_data` (same tables also as `nav_delta_catalog.…`) | `lakehouse.nav_raw_data.raw_data` |
| Data files | MinIO, one path per table (bucket varies, see section 3) | MinIO bucket `gravitino-warehouse`, path `iceberg/<schema>/<table>` |
| S3 credentials | Static keys in the Spark config | None in Spark or StarRocks: Gravitino gives each job short-lived credentials per table |
| Change history | Delta log | Iceberg snapshots (time travel, per-commit job tags, section 6) |

The schema and table names did not change. Only the catalog prefix changed: `<schema>.<table>` (old
Spark), or `delta_test.<schema>.<table>` (old StarRocks), becomes `lakehouse.<schema>.<table>`
everywhere.

## 2. Where things are

| What | Where |
|---|---|
| Migrated job scripts | `/home/administrator/airflow-dags/scripts-airflow/` (same file names as the old `scripts/`) |
| Old job scripts (unchanged, still used by Airflow) | `/home/administrator/airflow-dags/scripts/` |
| Spark settings (catalog, executors, event logs) | ConfigMap `spark-defaults` (in `spark` and `spark-jobs`), files `k8s-platform-v2/03-apps/spark/spark-defaults.conf`, `spark/spark-connect.yaml` |
| Run a script as a batch job | `k8s-platform-v2/03-apps/spark-jobs/run-batch.sh` (+ `batch-job.yaml`) |
| Gravitino (catalog, users, roles) | `k8s-platform-v2/03-apps/gravitino/` (`setup-catalog.sh` = users and privileges) |
| StarRocks catalog `lakehouse` | `k8s-platform-v2/03-apps/starrocks-gravitino-catalog.sh` |
| Catalog metadata | prod Postgres, DBs `gravitino` (Gravitino) and `gravitino_iceberg` (Iceberg tables) |
| Table data | prod MinIO, bucket `gravitino-warehouse` |
| Spark UI / History Server / Gravitino UI | https://spark.172.30.1.145.sslip.io, https://spark-history.172.30.1.145.sslip.io, https://gravitino.172.30.1.145.sslip.io (admin IP + login) |
| Migration plan, rollout, rollback | `migration/README.md` |

## 3. Table mapping: old → new

All tables have the same columns, in the same order, as the old ones. The only type changes come
from Iceberg itself:
- Spark `smallint` columns are stored as `int`, because Iceberg has no smallint. Affected:
  `is_capital_repair`, `logistic_operation`, `trip_close`, `blocked`, `posted`,
  `idle_powerconsumption`.
- Booleans stay boolean; StarRocks displays them as `tinyint(1)`.

"Write mode" tells you how a job writes, and so what a reader can expect. "Key" is the MERGE key.
New table data is always under `s3://gravitino-warehouse/iceberg/<schema>/<table>`.

| New table (`lakehouse.` + …) | Old table: Spark name / StarRocks name | Old data location | Producer script | Write mode, key, watermark |
|---|---|---|---|---|
| `nav_raw_data.raw_data` | `nav_raw_data.raw_data` / `delta_test.nav_raw_data.raw_data` | `s3a://nav-data/bronze/raw_nav_data` | `ingest_nav_data_raw.py` | Incremental MERGE on `entry_no`; watermark `MAX(entry_no)`; partitioned by `months(posting_date)` |
| `nav_raw_data.manual_data` | `nav_raw_data.manual_data` / `delta_test.nav_raw_data.manual_data` | `s3a://nav-manual-data/bronze/manual-data` | `ingest_manual_entry.py` | Incremental MERGE on (`Entry_No`, `Date`); watermark `MAX(hex_timestamp)` (SQL Server rowversion) |
| `nav_raw_data.lab_report_data` | `nav_raw_data.lab_report_data` / `delta_test.nav_raw_data.lab_report_data` | `s3a://nav-data/bronze/lab_mis_data` | `ingest_lab_report_data.py` | Incremental MERGE on (`sl_no`, `parameter`); watermark `MAX(sl_no)` |
| `dri_db.dri_prod` | `dri_db.dri_prod` / `delta_test.dri_db.dri_prod` | `s3a://dri-data/bronze/dri_output` | `ingest_dri_data.py` | Full rebuild each run (from `lakehouse.nav_raw_data.raw_data`) |
| `dri_db.dri_sales_db` | `dri_db.dri_sales_db` / `delta_test.dri_db.dri_sales_db` | `s3a://dri-sales-data/bronze/dri_sales` | `dri_sales_data.py` | Full rebuild (from `lakehouse.dri_db.dri_prod` + SQL Server customers) |
| `nav_gold.dri_sales_customer_wise` | `nav_gold.dri_sales_customer_wise` / `delta_test.nav_gold.dri_sales_customer_wise` | `s3a://test-bucket/warehouse/nav_gold.db/dri_sales_customer_wise` | `dri_sales_customer_wise.py` | Incremental MERGE on `entry_no`; watermark `MAX(entry_no)` |
| `logistics.raw_data` | `logistics.raw_data` / `delta_test.logistics.raw_data` | `s3a://warehouse/managed/logistics.db/raw_data` | `logistics_data.py` | Incremental MERGE on `trip_no`; watermark `MAX(trip_closing_time)` |
| `logistics.active_trips` | `logistics.active_trips` / `delta_test.logistics.active_trips` | `s3a://warehouse/managed/logistics.db/active_trips` | `logistics_live_data.py` | Full rebuild each run |
| `logistics.vehicle_master` | `logistics.vehicle_master` / `delta_test.logistics.vehicle_master` | `s3a://warehouse/managed/logistics.db/vehicle_master` | `logistics_vehicle_data.py` | Full rebuild each run |
| `inventory_bronze.*` (10 tables) | `inventory_bronze.*` / `delta_test.inventory_bronze.*` | `s3a://warehouse/managed/inventory_bronze.db/<table>` | `inventory_price_stock_medallion.py` | Full rebuild each run |
| `inventory_gold.*` (16 tables) | `inventory_gold.*` / `delta_test.inventory_gold.*` | `s3a://warehouse/managed/inventory_gold.db/<table>` | `inventory_price_stock_medallion.py` | Full rebuild each run |
| `inventory_gold.stock_snapshot_daily` | same / `delta_test.inventory_gold.stock_snapshot_daily` | `s3a://warehouse/managed/inventory_gold.db/stock_snapshot_daily` | `inventory_price_stock_medallion.py` | Appended daily: partition `snapshot_date`, a rerun replaces only that day |

Inventory tables: bronze = `inbound_origin, issues_monthly, items, locations, purchase_receipts,
run_info, stock_item, stock_item_monthly, stock_open_entries, transfer_links`; gold =
`dept_item_consumption_monthly, dept_item_consumption_pattern, dept_item_purchase_profile,
dept_item_rate_summary, dept_item_vendor_compare, dept_item_vendor_monthly,
dept_item_vendor_rate_stats, item_dept_price_change, item_stock_position, price_index_monthly,
purchase_price_history, stock_open_lots, stock_snapshot_daily, stock_value_monthly,
vendor_item_price_summary, vendor_price_monthly`.

Job dependencies (same as the Airflow master DAG): `ingest_nav_data_raw` → `ingest_dri_data` →
(`ingest_manual_entry`, `dri_sales_customer_wise`) → `inventory_price_stock_medallion`.
`dri_sales_data` runs after `ingest_dri_data`. Logistics runs every 3 h and the lab report on its
own schedule.

### Behaviour changes in the migrated scripts

1. **`ingest_manual_entry.py`** now removes duplicates per (`Entry_No`, `Date`). The old script
   used `Entry_No` alone, which threw rows away; old has 95,240 rows, new has 99,030.
2. **`ingest_lab_report_data.py`** MERGE now matches on (`sl_no`, `parameter`), the same key it
   removes duplicates on. Iceberg refuses a MERGE where several source rows match one target row.
   The data is identical.

Every other script has the same logic as the old one, so the new tables match the old ones. Known
differences come from bugs that were already in the old jobs and were kept:
- `logistics.raw_data`: trips that get their closing approval after the watermark has passed are
  never loaded.
- The inventory department of an item can flip when two departments tie in `max_by`.
- `nav_raw_data.raw_data.remaining_quantity` is not refreshed for old entries.

### Not migrated yet (still only in the old catalog)

These exist only in `delta_test` / Hive. They are not written by the migrated scripts above, so read
them from the old catalog until their producer is migrated:
- Schemas: `dbt_models.*`, `purchase_bronze/silver/gold.*`, `anrml_purchase.*`,
  `dppr_raw_db/bronze/silver/gold.*`, `budget_defined.*`, `bronze_db.*`, `lab_raw_data.*`,
  `default_new.*`, `test.*`.
- Extra old tables in migrated schemas: `logistics.journey_tat_summary, raw_data_test,
  stuck_trip_alerts, trip_tat_timeseries, trucks_details, tyre_module, vehicle_journey_tat,
  vehicle_tat_summary`; `inventory_bronze.stock_item_location, stock_value_moves`;
  `inventory_gold.dept_item_vendor_quarterly` (the last three are left over from older inventory
  versions).

A producer (for example the dbt project behind `dbt_models.*`) that reads a migrated table should
switch its source from `<schema>.<table>` to `lakehouse.<schema>.<table>` when it moves.

## 4. How to write data (Spark)

The Spark config already sets everything up: `spark.sql.defaultCatalog lakehouse`, the Iceberg
extensions, the Gravitino REST catalog, and per-table S3 credentials. A job needs **no** Delta
settings, **no** `s3a://` paths and **no** S3 keys. Write only through the catalog:

```python
import os, datetime
from pyspark.sql import SparkSession, functions as F

CATALOG = os.getenv("ICEBERG_CATALOG", "lakehouse")
TABLE = f"{CATALOG}.my_schema.my_table"
run_id = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
spark = SparkSession.builder.appName(f"my-job-{run_id}").getOrCreate()

spark.sql(f"CREATE NAMESPACE IF NOT EXISTS {CATALOG}.my_schema")

# a) Full rebuild: one atomic commit, keeps history, swaps the schema if the columns changed
(df.writeTo(TABLE).using("iceberg")
   .tableProperty("format-version", "2")
   .tableProperty("write.parquet.compression-codec", "zstd")
   .option("snapshot-property.job", "my_job")        # tag the commit (shows in .snapshots)
   .option("snapshot-property.run_id", run_id)
   .createOrReplace())

# b) Incremental: create on the first run, then MERGE (the source must be unique on the key)
if not spark.catalog.tableExists(TABLE):
    df.writeTo(TABLE).using("iceberg").partitionedBy(F.months("posting_date")).create()
else:
    df.createOrReplaceTempView("updates")
    spark.sql(f"""MERGE INTO {TABLE} t USING updates s ON t.entry_no = s.entry_no
                  WHEN MATCHED THEN UPDATE SET * WHEN NOT MATCHED THEN INSERT *""")

# c) Replace only the partitions present in df (for example today's snapshot_date)
df.writeTo(TABLE).overwritePartitions()

# d) Append
df.writeTo(TABLE).append()
```

| Old (Delta) | New (Iceberg) |
|---|---|
| `.write.format("delta").mode("overwrite").option("path", ...).option("overwriteSchema","true").saveAsTable(t)` | `.writeTo(t).using("iceberg").createOrReplace()` |
| first-run `saveAsTable` + later `MERGE INTO` | `.writeTo(t).create()` + `MERGE INTO` (same SQL) |
| `.option("replaceWhere", "snapshot_date = ...")` | `.writeTo(t).overwritePartitions()` (table partitioned by that column) |
| `CREATE SCHEMA IF NOT EXISTS x` | `CREATE NAMESPACE IF NOT EXISTS lakehouse.x` |
| `spark.read.table("x.t")` / `spark.sql("... FROM x.t")` | `spark.table("lakehouse.x.t")` / `... FROM lakehouse.x.t` |
| Delta session configs in `SparkSession.builder` | remove them; spark-defaults has everything |

Rules:
- Never write to the old Delta tables or old S3 paths from the new stack, and never write anything
  to SQL Server (NAV is read-only, via JDBC with env `DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASS`
  from secret `mssql-db-credentials`).
- Secrets come only from Kubernetes Secrets (env); never print them or put them in code or ConfigMaps.
- `spark.sql.ansi.enabled` is `false` (the same as the old stack). The session time zone defaults to
  `UTC`; scripts that need WAT set `spark.sql.session.timeZone = Africa/Lagos` themselves, as before.
- A MERGE source must have at most one row per key. Remove duplicates with the same key the MERGE uses.
- Gravitino user `spark` (role `spark_rw`) may create schemas and tables and read and write them in
  catalog `lakehouse`. StarRocks is read-only.

## 5. How to run a job (until the Airflow DAGs are switched)

```bash
cd k8s-platform-v2/03-apps/spark-jobs
# small default: driver 1 core / 1g, 1 executor x 1 core, 2g + 512m
./run-batch.sh /home/administrator/airflow-dags/scripts-airflow/ingest_dri_data.py dri-data
# large (inventory): driver 2 cores / 4Gi, 2 executors x 2 cores / 6Gi (CPU requested 1 each)
EXEC_CORES=2 DRIVER_CORES=2 DRIVER_CPU_REQ=1 DRIVER_MEM=3g DRIVER_POD_MEM=4Gi \
  ./run-batch.sh /home/administrator/airflow-dags/scripts-airflow/inventory_price_stock_medallion.py inventory 2 2 5g 1g
```

The script runs as a Kubernetes Job in `spark-jobs` (the driver is the Job pod, executors are pods it
owns). The log streams to the terminal. On success the Job, its ConfigMap and its executors are
deleted; a failed Job is kept 1 h for its log. Every run appears in the History Server. Keep jobs
small: the node is shared with prod (namespace quota: requests 6 CPU / 22Gi).

## 6. How to read data

**Spark (batch job or Spark Connect)**
```python
spark.table("lakehouse.nav_raw_data.raw_data")
spark.sql("SELECT * FROM lakehouse.logistics.raw_data WHERE trip_closing_time >= '2026-12-01'")
```
Spark Connect (in-cluster): `sc://spark-connect.spark.svc.cluster.local:15002/;token=<secret spark/spark-connect-token>`.

**StarRocks / Superset (read-only)**
```sql
SELECT * FROM lakehouse.nav_raw_data.raw_data LIMIT 10;   -- new
SELECT * FROM delta_test.nav_raw_data.raw_data LIMIT 10;  -- old (same as nav_delta_catalog.…)
```
- In Superset, use the existing StarRocks database and fully qualified names
  (`lakehouse.<schema>.<table>`). The old catalog name `gravitino` no longer exists.
- To move a dashboard or dataset from old to new, replace `delta_test.` (or `nav_delta_catalog.`)
  with `lakehouse.`. Schema, table and column names stay the same.
- StarRocks caches Iceberg metadata. If a table was just dropped or re-created and shows old data,
  run `REFRESH EXTERNAL TABLE lakehouse.<schema>.<table>;`.

**History and time travel (Spark)**
```sql
SELECT committed_at, operation, summary['job'], summary['run_id'], summary['added-records']
FROM lakehouse.nav_raw_data.raw_data.snapshots ORDER BY committed_at DESC;
SELECT * FROM lakehouse.nav_raw_data.raw_data VERSION AS OF <snapshot_id>;
SELECT * FROM lakehouse.nav_raw_data.raw_data TIMESTAMP AS OF '2026-12-04 05:00:00';
```

**Comparing old vs new (StarRocks)**: both catalogs can be joined in one query, for example:
```sql
SELECT 'new', count(*) FROM lakehouse.dri_db.dri_prod
UNION ALL SELECT 'old', count(*) FROM delta_test.dri_db.dri_prod;
```

## Appendix: table columns (new tables, `lakehouse.<schema>.<table>`)

Column names and order are the same in the old `delta_test` tables. Types are Spark/Iceberg types.

### dri_db

- **dri_prod** (42): `process_center_code string`, `item_no string`, `entry_no int`, `posting_date timestamp`, `entry_type int`, `source_no string`, `document_no string`, `description string`, `location_code string`, `quantity decimal(38, 20)`, `remaining_quantity decimal(38, 20)`, `invoiced_quantity decimal(38, 20)`, `department string`, `document_date timestamp`, `external_doc_no string`, `document_type int`, `document_line_no int`, `dimension_set_id int`, `qty_per_uom decimal(38, 20)`, `uom_code string`, `purpose string`, `supplier_name string`, `gen_prod_posting_group string`, `vehicle_no string`, `project_approval_name string`, `is_capital_repair int`, `expiration_date timestamp`, `trip_no string`, `inventory_posting_group string`, `user_id string`, `item_type int`, `requisition_batch_name string`, `part_number string`, `biometric_id string`, `purchase_order_no string`, `uom string`, `item_description string`, `department_process_center string`, `department_name string`, `entry_type_desc string`, `quantity_mt decimal(38, 20)`, `product_name string`
- **dri_sales_db** (18): `item_no string`, `entry_no int`, `posting_date timestamp`, `source_no string`, `document_no string`, `location_code string`, `quantity decimal(19, 0)`, `document_date timestamp`, `external_doc_no string`, `dimension_set_id int`, `user_id string`, `uom string`, `item_description string`, `department_process_center string`, `department_name string`, `name string`, `search_name string`, `address string`

### inventory_bronze

- **inbound_origin** (8): `entry_no int`, `entry_type int`, `posting_date date`, `document_no string`, `vendor_no string`, `vendor_name string`, `_run_id string`, `_ingested_at timestamp`
- **issues_monthly** (10): `item_no string`, `department_code string`, `month_start date`, `movement_type string`, `qty_out double`, `value_out double`, `lines int`, `docs int`, `_run_id string`, `_ingested_at timestamp`
- **items** (9): `item_no string`, `item_name string`, `uom string`, `item_category_code string`, `item_category_desc string`, `inventory_posting_group string`, `item_blocked int`, `_run_id string`, `_ingested_at timestamp`
- **locations** (4): `location_code string`, `location_name string`, `_run_id string`, `_ingested_at timestamp`
- **purchase_receipts** (22): `entry_no int`, `posting_date date`, `item_no string`, `vendor_no string`, `vendor_name string`, `mrn_no string`, `po_no string`, `location_code string`, `department_code string`, `quantity double`, `invoiced_qty double`, `cost_amount_actual double`, `cost_amount_expected double`, `invoice_cost_actual double`, `charge_cost double`, `po_unit_cost double`, `purch_uom string`, `purch_qty_per_uom double`, `is_correction int`, `is_reversed int`, `_run_id string`, `_ingested_at timestamp`
- **run_info** (5): `run_id string`, `as_of string`, `ile_max bigint`, `ve_max bigint`, `captured_at timestamp`
- **stock_item** (24): `item_no string`, `qty_purchase double`, `qty_sale double`, `qty_positive_adj double`, `qty_negative_adj double`, `qty_transfer double`, `qty_consumption double`, `qty_output double`, `qty_other double`, `stock_qty double`, `stock_value double`, `open_receipt_qty double`, `value_age_0_90d double`, `value_age_91_180d double`, `value_age_181_365d double`, `value_age_1_2y double`, `value_age_over_2y double`, `oldest_open_receipt_date date`, `last_purchase_date date`, `last_inward_date date`, `last_issue_date date`, `last_outward_date date`, `_run_id string`, `_ingested_at timestamp`
- **stock_item_monthly** (8): `item_no string`, `month_start date`, `qty_change double`, `value_change double`, `purchase_value double`, `issue_value double`, `_run_id string`, `_ingested_at timestamp`
- **stock_open_entries** (12): `entry_no int`, `item_no string`, `posting_date date`, `entry_type int`, `document_no string`, `department_code string`, `quantity double`, `remaining_qty double`, `cost_amount_actual double`, `cost_amount_expected double`, `_run_id string`, `_ingested_at timestamp`
- **transfer_links** (4): `entry_no int`, `from_entry_no int`, `_run_id string`, `_ingested_at timestamp`

### inventory_gold

- **dept_item_consumption_monthly** (32): `item_no string`, `department string`, `month_start date`, `consumed_qty double`, `consumed_value double`, `store_issue_qty double`, `issue_return_qty double`, `production_consumption_qty double`, `writeoff_qty double`, `writeoff_value double`, `adjustment_out_qty double`, `issue_docs bigint`, `rolling_3m_avg_qty double`, `rolling_6m_avg_qty double`, `rolling_12m_avg_qty double`, `rolling_6m_avg_value double`, `prev_month_qty double`, `prior_6m_avg_qty double`, `vs_prior_6m_avg_pct double`, `consumption_flag string`, `consumed_unit_cost double`, `year int`, `year_month string`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `_refreshed_at timestamp`, `as_of_date date`
- **dept_item_consumption_pattern** (46): `item_no string`, `department string`, `qty_12m double`, `value_12m double`, `months_active_12m bigint`, `qty_6m double`, `qty_3m double`, `qty_prev_12m double`, `value_prev_12m double`, `qty_mtd double`, `qty_all_time double`, `value_all_time double`, `first_issue_month date`, `last_issue_month date`, `writeoff_value_12m double`, `avg_monthly_qty_12m double`, `avg_monthly_qty_6m double`, `avg_monthly_qty_3m double`, `avg_monthly_value_12m double`, `std_monthly_qty_12m double`, `cv_12m double`, `consumption_pattern string`, `trend_3m_vs_12m_pct double`, `consumption_trend string`, `qty_yoy_pct double`, `abc_class string`, `share_of_dept_value_12m_pct double`, `item_stock_qty double`, `item_stock_value double`, `item_avg_monthly_consumption_6m double`, `months_of_cover double`, `cover_status string`, `latest_purchase_price double`, `latest_purchase_date date`, `wavg_purchase_price_12m double`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `price_change_latest_vs_12m_pct double`, `price_impact_12m double`, `as_of_date date`, `_refreshed_at timestamp`
- **dept_item_purchase_profile** (28): `item_no string`, `department string`, `purchases_12m bigint`, `receipts_12m bigint`, `vendor_count_12m bigint`, `value_12m double`, `qty_12m double`, `last_purchase_date date`, `last_purchase_before_12m date`, `deviation_pct double`, `financial_impact double`, `data_check string`, `vendors string`, `min_rate_vendor string`, `max_rate_vendor string`, `bought_before boolean`, `purchase_profile string`, `is_repeat boolean`, `spread_bucket string`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `_refreshed_at timestamp`, `as_of_date date`
- **dept_item_rate_summary** (28): `item_no string`, `department string`, `vendors string`, `vendor_count bigint`, `total_qty double`, `purchase_count bigint`, `total_value double`, `financial_impact double`, `last_purchase_date date`, `min_rate_vendor string`, `max_rate_vendor string`, `item_min_rate double`, `item_max_rate double`, `item_avg_rate double`, `deviation_pct double`, `flag string`, `data_check string`, `min_rate_date date`, `max_rate_date date`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `_refreshed_at timestamp`, `as_of_date date`
- **dept_item_vendor_compare** (39): `item_no string`, `department string`, `vendor_no string`, `vendor_name string`, `vendors_in_dept bigint`, `qty_24m double`, `spend_24m double`, `qty_12m double`, `spend_12m double`, `last_purchase_date date`, `first_quarter_price double`, `latest_quarter_price double`, `first_quarter_start date`, `latest_quarter_start date`, `quarters_bought bigint`, `cheapest_current_price double`, `cheapest_vendor string`, `current_vendors_company bigint`, `cheapest_vendor_qty_share_pct double`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `is_current_vendor boolean`, `price_shift_pct double`, `gap_vs_cheapest_pct double`, `data_check string`, `big_supplier boolean`, `possible_saving_12m double`, `indicative_saving_12m double`, `price_trend string`, `action string`, `vendor_rank int`, `latest_quarter string`, `_refreshed_at timestamp`, `as_of_date date`
- **dept_item_vendor_monthly** (22): `item_no string`, `department string`, `vendor_no string`, `month_start date`, `month_label string`, `qty double`, `value double`, `receipts bigint`, `vendor_name string`, `item_vendor_count bigint`, `data_check string`, `flag string`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `rate double`, `_refreshed_at timestamp`, `as_of_date date`
- **dept_item_vendor_rate_stats** (30): `item_no string`, `department string`, `vendor_no string`, `vendor_name string`, `total_qty double`, `total_value double`, `purchase_count bigint`, `min_rate double`, `max_rate double`, `financial_impact double`, `last_purchase_date date`, `item_min_rate double`, `item_max_rate double`, `item_avg_rate double`, `item_purchase_count bigint`, `item_vendor_count bigint`, `deviation_pct double`, `flag string`, `data_check string`, `vendor_avg_rate double`, `vendor_vs_item_min_pct double`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `_refreshed_at timestamp`, `as_of_date date`
- **item_dept_price_change** (37): `item_no string`, `department string`, `qty_12m double`, `value_12m double`, `receipts_12m bigint`, `vendors_12m bigint`, `dept_last_purchase_date date`, `main_vendor_12m string`, `qty_prev_12m double`, `value_prev_12m double`, `base_price double`, `item_price_12m double`, `months_bought_24m bigint`, `last_purchase_date date`, `purchase_frequency string`, `item_price_change_pct double`, `item_price_bucket string`, `current_price double`, `current_vs_base_pct double`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `price_12m double`, `value_12m_at_base double`, `price_change_pct double`, `price_bucket string`, `data_check string`, `direction string`, `extra_cost_12m double`, `dept_spend_12m double`, `qty_change_pct double`, `_refreshed_at timestamp`, `as_of_date date`
- **item_stock_position** (43): `item_no string`, `qty_purchase double`, `qty_sale double`, `qty_positive_adj double`, `qty_negative_adj double`, `qty_transfer double`, `qty_consumption double`, `qty_output double`, `qty_other double`, `stock_qty double`, `stock_value double`, `open_receipt_qty double`, `value_age_0_90d double`, `value_age_91_180d double`, `value_age_181_365d double`, `value_age_1_2y double`, `value_age_over_2y double`, `oldest_open_receipt_date date`, `last_purchase_date date`, `last_inward_date date`, `last_issue_date date`, `last_outward_date date`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `department string`, `department_basis string`, `item_avg_monthly_consumption_6m double`, `avg_unit_cost double`, `days_since_last_issue int`, `days_since_last_outward int`, `days_since_last_inward int`, `stock_age_days int`, `idle_days int`, `movement_status string`, `months_of_cover_item double`, `cover_status string`, `_refreshed_at timestamp`, `as_of_date date`
- **price_index_monthly** (19): `item_no string`, `department string`, `month_start date`, `period string`, `qty double`, `value double`, `base_price double`, `purchase_frequency string`, `value_at_base double`, `data_check string`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `_refreshed_at timestamp`, `as_of_date date`
- **purchase_price_history** (60): `location_code string`, `item_no string`, `entry_no int`, `posting_date date`, `vendor_no string`, `vendor_name string`, `mrn_no string`, `po_no string`, `department_code string`, `quantity double`, `invoiced_qty double`, `cost_amount_actual double`, `cost_amount_expected double`, `invoice_cost_actual double`, `charge_cost double`, `po_unit_cost double`, `purch_uom string`, `purch_qty_per_uom double`, `is_correction boolean`, `is_reversed boolean`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `location_name string`, `warehouse_department string`, `location_group string`, `department string`, `vendor_label string`, `supply_channel string`, `is_return boolean`, `unit_price double`, `invoice_unit_price double`, `charge_pct_of_price double`, `receipt_status string`, `po_unit_price_base double`, `flag_placeholder_price boolean`, `flag_not_fully_invoiced boolean`, `price_valid boolean`, `year int`, `year_month string`, `prev_unit_price_item double`, `prev_vendor_item string`, `prev_date_item date`, `prev_unit_price_vendor double`, `prev_date_vendor date`, `first_unit_price_item double`, `latest_unit_price_item double`, `purchase_seq_item int`, `purchase_seq_vendor int`, `price_change_vs_prev_pct double`, `price_change_vs_vendor_prev_pct double`, `price_index_vs_first double`, `days_since_vendor_prev int`, `price_movement string`, `_refreshed_at timestamp`, `as_of_date date`
- **stock_open_lots** (35): `item_no string`, `origin_entry_no int`, `entry_no int`, `posting_date date`, `entry_type int`, `document_no string`, `department_code string`, `quantity double`, `remaining_qty double`, `cost_amount_actual double`, `cost_amount_expected double`, `origin_date date`, `origin_document_no string`, `vendor_no string`, `vendor_name string`, `po_no string`, `purchase_unit_price double`, `purchase_receipt_status string`, `entry_type_name string`, `origin_type string`, `unit_cost double`, `remaining_value double`, `lot_age_days int`, `lot_age_bucket string`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `department string`, `department_basis string`, `_refreshed_at timestamp`, `as_of_date date`
- **stock_snapshot_daily** (20): `snapshot_date date`, `item_no string`, `item_label string`, `item_category string`, `uom string`, `department string`, `stock_qty double`, `stock_value double`, `avg_unit_cost double`, `movement_status string`, `idle_days int`, `cover_status string`, `months_of_cover_item double`, `value_age_0_90d double`, `value_age_91_180d double`, `value_age_181_365d double`, `value_age_1_2y double`, `value_age_over_2y double`, `_run_id string`, `_refreshed_at timestamp`
- **stock_value_monthly** (10): `department string`, `item_category string`, `month_start date`, `value_change double`, `purchase_value double`, `issue_value double`, `closing_stock_value double`, `year_month string`, `_refreshed_at timestamp`, `as_of_date date`
- **vendor_item_price_summary** (49): `item_no string`, `vendor_no string`, `item_name string`, `item_label string`, `uom string`, `item_category string`, `vendor_name string`, `vendor_label string`, `first_purchase_date date`, `last_purchase_date date`, `receipts bigint`, `po_count bigint`, `total_qty double`, `total_value double`, `total_invoice_value double`, `min_unit_price double`, `max_unit_price double`, `first_unit_price double`, `last_unit_price double`, `last_invoice_unit_price double`, `last_supply_channel string`, `last_po_no string`, `last_department string`, `value_last_12m double`, `qty_last_12m double`, `value_prev_12m double`, `qty_prev_12m double`, `wavg_unit_price double`, `wavg_price_last_12m double`, `wavg_price_prev_12m double`, `price_yoy_pct double`, `price_change_pct double`, `price_change_abs double`, `years_span double`, `cagr_pct double`, `price_spread_pct double`, `price_trend string`, `current_price double`, `vendors_for_item bigint`, `best_recent_price_item double`, `vendors_compared bigint`, `cheapest_vendor string`, `extra_cost_vs_best_12m double`, `gap_vs_best_price_pct double`, `price_check string`, `vendor_price_rank int`, `is_cheapest_recent_vendor boolean`, `_refreshed_at timestamp`, `as_of_date date`
- **vendor_price_monthly** (49): `item_no string`, `vendor_no string`, `department string`, `r3_value double`, `r3_qty double`, `r12_value double`, `r12_qty double`, `vendor_name string`, `month_value double`, `month_qty double`, `receipts_month bigint`, `vendor_purchase_months bigint`, `vendors_ever bigint`, `vendor_price_month double`, `rolling_3m_price double`, `rolling_12m_price double`, `item_avg_3m_price double`, `vendor_3m_price_all_depts double`, `cheapest_3m_price double`, `cheapest_vendor_3m string`, `vendors_active_3m int`, `vendor_rank_3m int`, `gap_vs_cheapest_pct double`, `gap_vs_item_avg_pct double`, `extra_vs_cheapest_3m double`, `prev_buy_price double`, `rolling_12m_price_ly double`, `shift_vs_prev_buy_pct double`, `months_since_prev_buy int`, `yoy_pct double`, `r12_value_at_ly_price double`, `price_shift string`, `yoy_bucket string`, `data_check string`, `month_start date`, `year int`, `is_multi_vendor boolean`, `is_latest_month boolean`, `is_vendor_latest_buy boolean`, `item_name string`, `item_label string`, `uom string`, `item_category_code string`, `item_category string`, `inventory_posting_group string`, `item_blocked int`, `vendor_label string`, `_refreshed_at timestamp`, `as_of_date date`

### logistics

- **active_trips** (72): `trip_no string`, `vehicle_no string`, `driver_name string`, `driver_no string`, `route_id string`, `party_name string`, `city string`, `company string`, `trip_start_date timestamp`, `trip_start_time timestamp`, `trip_closing_time timestamp`, `return_date timestamp`, `posting_date timestamp`, `item_no string`, `item_description string`, `uom string`, `logistics_yard_in_time timestamp`, `loading_point_in_time timestamp`, `loading_point_out_time timestamp`, `unloading_point_in_time timestamp`, `unloading_point_out_time timestamp`, `current_location string`, `tat_kilometer decimal(38, 20)`, `ontime_nav int`, `ontime int`, `tat_breach_hrs double`, `tat_risk_status string`, `hrs_elapsed_so_far double`, `total_stoppage_time string`, `halt_start_date_time timestamp`, `last_halt_date_time string`, `kilometer_out decimal(38, 20)`, `kilometer_in decimal(38, 20)`, `diesel decimal(38, 20)`, `diesel_consumed decimal(38, 20)`, `disel_balance decimal(38, 20)`, `fuel_available_in_ltr decimal(38, 20)`, `diesel_issue_location string`, `gross_weight decimal(38, 20)`, `net_weight decimal(38, 20)`, `tare_weight decimal(38, 20)`, `trip_type int`, `type_of_movement int`, `logistic_operation int`, `trip_close int`, `trip_clossing_type int`, `status int`, `total_kms decimal(38, 19)`, `fuel_efficiency_km_l decimal(35, 2)`, `yard_to_loading_hrs double`, `loading_time_hrs double`, `transit_time_hrs double`, `unloading_time_hrs double`, `return_time_hrs double`, `total_trip_duration_hrs double`, `journey_time_hrs double`, `idle_time_hrs double`, `defined_tat_hrs decimal(38, 20)`, `defined_tat_ms bigint`, `defined_diesel_quantity decimal(38, 20)`, `defined_trip_allowance decimal(38, 20)`, `defined_management_fees decimal(38, 20)`, `defined_diesel_location string`, `tat_breach_reason int`, `way_bill_no string`, `heavy_equipment_code string`, `linked_trip_id string`, `linked_mrn_no string`, `linked_sales_shipment_no string`, `no_ string`, `holding_reason string`, `last_data_processed_timestamp string`
- **raw_data** (65): `trip_no string`, `vehicle_no string`, `driver_name string`, `driver_no string`, `route_id string`, `party_name string`, `city string`, `company string`, `trip_start_date timestamp`, `trip_start_time timestamp`, `trip_closing_time timestamp`, `return_date timestamp`, `posting_date timestamp`, `item_no string`, `item_description string`, `uom string`, `logistics_yard_in_time timestamp`, `loading_point_in_time timestamp`, `loading_point_out_time timestamp`, `unloading_point_in_time timestamp`, `unloading_point_out_time timestamp`, `tat_kilometer decimal(38, 20)`, `ontime int`, `total_stoppage_time string`, `halt_start_date_time timestamp`, `last_halt_date_time string`, `kilometer_out decimal(38, 20)`, `kilometer_in decimal(38, 20)`, `diesel decimal(38, 20)`, `diesel_consumed decimal(38, 20)`, `disel_balance decimal(38, 20)`, `fuel_available_in_ltr decimal(38, 20)`, `diesel_issue_location string`, `gross_weight decimal(38, 20)`, `net_weight decimal(38, 20)`, `tare_weight decimal(38, 20)`, `trip_type int`, `type_of_movement int`, `logistic_operation int`, `trip_close int`, `trip_clossing_type int`, `status int`, `total_kms decimal(38, 19)`, `fuel_efficiency_km_l decimal(35, 2)`, `yard_to_loading_hrs double`, `loading_time_hrs double`, `transit_time_hrs double`, `unloading_time_hrs double`, `return_time_hrs double`, `total_trip_duration_hrs double`, `journey_time_hrs double`, `idle_time_hrs double`, `defined_tat_hrs decimal(38, 20)`, `defined_diesel_quantity decimal(38, 20)`, `defined_trip_allowance decimal(38, 20)`, `defined_management_fees decimal(38, 20)`, `defined_diesel_location string`, `tat_breach_reason string`, `maintenance_time_hrs decimal(38, 20)`, `way_bill_no string`, `heavy_equipment_code string`, `linked_trip_id string`, `linked_mrn_no string`, `linked_sales_shipment_no string`, `no_ string`
- **vehicle_master** (22): `timestamp binary`, `vehicle_no string`, `actual_vehicle_no string`, `vehicle_model_no string`, `vehicle_identification_no string`, `make_code string`, `make_name string`, `body_type string`, `engine_type int`, `no_of_axcel int`, `gate_entry_status int`, `fa_code string`, `blocked int`, `blocked_by string`, `blocked_time timestamp`, `reason_of_availability string`, `truck_speed string`, `address string`, `last_nova_updated_details timestamp`, `last_trip_no string`, `last_trip_clossing timestamp`, `last_data_processed_timestamp string`

### nav_gold

- **dri_sales_customer_wise** (33): `entry_no int`, `posting_date timestamp`, `document_date timestamp`, `item_no string`, `item_description string`, `uom string`, `quantity decimal(38, 20)`, `invoiced_quantity decimal(38, 20)`, `document_no string`, `external_doc_no string`, `document_type int`, `document_line_no int`, `location_code string`, `vehicle_no string`, `trip_no string`, `user_id string`, `department_name string`, `department_process_center string`, `customer_no string`, `customer_name string`, `customer_search_name string`, `customer_city string`, `customer_address string`, `customer_country string`, `salesperson_code string`, `customer_posting_group string`, `product_type string`, `quantity_mt decimal(22, 3)`, `sale_date date`, `sale_year int`, `sale_month string`, `sale_month_start date`, `loaded_at timestamp`

### nav_raw_data

- **lab_report_data** (9): `timestamp binary`, `sl_no bigint`, `department string`, `description string`, `range string`, `parameter string`, `reading_date timestamp`, `value decimal(38, 20)`, `ingestion_timestamp timestamp`
- **manual_data** (13): `Entry_No int`, `Department int`, `Date timestamp`, `Particulars string`, `Process_Center string`, `UOM string`, `Mapping_Item_Code string`, `Value decimal(38, 20)`, `Posted int`, `Idle_PowerConsumption int`, `Remarks string`, `hex_timestamp string`, `department_name string`
- **raw_data** (40): `process_center_code string`, `item_no string`, `entry_no int`, `posting_date timestamp`, `entry_type int`, `source_no string`, `document_no string`, `description string`, `location_code string`, `quantity decimal(38, 20)`, `remaining_quantity decimal(38, 20)`, `invoiced_quantity decimal(38, 20)`, `department string`, `document_date timestamp`, `external_doc_no string`, `document_type int`, `document_line_no int`, `dimension_set_id int`, `qty_per_uom decimal(38, 20)`, `uom_code string`, `purpose string`, `supplier_name string`, `gen_prod_posting_group string`, `vehicle_no string`, `project_approval_name string`, `is_capital_repair int`, `expiration_date timestamp`, `trip_no string`, `inventory_posting_group string`, `user_id string`, `item_type int`, `requisition_batch_name string`, `part_number string`, `biometric_id string`, `purchase_order_no string`, `uom string`, `item_description string`, `department_process_center string`, `department_name string`, `entry_type_desc string`
