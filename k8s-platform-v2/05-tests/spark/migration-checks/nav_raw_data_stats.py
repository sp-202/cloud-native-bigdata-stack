"""Read-only check: statistics of lakehouse.nav_raw_data.raw_data, to compare with the prod Delta
table nav_raw_data.raw_data (same queries run in StarRocks on nav_delta_catalog).
Timestamps are shown in UTC (StarRocks' session time zone) so both sides print the same instants.
Run: 03-apps/spark-jobs/run-batch.sh <this file> nav-raw-check"""
import os
from pyspark.sql import SparkSession

spark = SparkSession.builder.appName("nav-raw-data-check").getOrCreate()
spark.conf.set("spark.sql.session.timeZone", "UTC")
T = "lakehouse.nav_raw_data.raw_data"
MAX_ENTRY = int(os.getenv("MAX_ENTRY_NO", "1110325"))

spark.sql(f"""
  SELECT COUNT(*) n, MAX(entry_no) mx, SUM(quantity) q, SUM(remaining_quantity) rq,
         COUNT(DISTINCT item_no) items,
         SUM(CASE WHEN posting_date IS NULL THEN 1 ELSE 0 END) null_pd,
         SUM(CASE WHEN item_description IS NULL THEN 1 ELSE 0 END) null_desc,
         SUM(CASE WHEN department_name IS NULL THEN 1 ELSE 0 END) null_dept
  FROM {T} WHERE entry_no <= {MAX_ENTRY}""").show(truncate=False)
spark.sql(f"""
  SELECT entry_no, posting_date, document_date, expiration_date, entry_type_desc, quantity
  FROM {T} WHERE entry_no IN (1, 250000, 600000, 1000000, 1100000, 1110325) ORDER BY entry_no
  """).show(truncate=False)
spark.sql(f"""
  SELECT SUM(CASE WHEN HOUR(posting_date)<>0 OR MINUTE(posting_date)<>0 THEN 1 ELSE 0 END) pd_with_time,
         SUM(CASE WHEN HOUR(document_date)<>0 OR MINUTE(document_date)<>0 THEN 1 ELSE 0 END) dd_with_time,
         SUM(CASE WHEN HOUR(expiration_date)<>0 OR MINUTE(expiration_date)<>0 THEN 1 ELSE 0 END) ed_with_time
  FROM {T} WHERE entry_no <= {MAX_ENTRY}""").show(truncate=False)
spark.sql(f"SELECT * FROM {T}.partitions ORDER BY partition DESC LIMIT 3").show(truncate=False)
spark.sql(f"SELECT committed_at, operation, summary['added-records'] added, summary['total-files-size'] bytes, summary['job'] job FROM {T}.snapshots").show(truncate=False)
spark.stop()
