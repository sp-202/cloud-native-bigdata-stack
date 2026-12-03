#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

VERSIONS_FILE="${SCRIPT_DIR}/versions.env"
DOTENV_FILE="${SCRIPT_DIR}/../../.env"
DOCKERFILE_PATH="${SCRIPT_DIR}/Dockerfile"

# =============================================================================
# Built-in fallback defaults (overridden by versions.env -> .env -> env -> CLI)
# =============================================================================
DEFAULT_SPARK_VERSION="4.2.1"
DEFAULT_HADOOP_VERSION="3"
DEFAULT_SCALA_VERSION="2.13"
DEFAULT_JAVA_VERSION="17"
DEFAULT_UBUNTU_CODENAME="noble"
DEFAULT_PYTHON_VERSION="3.14"
DEFAULT_ICEBERG_VERSION="1.13.0-dev"
DEFAULT_ICEBERG_SPARK_VERSION="4.2"
DEFAULT_ICEBERG_GIT_REF="main"
DEFAULT_HADOOP_AWS_VERSION="3.5.0"
DEFAULT_AWS_SDK_V2_VERSION="2.35.4"
DEFAULT_POSTGRES_VERSION="42.7.15"
DEFAULT_MSSQL_JDBC_VERSION="12.8.1.jre11"
DEFAULT_DOCKER_REGISTRY="docker.io"
DEFAULT_DOCKER_REPOSITORY="subhodeep2022/spark-bigdata"
DEFAULT_SPARK_IMAGE_VERSION="v1"

# Capture caller-provided environment overrides before reading files
CALLER_SPARK_VERSION="${SPARK_VERSION-}"
CALLER_HADOOP_VERSION="${HADOOP_VERSION-}"
CALLER_SCALA_VERSION="${SCALA_VERSION-}"
CALLER_JAVA_VERSION="${JAVA_VERSION-}"
CALLER_UBUNTU_CODENAME="${UBUNTU_CODENAME-}"
CALLER_PYTHON_VERSION="${PYTHON_VERSION-}"
CALLER_ICEBERG_VERSION="${ICEBERG_VERSION-}"
CALLER_ICEBERG_SPARK_VERSION="${ICEBERG_SPARK_VERSION-}"
CALLER_ICEBERG_GIT_REF="${ICEBERG_GIT_REF-}"
CALLER_HADOOP_AWS_VERSION="${HADOOP_AWS_VERSION-}"
CALLER_AWS_SDK_V2_VERSION="${AWS_SDK_V2_VERSION-}"
CALLER_POSTGRES_VERSION="${POSTGRES_VERSION-}"
CALLER_MSSQL_JDBC_VERSION="${MSSQL_JDBC_VERSION-}"
CALLER_DOCKER_REGISTRY="${DOCKER_REGISTRY-}"
CALLER_DOCKER_REPOSITORY="${DOCKER_REPOSITORY-}"
CALLER_SPARK_IMAGE_VERSION="${SPARK_IMAGE_VERSION-}"

SPARK_VERSION="$DEFAULT_SPARK_VERSION"
HADOOP_VERSION="$DEFAULT_HADOOP_VERSION"
SCALA_VERSION="$DEFAULT_SCALA_VERSION"
JAVA_VERSION="$DEFAULT_JAVA_VERSION"
UBUNTU_CODENAME="$DEFAULT_UBUNTU_CODENAME"
PYTHON_VERSION="$DEFAULT_PYTHON_VERSION"
ICEBERG_VERSION="$DEFAULT_ICEBERG_VERSION"
ICEBERG_SPARK_VERSION="$DEFAULT_ICEBERG_SPARK_VERSION"
ICEBERG_GIT_REF="$DEFAULT_ICEBERG_GIT_REF"
HADOOP_AWS_VERSION="$DEFAULT_HADOOP_AWS_VERSION"
AWS_SDK_V2_VERSION="$DEFAULT_AWS_SDK_V2_VERSION"
POSTGRES_VERSION="$DEFAULT_POSTGRES_VERSION"
MSSQL_JDBC_VERSION="$DEFAULT_MSSQL_JDBC_VERSION"
DOCKER_REGISTRY="$DEFAULT_DOCKER_REGISTRY"
DOCKER_REPOSITORY="$DEFAULT_DOCKER_REPOSITORY"
SPARK_IMAGE_VERSION="$DEFAULT_SPARK_IMAGE_VERSION"

