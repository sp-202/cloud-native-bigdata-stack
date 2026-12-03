# 🐳 Custom Spark Docker Image (Spark 4.2.x LTS + Iceberg REST + Python 3.14)

This directory contains the optimized, parameterized build definition for the Spark runtime image targeting **Apache Spark 4.2.x LTS** (`4.2.1`) with **Apache Iceberg** (REST Catalog + `S3FileIO`), **Hadoop 3.5.0 S3A**, **Python 3.14**, and **PostgreSQL 17.x / MSSQL** JDBC drivers.

## ⚡ Image Optimizations & Stack
- **Apache Spark `4.2.1`** (`hadoop3`, Scala `2.13`) on **JRE (`eclipse-temurin:17-jre-noble`)** in the final runtime stage on Ubuntu 24.04 (`noble`).
- **Python `3.14`**: Installed directly from deadsnakes PPA without `software-properties-common`, with `numpy`, `pandas`, and `pyarrow`, and `PYSPARK_PYTHON` / `PYSPARK_DRIVER_PYTHON` wired to Python 3.14.
- **Apache Iceberg (`iceberg-spark-runtime-4.2_2.13` + `iceberg-aws-bundle`)**:
  - Downloads directly from Maven Central if the specified `ICEBERG_VERSION` is published there.
  - Because `iceberg-spark-runtime-4.2_2.13` is not yet published on Maven Central up to Iceberg `1.12.0`, the builder stage automatically falls back to building `:iceberg-spark:iceberg-spark-runtime-4.2_2.13:shadowJar` and `:iceberg-aws-bundle:shadowJar` from `apache/iceberg` (`ICEBERG_GIT_REF=main`), keeping only the shaded runtime JARs in the final JRE image.
  - Preconfigures `spark-defaults.conf` with `IcebergSparkSessionExtensions`, `spark.sql.catalog.iceberg.type rest`, `io-impl S3FileIO`, and `s3.path-style-access true`.
- **Spark 4.2.1 Compatible Connector JARs**:
  - `hadoop-aws:3.5.0` + AWS SDK v2 `bundle:2.35.4` + `url-connection-client:2.35.4` (matching Spark `4.2.1`'s bundled Hadoop `3.5.0`).
  - `postgresql:42.7.15` (compatible with PostgreSQL `17.12` and Java 17) and `mssql-jdbc:12.8.1.jre11`.
- **No Delta / No Unity Catalog / No Hive**: Delta Lake, Unity Catalog, `spark.sql.catalogImplementation hive`, and Hive/Derby/DataNucleus JARs are stripped out (preserving `hive-storage-api` for ORC support).

## 📦 Version Configuration (`versions.env`)

All default Spark and connector versions live in [`versions.env`](versions.env). Update that file (and bump `SPARK_IMAGE_VERSION`) to change the default Spark version built both locally and in GitHub Actions. Once Iceberg `1.13.0` is released on Maven Central, set `ICEBERG_VERSION=1.13.0` in `versions.env` so CI pulls from Maven Central directly.

## 🚀 Local Build (`build.sh`)

Run with defaults from `versions.env` (and optional overrides from `../../.env`):

```bash
./build.sh
```

Override Spark or dependency versions on the fly without editing files:

```bash
# Dry-run to inspect resolved versions, tags, and Docker command
./build.sh --dry-run --no-push

# Build Spark 4.2.1 locally without pushing
./build.sh --no-push --tag-aliases

# Or switch presets (4.2, 4.1, 4.0, 3.5)
./build.sh --preset 4.1 --image-version v1 --no-push
```

Run `./build.sh --help` for all options and version precedence rules.

## 🤖 GitHub Actions Workflows

Two workflows live in `.github/workflows/`:

1. **`build-spark.yml`** (`Build and Publish Spark Image`):
   - **Push**: Runs on changes to `docker/spark/**` on `main` or `beta-2.0`, or when pushing git tags matching `spark-*` or `v*`.
   - **Manual Dispatch (`workflow_dispatch`)**: Trigger directly from GitHub Actions UI with custom inputs for `preset` (`4.2` / `4.1` / `4.0` / `3.5`), `spark_version`, `iceberg_version`, `iceberg_spark_version`, `hadoop_aws_version`, `aws_sdk_v2_version`, `scala_version`, `java_version`, `python_version`, `image_version`, `platforms`, `push`, and `tag_latest`.
   - Builds `linux/amd64`, runs container smoke tests (`spark-submit`, Python `3.14`, Iceberg table `CREATE/INSERT/COUNT`, bundled JARs, and confirms Delta/UC/Hive removal), and publishes versioned tags (`spark-<ver>-iceberg-<iceberg>-<img_ver>`, SHA tag, `spark-<ver>`, `spark-<major.minor>`).
2. **`spark-pr-check.yml`** (`Validate & Test Spark Image (PR)`):
   - Runs on pull requests touching `docker/spark/**` or `.github/workflows/**`.
   - Runs `shellcheck`, `hadolint`, `build.sh --dry-run`, and a local Docker build + Iceberg table smoke test without pushing.

### Required GitHub Repository Secrets (for Docker Hub push)
Set these in **Settings → Secrets and variables → Actions**:
- `DOCKERHUB_USERNAME`
- `DOCKERHUB_TOKEN`

## ⚙️ Runtime Iceberg REST Configuration

`spark-defaults.conf` pre-registers the `iceberg` REST catalog with `S3FileIO` and path-style access enabled. At runtime (via Kubernetes ConfigMap or `spark-submit --conf`), provide your REST catalog URI and S3/MinIO credentials:

```properties
spark.sql.catalog.iceberg.uri          http://iceberg-rest.default.svc.cluster.local:8181
spark.sql.defaultCatalog               iceberg
spark.sql.catalog.iceberg.s3.endpoint  http://minio.default.svc.cluster.local:9000
```
