"""
Pull logs from Loki via its HTTP query API and write them out as Parquet.

Loki's on-disk chunk files (/data/loki/chunks/...) are a proprietary binary
format (boltdb-shipper index + compressed chunk blocks) -- Spark has no
reader for them. The supported way to extract rows is Loki's query API,
which decodes chunks server-side and returns JSON.

Paste this directly into an interactive cell connected to Spark Connect.
Assumes a `spark` SparkSession is already in scope. Edit the CONFIG
block below, then run top to bottom.

IMPORTANT: the notebook kernel itself often has no network route to
cluster-internal DNS names like "loki-stack" (that's client-side Python,
not Spark). So the actual HTTP fetch runs inside a mapInPandas function,
which executes on Spark executor pods that DO have cluster network access.

Memory notes (this replaced an earlier version that OOMed):
  - the time range is split into small buckets, each fetched by a
    separate executor task in parallel, instead of one task doing
    everything serially
  - each task yields small pandas DataFrame chunks as pages arrive from
    Loki, instead of buffering the full result set in memory before
    yielding once

Output is written as one Parquet partition per calendar day
(OUTPUT_PATH/day=YYYY-MM-DD/...), even though fetching internally still
happens in small hourly buckets to keep each task's memory bounded.
"""

import json
import urllib.parse
import urllib.request
import pandas as pd
from datetime import datetime, timedelta, timezone
from pyspark.sql.types import (
    StructType,
    StructField,
    StringType,
    LongType,
    MapType,
)

# ----------------------------- CONFIG -----------------------------
LOKI_URL = "http://loki-stack:3100"
LOKI_QUERY = '{job=~".+"}'
START = "2026-08-01T00:00:00Z"   # ISO8601 UTC -- full August
END = "2026-08-31T23:59:59Z"     # ISO8601 UTC -- full August
OUTPUT_PATH = "s3a://monitoring-backup/loki-parquet/"

BUCKET_MINUTES = 60     # size of each parallel fetch task's time window (fetch-side, keeps memory bounded)
LOKI_PAGE_LIMIT = 1000  # entries per Loki API page (kept small to bound memory)
YIELD_EVERY = 2000      # rows buffered before yielding a pandas chunk to Spark
# --------------------------------------------------------------------


def to_ns(iso_ts: str) -> int:
    dt = datetime.fromisoformat(iso_ts.replace("Z", "+00:00"))
    return int(dt.astimezone(timezone.utc).timestamp() * 1_000_000_000)


def make_buckets(start: str, end: str, minutes: int):
    start_dt = datetime.fromisoformat(start.replace("Z", "+00:00"))
    end_dt = datetime.fromisoformat(end.replace("Z", "+00:00"))
    step = timedelta(minutes=minutes)

    buckets = []
    cur = start_dt
    while cur < end_dt:
        nxt = min(cur + step, end_dt)
        buckets.append((cur.isoformat(), nxt.isoformat()))
        cur = nxt
    return buckets


def fetch_bucket(bucket_start: str, bucket_end: str):
    """Fetch one time bucket from Loki, yielding pandas chunks as pages arrive."""
    start_ns = to_ns(bucket_start)
    cur_end = to_ns(bucket_end)

    labels_col, ts_col, line_col = [], [], []

    while True:
        params = {
            "query": LOKI_QUERY,
            "start": str(start_ns),
            "end": str(cur_end),
            "limit": str(LOKI_PAGE_LIMIT),
            "direction": "backward",
        }
        url = f"{LOKI_URL.rstrip('/')}/loki/api/v1/query_range?{urllib.parse.urlencode(params)}"
        with urllib.request.urlopen(url, timeout=30) as resp:
            payload = json.load(resp)

        streams = payload.get("data", {}).get("result", [])
        if not streams:
            break

        page_count = 0
        oldest_ts = None
        for stream in streams:
            labels = {k: str(v) for k, v in stream.get("stream", {}).items()}
            for ts_str, line in stream.get("values", []):
                ts_ns = int(ts_str)
                labels_col.append(labels)
                ts_col.append(ts_ns)
                line_col.append(line)
                page_count += 1
                if oldest_ts is None or ts_ns < oldest_ts:
                    oldest_ts = ts_ns

                if len(ts_col) >= YIELD_EVERY:
                    yield pd.DataFrame(
                        {"labels": labels_col, "timestamp_ns": ts_col, "line": line_col}
                    )
                    labels_col, ts_col, line_col = [], [], []

        if page_count < LOKI_PAGE_LIMIT or oldest_ts is None:
            break

        cur_end = oldest_ts - 1
        if cur_end <= start_ns:
            break

    if ts_col:
        yield pd.DataFrame(
            {"labels": labels_col, "timestamp_ns": ts_col, "line": line_col}
        )


def fetch_partition(iterator):
    """Runs on the executor: mapInPandas passes an iterator of pandas
    DataFrame batches (not row dicts) -- fetch Loki entries for each
    (start, end) bucket row, yielding small pandas chunks so memory
    stays bounded regardless of volume."""
    for batch in iterator:
        for bucket_start, bucket_end in zip(batch["bucket_start"], batch["bucket_end"]):
            yield from fetch_bucket(bucket_start, bucket_end)


schema = StructType(
    [
        StructField("labels", MapType(StringType(), StringType()), True),
        StructField("timestamp_ns", LongType(), False),
        StructField("line", StringType(), True),
    ]
)

buckets = make_buckets(START, END, BUCKET_MINUTES)
seed = spark.createDataFrame(buckets, "bucket_start string, bucket_end string")
seed = seed.repartition(len(buckets))

df = seed.mapInPandas(fetch_partition, schema=schema)
df = df.withColumn("timestamp", (df.timestamp_ns / 1_000_000_000).cast("timestamp"))
df = df.withColumn("day", df.timestamp.cast("date"))

df.write.mode("overwrite").partitionBy("day").parquet(OUTPUT_PATH)

print(f"Wrote log rows for {len(buckets)} fetch buckets, partitioned by day, to {OUTPUT_PATH}")