PLATFORMS="linux/amd64"
DO_PUSH="true"
IGNORE_DOTENV="false"
TAG_LATEST="false"
TAG_ALIASES="false"
NO_CACHE="false"
DRY_RUN="false"

usage() {
    cat <<'EOF'
Usage: ./build.sh [OPTIONS]

Build and optionally push the optimized Apache Spark Docker image (Iceberg REST + S3A + JDBC, no Delta/UC/Hive).

Version Precedence (lowest -> highest):
  1. Built-in defaults
  2. docker/spark/versions.env
  3. ../../.env (skip with --ignore-dotenv)
  4. Caller environment variables (e.g. SPARK_VERSION=4.1.4 ./build.sh)
  5. CLI flags below

Options:
  --preset <3.5|4.0|4.1|4.2>    Apply tested Spark + Iceberg version bundle
  --spark-version <ver>         Spark version (e.g. 4.1.4, 4.0.1, 3.5.3)
  --hadoop-version <ver>        Spark Hadoop distribution suffix (default: 3)
  --scala-version <ver>         Scala binary version (2.13 or 2.12)
  --java-version <ver>          Eclipse Temurin JRE version (e.g. 17, 21)
  --ubuntu-codename <name>      Ubuntu base codename (e.g. noble, jammy)
  --python-version <ver>        Python version (e.g. 3.14, 3.11)
  --iceberg-version <ver>       Apache Iceberg version (e.g. 1.12.0)
  --iceberg-spark-version <ver> Iceberg Spark runtime minor version (e.g. 4.1, 4.0, 3.5)
  --hadoop-aws-version <ver>    hadoop-aws JAR version (e.g. 3.4.2, 3.4.1, 3.3.4)
  --aws-sdk-version <ver>       AWS SDK v2 bundle version (e.g. 2.29.52, 2.24.6, 2.20.160)
  --postgres-version <ver>      PostgreSQL JDBC version (e.g. 42.7.15)
  --mssql-version <ver>         MSSQL JDBC version (e.g. 12.8.1.jre11)
  --image-version <tag>         Image release suffix (e.g. v1, v2)
  --repo <owner/name>           Docker repository (default: subhodeep2022/spark-bigdata)
  --registry <host>             Docker registry (default: docker.io)
  --platform <platforms>        Target platform(s) (default: linux/amd64)
  --push                        Push image(s) to registry (default)
  --no-push                     Build locally without pushing (loads into Docker)
  --tag-aliases                 Also tag :spark-<ver> and :spark-<major.minor>
  --tag-latest                  Also tag :latest (use only for stable releases)
  --ignore-dotenv               Ignore ../../.env and use versions.env + CLI only
  --no-cache                    Disable Docker layer cache
  --dry-run                     Print resolved versions, tags, and build command only
  -h, --help                    Show this help message

Examples:
  ./build.sh
  ./build.sh --no-push --tag-aliases
  ./build.sh --preset 4.0 --image-version v1 --no-push
  ./build.sh --spark-version 4.1.4 --iceberg-version 1.12.0 --image-version v1 --platform linux/amd64,linux/arm64 --push
EOF
}

trim() {
    local val="$1"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    printf '%s' "$val"
}

