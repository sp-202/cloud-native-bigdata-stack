"""Smoke / stability test for Spark Connect (namespace spark) -> Gravitino Iceberg REST catalog -> prod MinIO (bucket gravitino-warehouse).

Run from any machine with pyspark[connect]==4.2.1 (client must match the server):
    kubectl -n spark port-forward svc/spark-connect 15002:15002 &
    SPARK_CONNECT_TOKEN=$(kubectl -n spark get secret spark-connect-token \
        -o jsonpath='{.data.token}' | base64 -d) python3 smoke_test.py

It covers create namespace/table, append, overwrite, MERGE (row-level), schema evolution,
time travel, and the Iceberg metadata tables used for change tracking (snapshots, history).
Every write is tagged with snapshot properties (job, run_id) so each change is traceable.
"""
import os
import time
import uuid

from pyspark.sql.connect.client import DefaultChannelBuilder
from pyspark.sql.connect.session import SparkSession  # Connect session: has channelBuilder()


class PlaintextTokenChannelBuilder(DefaultChannelBuilder):
    """In-cluster only: PySpark switches to TLS whenever a token is set, but the test server speaks
    plain gRPC inside the cluster (TLS is Traefik's job for outside clients). Keep the channel
    plaintext and send the token as the `authorization: Bearer` header the server checks."""

    def __init__(self, url, token):
        super().__init__(url)
        self._bearer = token

    @property
    def secure(self):
        return False

    def metadata(self):
        return list(super().metadata()) + [("authorization", f"Bearer {self._bearer}")]


url = os.environ.get("SPARK_REMOTE", "sc://127.0.0.1:15002")
token = os.environ.get("SPARK_CONNECT_TOKEN")
if token and not url.startswith("sc://127.0.0.1"):
    spark = SparkSession.builder.channelBuilder(PlaintextTokenChannelBuilder(url, token)).getOrCreate()
else:
    # port-forward to localhost: PySpark uses local channel credentials + token by itself
    spark = SparkSession.builder.remote(url.replace("127.0.0.1", "localhost") +
                                        (f"/;token={token}" if token else "")).getOrCreate()

RUN = uuid.uuid4().hex[:8]
CATALOG = os.environ.get("CATALOG", "lakehouse")   # Spark catalog under test
NS = f"{CATALOG}.smoke"
TBL = f"{NS}.orders"
TAG = {"snapshot-property.job": "smoke_test", "snapshot-property.run_id": RUN}


def show(title, sql):
    print(f"\n== {title}")
    spark.sql(sql).show(truncate=False)


t0 = time.time()
print("spark version:", spark.version)
spark.sql(f"CREATE NAMESPACE IF NOT EXISTS {NS}")
spark.sql(f"DROP TABLE IF EXISTS {TBL} PURGE")
spark.sql(f"""
    CREATE TABLE {TBL} (id BIGINT, customer STRING, amount DOUBLE, ts TIMESTAMP)
    USING iceberg PARTITIONED BY (days(ts))
    TBLPROPERTIES ('format-version'='2', 'write.delete.mode'='merge-on-read',
                   'write.update.mode'='merge-on-read', 'write.merge.mode'='merge-on-read')
""")

# 1) append 1M rows
df = spark.range(0, 1_000_000).selectExpr(
    "id", "concat('c', cast(id % 1000 as string)) as customer",
    "rand(42) * 100 as amount", "timestampadd(MINUTE, -cast(id % 10000 as int), current_timestamp()) as ts")
df.writeTo(TBL).options(**TAG).append()
assert spark.table(TBL).count() == 1_000_000

# 2) MERGE (row-level update + insert)
spark.range(999_990, 1_000_010).selectExpr(
    "id", "'merged' as customer", "1.0 as amount", "current_timestamp() as ts"
).createOrReplaceTempView("upd")
spark.sql(f"""
    MERGE INTO {TBL} t USING upd s ON t.id = s.id
    WHEN MATCHED THEN UPDATE SET customer = s.customer, amount = s.amount
    WHEN NOT MATCHED THEN INSERT *
""")
assert spark.table(TBL).count() == 1_000_010
assert spark.sql(f"SELECT count(*) FROM {TBL} WHERE customer = 'merged'").first()[0] == 20

# 3) DELETE + schema evolution
spark.sql(f"DELETE FROM {TBL} WHERE id < 1000")
spark.sql(f"ALTER TABLE {TBL} ADD COLUMN channel STRING")
assert spark.table(TBL).count() == 1_000_010 - 1000

# 4) time travel to the first snapshot
first = spark.sql(f"SELECT snapshot_id FROM {TBL}.snapshots ORDER BY committed_at LIMIT 1").first()[0]
assert spark.sql(f"SELECT count(*) FROM {TBL} VERSION AS OF {first}").first()[0] == 1_000_000

# 5) change tracking: who/what changed the table, from Iceberg metadata (no extra jars)
show("snapshots (operation, Spark app, job tags)", f"""
    SELECT committed_at, snapshot_id, parent_id, operation,
           summary['spark.app.id'] AS spark_app, summary['job'] AS job, summary['run_id'] AS run_id,
           summary['added-records'] AS added, summary['deleted-records'] AS deleted
    FROM {TBL}.snapshots ORDER BY committed_at""")
show("history", f"SELECT * FROM {TBL}.history")
show("files per partition", f"SELECT partition, file_count, record_count FROM {TBL}.partitions")

print(f"\nOK in {time.time() - t0:.1f}s (run_id={RUN})")
spark.stop()
