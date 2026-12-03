# syntax=docker/dockerfile:1

ARG JAVA_VERSION=17
ARG UBUNTU_CODENAME=noble

# =============================================================================
# Builder Stage: Download Spark, trim unused/Hive artifacts, and fetch/build JARs
# =============================================================================
FROM eclipse-temurin:${JAVA_VERSION}-jdk-${UBUNTU_CODENAME} AS builder

ARG SPARK_VERSION=4.2.1
ARG HADOOP_VERSION=3
ARG SCALA_VERSION=2.13
ARG ICEBERG_VERSION=1.13.0-dev
ARG ICEBERG_SPARK_VERSION=4.2
ARG ICEBERG_GIT_REF=main
ARG HADOOP_AWS_VERSION=3.5.0
ARG AWS_SDK_V2_VERSION=2.35.4
ARG POSTGRES_VERSION=42.7.15
ARG MSSQL_JDBC_VERSION=12.8.1.jre11

ENV SPARK_HOME=/opt/spark

# Install minimal build/download tools, fetch Spark, strip unused & Hive/Derby JARs
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl git; \
    rm -rf /var/lib/apt/lists/*; \
    if [ "${SCALA_VERSION}" = "2.13" ] && [ "${SPARK_VERSION%%.*}" = "3" ]; then \
        SPARK_DIR="spark-${SPARK_VERSION}-bin-hadoop${HADOOP_VERSION}-scala${SCALA_VERSION}"; \
    else \
        SPARK_DIR="spark-${SPARK_VERSION}-bin-hadoop${HADOOP_VERSION}"; \
    fi; \
    SPARK_TGZ="/tmp/${SPARK_DIR}.tgz"; \
    URL_PRIMARY="https://dlcdn.apache.org/spark/spark-${SPARK_VERSION}/${SPARK_DIR}.tgz"; \
    URL_ARCHIVE="https://archive.apache.org/dist/spark/spark-${SPARK_VERSION}/${SPARK_DIR}.tgz"; \
    (curl -fsSL --retry 3 --retry-delay 2 -o "${SPARK_TGZ}" "${URL_PRIMARY}" \
        || curl -fsSL --retry 3 --retry-delay 2 -o "${SPARK_TGZ}" "${URL_ARCHIVE}"); \
    tar -xzf "${SPARK_TGZ}" -C /opt; \
    mv "/opt/${SPARK_DIR}" "${SPARK_HOME}"; \
    rm -f "${SPARK_TGZ}"; \
    rm -rf \
        "${SPARK_HOME}/examples" \
        "${SPARK_HOME}/data" \
        "${SPARK_HOME}/tests" \
        "${SPARK_HOME}/licenses" \
        "${SPARK_HOME}/R" \
        "${SPARK_HOME}/kubernetes/tests"; \
    # Remove Hive integration, Derby, and DataNucleus JARs (keep hive-storage-api for ORC)
    find "${SPARK_HOME}/jars" -maxdepth 1 -type f \( \
        -name 'spark-hive_*.jar' \
        -o -name 'spark-hive-thriftserver_*.jar' \
        -o -name 'hive-beeline-*.jar' \
        -o -name 'hive-cli-*.jar' \
        -o -name 'hive-common-*.jar' \
        -o -name 'hive-exec-*.jar' \
        -o -name 'hive-jdbc-*.jar' \
        -o -name 'hive-llap-*.jar' \
        -o -name 'hive-metastore-*.jar' \
        -o -name 'hive-serde-*.jar' \
        -o -name 'hive-service-*.jar' \
        -o -name 'hive-shims-*.jar' \
        -o -name 'hive-vector-code-gen-*.jar' \
        -o -name 'datanucleus-*.jar' \
        -o -name 'derby-*.jar' \
        -o -name 'derbyclient-*.jar' \
        -o -name 'derbynet-*.jar' \
        -o -name 'derbytools-*.jar' \
    \) -delete

# Fetch Apache Iceberg (RESTCatalog + S3FileIO); fallback to building spark-runtime from apache/iceberg if not yet on Maven Central
WORKDIR /opt/spark/jars
RUN set -eux; \
    ICEBERG_RT_JAR="iceberg-spark-runtime-${ICEBERG_SPARK_VERSION}_${SCALA_VERSION}-${ICEBERG_VERSION}.jar"; \
    ICEBERG_AWS_JAR="iceberg-aws-bundle-${ICEBERG_VERSION}.jar"; \
    MAVEN_RT_URL="https://repo1.maven.org/maven2/org/apache/iceberg/iceberg-spark-runtime-${ICEBERG_SPARK_VERSION}_${SCALA_VERSION}/${ICEBERG_VERSION}/${ICEBERG_RT_JAR}"; \
    MAVEN_AWS_URL="https://repo1.maven.org/maven2/org/apache/iceberg/iceberg-aws-bundle/${ICEBERG_VERSION}/${ICEBERG_AWS_JAR}"; \
    if curl -fsSL --retry 2 -o "${ICEBERG_RT_JAR}" "${MAVEN_RT_URL}" \
        && curl -fsSL --retry 2 -o "${ICEBERG_AWS_JAR}" "${MAVEN_AWS_URL}"; then \
        echo "Downloaded Iceberg ${ICEBERG_VERSION} JARs from Maven Central"; \
    else \
        rm -f "${ICEBERG_RT_JAR}" "${ICEBERG_AWS_JAR}"; \
        echo "Iceberg ${ICEBERG_VERSION} for Spark ${ICEBERG_SPARK_VERSION} not on Maven Central; building from apache/iceberg (${ICEBERG_GIT_REF})..."; \
        git clone --depth 1 --branch "${ICEBERG_GIT_REF}" https://github.com/apache/iceberg.git /tmp/iceberg-src; \
        cd /tmp/iceberg-src; \
        ./gradlew \
            ":iceberg-spark:iceberg-spark-runtime-${ICEBERG_SPARK_VERSION}_${SCALA_VERSION}:shadowJar" \
            ":iceberg-aws-bundle:shadowJar" \
            "-DsparkVersions=${ICEBERG_SPARK_VERSION}" \
            "-DscalaVersion=${SCALA_VERSION}" \
            --no-daemon; \
        RT_BUILT="$(find "/tmp/iceberg-src/spark/v${ICEBERG_SPARK_VERSION}/spark-runtime/build/libs" -maxdepth 1 -type f -name "iceberg-spark-runtime-${ICEBERG_SPARK_VERSION}_${SCALA_VERSION}-*.jar" ! -name '*-sources.jar' ! -name '*-javadoc.jar' ! -name '*-tests.jar' | head -n 1)"; \
        AWS_BUILT="$(find "/tmp/iceberg-src/aws-bundle/build/libs" -maxdepth 1 -type f -name "iceberg-aws-bundle-*.jar" ! -name '*-sources.jar' ! -name '*-javadoc.jar' ! -name '*-tests.jar' | head -n 1)"; \
        test -s "${RT_BUILT}"; \
        test -s "${AWS_BUILT}"; \
        cp "${RT_BUILT}" "/opt/spark/jars/${ICEBERG_RT_JAR}"; \
        cp "${AWS_BUILT}" "/opt/spark/jars/${ICEBERG_AWS_JAR}"; \
        cd /opt/spark/jars; \
        rm -rf /tmp/iceberg-src /root/.gradle; \
    fi

# Download Hadoop S3A, AWS SDK v2, and JDBC connector JARs matching Spark 4.2.x (Hadoop 3.5.0)
RUN set -eux; \
    curl -fsSL --retry 3 --retry-delay 2 -O "https://repo1.maven.org/maven2/org/apache/hadoop/hadoop-aws/${HADOOP_AWS_VERSION}/hadoop-aws-${HADOOP_AWS_VERSION}.jar"; \
    curl -fsSL --retry 3 --retry-delay 2 -O "https://repo1.maven.org/maven2/software/amazon/awssdk/bundle/${AWS_SDK_V2_VERSION}/bundle-${AWS_SDK_V2_VERSION}.jar"; \
    curl -fsSL --retry 3 --retry-delay 2 -O "https://repo1.maven.org/maven2/software/amazon/awssdk/url-connection-client/${AWS_SDK_V2_VERSION}/url-connection-client-${AWS_SDK_V2_VERSION}.jar"; \
    (curl -fsSL --retry 3 --retry-delay 2 -O "https://repo1.maven.org/maven2/org/postgresql/postgresql/${POSTGRES_VERSION}/postgresql-${POSTGRES_VERSION}.jar" \
        || curl -fsSL --retry 3 --retry-delay 2 -O "https://jdbc.postgresql.org/download/postgresql-${POSTGRES_VERSION}.jar"); \
    curl -fsSL --retry 3 --retry-delay 2 -O "https://repo1.maven.org/maven2/com/microsoft/sqlserver/mssql-jdbc/${MSSQL_JDBC_VERSION}/mssql-jdbc-${MSSQL_JDBC_VERSION}.jar"

# =============================================================================
# Final Stage: Lean JRE Runtime with Python 3.14, Iceberg REST, and K8s Entrypoint
# =============================================================================
FROM eclipse-temurin:${JAVA_VERSION}-jre-${UBUNTU_CODENAME}

ARG SPARK_VERSION=4.2.1
ARG HADOOP_VERSION=3
ARG SCALA_VERSION=2.13
ARG ICEBERG_VERSION=1.13.0-dev
ARG ICEBERG_SPARK_VERSION=4.2
ARG HADOOP_AWS_VERSION=3.5.0
ARG AWS_SDK_V2_VERSION=2.35.4
ARG POSTGRES_VERSION=42.7.15
ARG MSSQL_JDBC_VERSION=12.8.1.jre11
ARG PYTHON_VERSION=3.14
ARG IMAGE_VERSION=dev
ARG VCS_REF=unknown
ARG BUILD_DATE=unknown

LABEL org.opencontainers.image.title="cloud-native-bigdata-spark" \
      org.opencontainers.image.description="Optimized Apache Spark JRE image with Apache Iceberg (REST Catalog + S3FileIO), Hadoop S3A, JDBC drivers, and Python" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      com.bigdata.spark.version="${SPARK_VERSION}" \
      com.bigdata.hadoop.version="${HADOOP_VERSION}" \
      com.bigdata.scala.version="${SCALA_VERSION}" \
      com.bigdata.iceberg.version="${ICEBERG_VERSION}" \
      com.bigdata.iceberg.spark_runtime="${ICEBERG_SPARK_VERSION}" \
      com.bigdata.hadoop_aws.version="${HADOOP_AWS_VERSION}" \
      com.bigdata.aws_sdk_v2.version="${AWS_SDK_V2_VERSION}" \
      com.bigdata.python.version="${PYTHON_VERSION}"

ENV SPARK_HOME=/opt/spark \
    SPARK_VERSION=${SPARK_VERSION} \
    SCALA_VERSION=${SCALA_VERSION} \
    ICEBERG_VERSION=${ICEBERG_VERSION} \
    ICEBERG_SPARK_VERSION=${ICEBERG_SPARK_VERSION} \
    HADOOP_AWS_VERSION=${HADOOP_AWS_VERSION} \
    AWS_SDK_V2_VERSION=${AWS_SDK_V2_VERSION} \
    POSTGRES_VERSION=${POSTGRES_VERSION} \
    MSSQL_JDBC_VERSION=${MSSQL_JDBC_VERSION} \
    PYTHON_VERSION=${PYTHON_VERSION} \
    PYSPARK_PYTHON=/usr/local/bin/python3 \
    PYSPARK_DRIVER_PYTHON=/usr/local/bin/python3 \
    PATH="/opt/spark/bin:/opt/spark/sbin:${PATH}"

# Install minimal runtime packages, Python via deadsnakes PPA (without software-properties-common), and PySpark deps
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        gnupg \
        procps \
        tini; \
    . /etc/os-release; \
    mkdir -p /etc/apt/keyrings; \
    curl -fsSL --retry 3 --retry-delay 2 \
        "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0xF23C5A6CF475977595C89F51BA6932366A755776" \
        | gpg --dearmor -o /etc/apt/keyrings/deadsnakes.gpg; \
    printf 'deb [signed-by=/etc/apt/keyrings/deadsnakes.gpg] https://ppa.launchpadcontent.net/deadsnakes/ppa/ubuntu %s main\n' "${VERSION_CODENAME}" \
        > /etc/apt/sources.list.d/deadsnakes.list; \
    apt-get update; \
    EXTRA_PY_PKGS=""; \
    for pkg in "python${PYTHON_VERSION}-venv" "python${PYTHON_VERSION}-distutils"; do \
        if apt-cache show "$pkg" >/dev/null 2>&1; then \
            EXTRA_PY_PKGS="${EXTRA_PY_PKGS} ${pkg}"; \
        fi; \
    done; \
    apt-get install -y --no-install-recommends \
        "python${PYTHON_VERSION}" \
        ${EXTRA_PY_PKGS}; \
    curl -fsSL --retry 3 --retry-delay 2 https://bootstrap.pypa.io/get-pip.py \
        | "python${PYTHON_VERSION}" - --break-system-packages; \
    "python${PYTHON_VERSION}" -m pip install --no-cache-dir --break-system-packages --upgrade pip numpy pandas pyarrow; \
    ln -sf "/usr/bin/python${PYTHON_VERSION}" /usr/local/bin/python3; \
    ln -sf "/usr/bin/python${PYTHON_VERSION}" /usr/local/bin/python; \
    ln -sf "/usr/bin/python${PYTHON_VERSION}" "/usr/local/bin/python${PYTHON_VERSION}"; \
    apt-get purge -y --auto-remove gnupg; \
    rm -rf /var/lib/apt/lists/* /root/.cache

# Copy trimmed Spark + Iceberg/S3A/JDBC JARs from builder
COPY --from=builder /opt/spark /opt/spark

WORKDIR /opt/spark

# Register bundled PySpark/Py4J in Python site-packages, set K8s entrypoint, and write spark-defaults.conf
RUN set -eux; \
    SITE_DIR="$(/usr/local/bin/python3 -c 'import site; print(site.getsitepackages()[0])')"; \
    { \
        printf '%s\n' "${SPARK_HOME}/python"; \
        for z in "${SPARK_HOME}/python/lib/"*.zip; do \
            [ -e "$z" ] && printf '%s\n' "$z"; \
        done; \
    } > "${SITE_DIR}/spark.pth"; \
    cp "${SPARK_HOME}/kubernetes/dockerfiles/spark/entrypoint.sh" /opt/entrypoint.sh; \
    chmod +x /opt/entrypoint.sh; \
    printf '%s\n' \
        'spark.network.timeout 120' \
        'spark.files.fetchTimeout 60' \
        'spark.executor.heartbeatInterval 10' \
        'spark.hadoop.fs.s3a.connection.timeout 60' \
        'spark.hadoop.fs.s3a.connection.establish.timeout 30' \
        'spark.hadoop.fs.s3a.connection.acquisition.timeout 60' \
        'spark.hadoop.fs.s3a.threads.keepalivetime 60' \
        'spark.hadoop.fs.s3a.multipart.purge.age 86400' \
        'spark.sql.extensions org.apache.iceberg.spark.extensions.IcebergSparkSessionExtensions' \
        'spark.sql.catalog.iceberg org.apache.iceberg.spark.SparkCatalog' \
        'spark.sql.catalog.iceberg.type rest' \
        'spark.sql.catalog.iceberg.io-impl org.apache.iceberg.aws.s3.S3FileIO' \
        'spark.sql.catalog.iceberg.s3.path-style-access true' \
        > "${SPARK_HOME}/conf/spark-defaults.conf"

ENTRYPOINT ["/opt/entrypoint.sh"]
CMD ["bash"]