strip_quotes() {
    local val="$1"
    if [[ "$val" =~ ^\".*\"$ ]] || [[ "$val" =~ ^\'.*\'$ ]]; then
        val="${val:1:${#val}-2}"
    fi
    printf '%s' "$val"
}

load_build_vars_from_file() {
    local file_path="$1"
    local line key val
    [ -f "$file_path" ] || return 0

    while IFS= read -r line || [ -n "$line" ]; do
        line="$(trim "$line")"
        [ -z "$line" ] && continue
        [[ "$line" == \#* ]] && continue
        [[ "$line" == export\ * ]] && line="$(trim "${line#export }")"
        [[ "$line" != *=* ]] && continue

        key="$(trim "${line%%=*}")"
        val="$(trim "${line#*=}")"
        val="$(strip_quotes "$val")"

        case "$key" in
            SPARK_VERSION) SPARK_VERSION="$val" ;;
            HADOOP_VERSION) HADOOP_VERSION="$val" ;;
            SCALA_VERSION) SCALA_VERSION="$val" ;;
            JAVA_VERSION) JAVA_VERSION="$val" ;;
            UBUNTU_CODENAME) UBUNTU_CODENAME="$val" ;;
            PYTHON_VERSION) PYTHON_VERSION="$val" ;;
            ICEBERG_VERSION) ICEBERG_VERSION="$val" ;;
            ICEBERG_SPARK_VERSION) ICEBERG_SPARK_VERSION="$val" ;;
            ICEBERG_GIT_REF) ICEBERG_GIT_REF="$val" ;;
            HADOOP_AWS_VERSION) HADOOP_AWS_VERSION="$val" ;;
            AWS_SDK_V2_VERSION) AWS_SDK_V2_VERSION="$val" ;;
            POSTGRES_VERSION) POSTGRES_VERSION="$val" ;;
            MSSQL_JDBC_VERSION) MSSQL_JDBC_VERSION="$val" ;;
            DOCKER_REGISTRY) DOCKER_REGISTRY="$val" ;;
            DOCKER_REPOSITORY) DOCKER_REPOSITORY="$val" ;;
            SPARK_IMAGE_VERSION) SPARK_IMAGE_VERSION="$val" ;;
        esac
    done < "$file_path"
}

apply_preset() {
    local preset="$1"
    case "$preset" in
        3.5)
            SPARK_VERSION="3.5.3"
            HADOOP_VERSION="3"
            SCALA_VERSION="2.13"
            JAVA_VERSION="17"
            UBUNTU_CODENAME="jammy"
            PYTHON_VERSION="3.11"
            ICEBERG_VERSION="1.12.0"
            ICEBERG_SPARK_VERSION="3.5"
            HADOOP_AWS_VERSION="3.3.4"
            AWS_SDK_V2_VERSION="2.20.160"
            ;;
        4.0)
            SPARK_VERSION="4.0.1"
            HADOOP_VERSION="3"
            SCALA_VERSION="2.13"
            JAVA_VERSION="17"
            UBUNTU_CODENAME="noble"
            PYTHON_VERSION="3.11"
            ICEBERG_VERSION="1.12.0"
            ICEBERG_SPARK_VERSION="4.0"
            HADOOP_AWS_VERSION="3.4.1"
            AWS_SDK_V2_VERSION="2.24.6"
            ;;
        4.1)
            SPARK_VERSION="4.1.4"
            HADOOP_VERSION="3"
            SCALA_VERSION="2.13"
            JAVA_VERSION="17"
            UBUNTU_CODENAME="noble"
            PYTHON_VERSION="3.14"
            ICEBERG_VERSION="1.12.0"
            ICEBERG_SPARK_VERSION="4.1"
            HADOOP_AWS_VERSION="3.4.2"
            AWS_SDK_V2_VERSION="2.29.52"
            ;;
        4.2)
            SPARK_VERSION="4.2.1"
            HADOOP_VERSION="3"
            SCALA_VERSION="2.13"
            JAVA_VERSION="17"
            UBUNTU_CODENAME="noble"
            PYTHON_VERSION="3.14"
            ICEBERG_VERSION="1.13.0-dev"
            ICEBERG_SPARK_VERSION="4.2"
            ICEBERG_GIT_REF="main"
            HADOOP_AWS_VERSION="3.5.0"
            AWS_SDK_V2_VERSION="2.35.4"
            ;;
        *)
            echo "❌ Unknown preset '$preset'. Supported presets: 3.5, 4.0, 4.1, 4.2" >&2
            exit 1
            ;;
    esac
}

for arg in "$@"; do
    case "$arg" in
        --ignore-dotenv) IGNORE_DOTENV="true" ;;
        -h|--help) usage; exit 0 ;;
    esac
done

# 1. Load versions.env
if [ -f "$VERSIONS_FILE" ]; then
    echo "📦 Loading version manifest from $VERSIONS_FILE"
    load_build_vars_from_file "$VERSIONS_FILE"
fi

# 2. Load ../../.env unless skipped
if [ "$IGNORE_DOTENV" != "true" ] && [ -f "$DOTENV_FILE" ]; then
    echo "📦 Loading local overrides from $DOTENV_FILE (use --ignore-dotenv to skip)"
    load_build_vars_from_file "$DOTENV_FILE"
