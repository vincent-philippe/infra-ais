#!/bin/bash
# borg-pg-restore-test.bash - Mount a single Borg-archived RBD image export and
# spin up a throwaway postgres:16-alpine container on top of it, to verify a
# given backup is actually restorable and query it.
# Prerequisites: `apt install borgbackup`, docker, run as root (loop/mount).
#
# By default everything (container, mount, loop device, tmp files) is torn
# down automatically on exit. Pass -k to keep it up for manual inspection —
# the script then prints the cleanup commands to run yourself afterwards.

usage() {
    echo "Usage: $0 -r <borg_repo> -a <archive_name> [-u <pg_role>] [-d <pg_db>] [-q <sql>] [-n <rows>] [-p <host_port>] [-k]"
    echo "  -r <borg_repo>    : Path of the borg repository."
    echo "  -a <archive_name> : Name of the archive to mount (see: borg list <repo>)."
    echo "  -u <pg_role>      : Postgres role to connect as (default: gameapp)."
    echo "  -d <pg_db>        : Postgres database to connect to (default: gameapp)."
    echo "  -q <sql>          : Run this SQL instead of the default per-table preview."
    echo "  -n <rows>         : Rows to preview per table (default: 5)."
    echo "  -p <host_port>    : Host port to expose postgres on (default: 55432)."
    echo "  -k                : Keep the container/mount up instead of cleaning up on exit."
    exit 1
}

PG_ROLE="gameapp"
PG_DB="gameapp"
SQL=""
PREVIEW_ROWS=5
HOST_PORT="55432"
KEEP=0

while getopts "r:a:u:d:q:n:p:k" opt; do
    case $opt in
        r) BORG_REPO="$OPTARG" ;;
        a) ARCHIVE="$OPTARG" ;;
        u) PG_ROLE="$OPTARG" ;;
        d) PG_DB="$OPTARG" ;;
        q) SQL="$OPTARG" ;;
        n) PREVIEW_ROWS="$OPTARG" ;;
        p) HOST_PORT="$OPTARG" ;;
        k) KEEP=1 ;;
        *) usage ;;
    esac
done

if [ -z "${BORG_REPO}" ] || [ -z "${ARCHIVE}" ]; then
    usage
fi

CONTAINER="borg-pg-restore-test-$$"
WORKDIR="$(mktemp -d)"
LOOPDEV=""
MOUNTED=0

cleanup() {
    if [ "${KEEP}" -eq 1 ]; then
        echo ""
        echo "Kept alive for inspection (psql -h localhost -p ${HOST_PORT} -U ${PG_ROLE} -d ${PG_DB}):"
        echo "  docker rm -f ${CONTAINER}"
        [ "${MOUNTED}" -eq 1 ] && echo "  umount ${WORKDIR}/mnt"
        [ -n "${LOOPDEV}" ] && echo "  losetup -d ${LOOPDEV}"
        echo "  rm -rf ${WORKDIR}"
        return
    fi
    docker rm -f "${CONTAINER}" >/dev/null 2>&1
    [ "${MOUNTED}" -eq 1 ] && umount "${WORKDIR}/mnt" 2>/dev/null
    [ -n "${LOOPDEV}" ] && losetup -d "${LOOPDEV}" 2>/dev/null
    rm -rf "${WORKDIR}"
}
trap cleanup EXIT

echo "Extracting ${BORG_REPO}::${ARCHIVE}"
borg extract --stdout "${BORG_REPO}::${ARCHIVE}" > "${WORKDIR}/image.img"
if [ $? -ne 0 ]; then
    echo "Error: borg extract failed"
    exit 1
fi

LOOPDEV=$(losetup -fP --show -r "${WORKDIR}/image.img")
if [ -z "${LOOPDEV}" ]; then
    echo "Error: losetup failed"
    exit 1
fi

mkdir -p "${WORKDIR}/mnt"
mount -o ro "${LOOPDEV}" "${WORKDIR}/mnt" 2>/dev/null || mount -o ro,noload "${LOOPDEV}" "${WORKDIR}/mnt"
if [ $? -ne 0 ]; then
    echo "Error: mount failed"
    exit 1
fi
MOUNTED=1

if [ ! -d "${WORKDIR}/mnt/pgdata" ]; then
    echo "Error: no pgdata/ directory found in this image — is this really a postgres RBD volume?"
    exit 1
fi

mkdir -p "${WORKDIR}/pgdata"
cp -a "${WORKDIR}/mnt/pgdata/." "${WORKDIR}/pgdata/"

echo "Starting postgres:16-alpine on port ${HOST_PORT}"
docker run -d --name "${CONTAINER}" \
    -v "${WORKDIR}/pgdata:/var/lib/postgresql/data/pgdata" \
    -e PGDATA=/var/lib/postgresql/data/pgdata \
    -e POSTGRES_PASSWORD=test \
    -p "${HOST_PORT}:5432" \
    postgres:16-alpine >/dev/null
if [ $? -ne 0 ]; then
    echo "Error: docker run failed"
    exit 1
fi

echo "Waiting for postgres to accept connections"
for i in $(seq 1 30); do
    docker exec "${CONTAINER}" pg_isready -U "${PG_ROLE}" >/dev/null 2>&1 && break
    sleep 1
done
if ! docker exec "${CONTAINER}" pg_isready -U "${PG_ROLE}" >/dev/null 2>&1; then
    echo "Error: postgres did not become ready in time"
    docker logs "${CONTAINER}" 2>&1 | tail -30
    exit 1
fi

echo "Backup mounted and postgres is up (${PG_ROLE}@${PG_DB})."

if [ -n "${SQL}" ]; then
    docker exec "${CONTAINER}" psql -U "${PG_ROLE}" -d "${PG_DB}" -c "${SQL}"
else
    TABLES=$(docker exec "${CONTAINER}" psql -U "${PG_ROLE}" -d "${PG_DB}" -tAc \
        "SELECT quote_ident(schemaname) || '.' || quote_ident(tablename) FROM pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema') ORDER BY 1;")
    if [ -z "${TABLES}" ]; then
        echo "No user tables found in ${PG_DB}."
    fi
    for TABLE in ${TABLES}; do
        echo ""
        echo "=== ${TABLE} (first ${PREVIEW_ROWS} rows) ==="
        docker exec "${CONTAINER}" psql -U "${PG_ROLE}" -d "${PG_DB}" -c "SELECT * FROM ${TABLE} LIMIT ${PREVIEW_ROWS};"
    done
fi

echo ""
echo "Backup ${ARCHIVE} restores and starts cleanly."