fi

# 3. Restore explicit caller environment overrides
[ -n "$CALLER_SPARK_VERSION" ] && SPARK_VERSION="$CALLER_SPARK_VERSION"
[ -n "$CALLER_HADOOP_VERSION" ] && HADOOP_VERSION="$CALLER_HADOOP_VERSION"
[ -n "$CALLER_SCALA_VERSION" ] && SCALA_VERSION="$CALLER_SCALA_VERSION"
[ -n "$CALLER_JAVA_VERSION" ] && JAVA_VERSION="$CALLER_JAVA_VERSION"
[ -n "$CALLER_UBUNTU_CODENAME" ] && UBUNTU_CODENAME="$CALLER_UBUNTU_CODENAME"
[ -n "$CALLER_PYTHON_VERSION" ] && PYTHON_VERSION="$CALLER_PYTHON_VERSION"
[ -n "$CALLER_ICEBERG_VERSION" ] && ICEBERG_VERSION="$CALLER_ICEBERG_VERSION"
[ -n "$CALLER_ICEBERG_SPARK_VERSION" ] && ICEBERG_SPARK_VERSION="$CALLER_ICEBERG_SPARK_VERSION"
[ -n "$CALLER_ICEBERG_GIT_REF" ] && ICEBERG_GIT_REF="$CALLER_ICEBERG_GIT_REF"
[ -n "$CALLER_HADOOP_AWS_VERSION" ] && HADOOP_AWS_VERSION="$CALLER_HADOOP_AWS_VERSION"
[ -n "$CALLER_AWS_SDK_V2_VERSION" ] && AWS_SDK_V2_VERSION="$CALLER_AWS_SDK_V2_VERSION"
[ -n "$CALLER_POSTGRES_VERSION" ] && POSTGRES_VERSION="$CALLER_POSTGRES_VERSION"
[ -n "$CALLER_MSSQL_JDBC_VERSION" ] && MSSQL_JDBC_VERSION="$CALLER_MSSQL_JDBC_VERSION"
[ -n "$CALLER_DOCKER_REGISTRY" ] && DOCKER_REGISTRY="$CALLER_DOCKER_REGISTRY"
[ -n "$CALLER_DOCKER_REPOSITORY" ] && DOCKER_REPOSITORY="$CALLER_DOCKER_REPOSITORY"
[ -n "$CALLER_SPARK_IMAGE_VERSION" ] && SPARK_IMAGE_VERSION="$CALLER_SPARK_IMAGE_VERSION"

require_arg() {
    if [ $# -lt 2 ] || [ -z "$2" ]; then
        echo "❌ Option '$1' requires a value." >&2
        exit 1
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
        --preset)
            require_arg "$@"
            apply_preset "$2"
            shift 2
            ;;
        --spark-version)
            require_arg "$@"
            SPARK_VERSION="$2"
            shift 2
            ;;
        --hadoop-version)
            require_arg "$@"
            HADOOP_VERSION="$2"
            shift 2
            ;;
        --scala-version)
            require_arg "$@"
            SCALA_VERSION="$2"
            shift 2
            ;;
        --java-version)
            require_arg "$@"
            JAVA_VERSION="$2"
            shift 2
            ;;
        --ubuntu-codename)
            require_arg "$@"
            UBUNTU_CODENAME="$2"
            shift 2
            ;;
        --python-version)
            require_arg "$@"
            PYTHON_VERSION="$2"
            shift 2
            ;;
        --iceberg-version)
            require_arg "$@"
            ICEBERG_VERSION="$2"
            shift 2
            ;;
        --iceberg-spark-version)
            require_arg "$@"
            ICEBERG_SPARK_VERSION="$2"
            shift 2
            ;;
        --hadoop-aws-version)
            require_arg "$@"
            HADOOP_AWS_VERSION="$2"
            shift 2
            ;;
        --aws-sdk-version)
            require_arg "$@"
            AWS_SDK_V2_VERSION="$2"
            shift 2
            ;;
        --postgres-version)
            require_arg "$@"
            POSTGRES_VERSION="$2"
            shift 2
            ;;
        --mssql-version)
            require_arg "$@"
            MSSQL_JDBC_VERSION="$2"
            shift 2
            ;;
        --image-version)
            require_arg "$@"
            SPARK_IMAGE_VERSION="$2"
            shift 2
            ;;
        --repo)
            require_arg "$@"
            DOCKER_REPOSITORY="$2"
            shift 2
            ;;
        --registry)
            require_arg "$@"
            DOCKER_REGISTRY="$2"
            shift 2
            ;;
        --platform)
            require_arg "$@"
            PLATFORMS="$2"
            shift 2
            ;;
        --push)
            DO_PUSH="true"
            shift
            ;;
        --no-push)
            DO_PUSH="false"
            shift
            ;;
        --tag-aliases)
            TAG_ALIASES="true"
            shift
            ;;
        --tag-latest)
            TAG_LATEST="true"
            shift
            ;;
        --ignore-dotenv)
            IGNORE_DOTENV="true"
            shift
            ;;
        --no-cache)
            NO_CACHE="true"
            shift
            ;;
        --dry-run)
            DRY_RUN="true"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "❌ Unknown option: $1" >&2
            usage
            exit 1
            ;;
    esac
done

SPARK_MAJOR="${SPARK_VERSION%%.*}"
SPARK_MAJOR_MINOR="${SPARK_VERSION%.*}"

if [ "$SPARK_MAJOR_MINOR" != "$ICEBERG_SPARK_VERSION" ]; then
    echo "⚠️  Warning: Spark ${SPARK_VERSION} (${SPARK_MAJOR_MINOR}) requires matching iceberg-spark-runtime-${SPARK_MAJOR_MINOR}_${SCALA_VERSION}; current ICEBERG_SPARK_VERSION=${ICEBERG_SPARK_VERSION} may cause IncompatibleClassChangeError." >&2
fi

if [ "$SPARK_MAJOR" = "4" ] && [ "$SCALA_VERSION" = "2.12" ]; then
    echo "⚠️  Warning: Apache Spark 4.x only ships Scala 2.13 artifacts." >&2
fi

if [ -n "$DOCKER_REGISTRY" ] && [ "$DOCKER_REGISTRY" != "docker.io" ]; then
    IMAGE_BASE="${DOCKER_REGISTRY}/${DOCKER_REPOSITORY}"
else
    IMAGE_BASE="${DOCKER_REPOSITORY}"
fi

PRIMARY_TAG="${IMAGE_BASE}:spark-${SPARK_VERSION}-iceberg-${ICEBERG_VERSION}-${SPARK_IMAGE_VERSION}"

TAGS=("$PRIMARY_TAG")
if [ "$TAG_ALIASES" = "true" ]; then
    TAGS+=("${IMAGE_BASE}:spark-${SPARK_VERSION}")
    TAGS+=("${IMAGE_BASE}:spark-${SPARK_MAJOR_MINOR}")
fi
if [ "$TAG_LATEST" = "true" ]; then
    TAGS+=("${IMAGE_BASE}:latest")
fi

VCS_REF="unknown"
if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    VCS_REF="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
fi
BUILD_DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

echo "=============================================="
echo "Spark Image Build Configuration"
echo "  Spark:           ${SPARK_VERSION} (Hadoop ${HADOOP_VERSION}, Scala ${SCALA_VERSION})"
echo "  Java / Ubuntu:   ${JAVA_VERSION} (JRE) / ${UBUNTU_CODENAME}"
echo "  Python:          ${PYTHON_VERSION}"
echo "  Apache Iceberg:  ${ICEBERG_VERSION} (spark-runtime-${ICEBERG_SPARK_VERSION}_${SCALA_VERSION} + REST + aws-bundle)"
echo "  Hadoop AWS:      ${HADOOP_AWS_VERSION} (AWS SDK ${AWS_SDK_V2_VERSION})"
echo "  JDBC Drivers:    PostgreSQL ${POSTGRES_VERSION}, MSSQL ${MSSQL_JDBC_VERSION}"
echo "  Platform(s):     ${PLATFORMS}"
echo "  Push:            ${DO_PUSH}"
echo "  Primary Tag:     ${PRIMARY_TAG}"
if [ ${#TAGS[@]} -gt 1 ]; then
    echo "  Extra Tags:      ${TAGS[*]:1}"
fi
echo "=============================================="

BUILD_ARGS=(
    --build-arg "SPARK_VERSION=${SPARK_VERSION}"
    --build-arg "HADOOP_VERSION=${HADOOP_VERSION}"
    --build-arg "SCALA_VERSION=${SCALA_VERSION}"
    --build-arg "JAVA_VERSION=${JAVA_VERSION}"
    --build-arg "UBUNTU_CODENAME=${UBUNTU_CODENAME}"
    --build-arg "PYTHON_VERSION=${PYTHON_VERSION}"
    --build-arg "ICEBERG_VERSION=${ICEBERG_VERSION}"
    --build-arg "ICEBERG_SPARK_VERSION=${ICEBERG_SPARK_VERSION}"
    --build-arg "ICEBERG_GIT_REF=${ICEBERG_GIT_REF}"
    --build-arg "HADOOP_AWS_VERSION=${HADOOP_AWS_VERSION}"
    --build-arg "AWS_SDK_V2_VERSION=${AWS_SDK_V2_VERSION}"
    --build-arg "POSTGRES_VERSION=${POSTGRES_VERSION}"
    --build-arg "MSSQL_JDBC_VERSION=${MSSQL_JDBC_VERSION}"
    --build-arg "IMAGE_VERSION=${SPARK_IMAGE_VERSION}"
    --build-arg "VCS_REF=${VCS_REF}"
    --build-arg "BUILD_DATE=${BUILD_DATE}"
)

TAG_ARGS=()
for tag in "${TAGS[@]}"; do
    TAG_ARGS+=(-t "$tag")
done

CACHE_ARGS=()
if [ "$NO_CACHE" = "true" ]; then
    CACHE_ARGS+=(--no-cache)
fi

if [ "$DRY_RUN" = "true" ]; then
    echo "🧪 Dry run enabled. Command that would execute:"
    printf 'docker buildx build --platform %q ' "$PLATFORMS"
    printf '%q ' "${TAG_ARGS[@]}" "${BUILD_ARGS[@]}" ${CACHE_ARGS[@]+"${CACHE_ARGS[@]}"}
    if [ "$DO_PUSH" = "true" ]; then
        printf -- '--push '
    else
        printf -- '--load '
    fi
    printf -- '-f %q %q\n' "$DOCKERFILE_PATH" "$SCRIPT_DIR"
    exit 0
fi

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    echo "❌ Error: Docker is not running or not installed. Please start Docker and try again." >&2
    exit 1
fi

if docker buildx version >/dev/null 2>&1; then
    OUTPUT_ARGS=()
    if [ "$DO_PUSH" = "true" ]; then
        OUTPUT_ARGS+=(--push)
    else
        if [[ "$PLATFORMS" == *,* ]]; then
            echo "❌ Error: Multi-platform builds (${PLATFORMS}) cannot use --no-push (--load only supports a single platform)." >&2
            exit 1
        fi
        OUTPUT_ARGS+=(--load)
    fi

    echo "🔨 Building with docker buildx..."
    docker buildx build \
        --platform "$PLATFORMS" \
        "${TAG_ARGS[@]}" \
        "${BUILD_ARGS[@]}" \
        ${CACHE_ARGS[@]+"${CACHE_ARGS[@]}"} \
        ${OUTPUT_ARGS[@]+"${OUTPUT_ARGS[@]}"} \
        -f "$DOCKERFILE_PATH" \
        "$SCRIPT_DIR"
else
    if [[ "$PLATFORMS" == *,* ]]; then
        echo "❌ Error: docker buildx is required for multi-platform builds (${PLATFORMS})." >&2
        exit 1
    fi

    echo "🔨 Building with docker build..."
    docker build \
        --platform "$PLATFORMS" \
        "${TAG_ARGS[@]}" \
        "${BUILD_ARGS[@]}" \
        ${CACHE_ARGS[@]+"${CACHE_ARGS[@]}"} \
        -f "$DOCKERFILE_PATH" \
        "$SCRIPT_DIR"

    if [ "$DO_PUSH" = "true" ]; then
        for tag in "${TAGS[@]}"; do
            echo "📤 Pushing ${tag}..."
            docker push "$tag"
        done
    fi
fi

echo "✅ Build Complete: ${PRIMARY_TAG}"
echo "   To deploy with this image, set in .env:"
echo "   SPARK_IMAGE=${PRIMARY_TAG}"
