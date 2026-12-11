#!/usr/bin/env bash
#
# prepare-sqlite-ddl.sh
#
# Prepare the shipped OMOP CDM SQLite DDL files for use with the sqlite3 CLI
# without R / SqlRender.
#
# What this script does
# ---------------------
# 1. Copies the SQLite DDL bundle for a chosen CDM version into an output folder.
# 2. Removes SqlRender schema tokens (`@cdmDatabaseSchema.`).
# 3. Optionally inlines PRIMARY KEY definitions into CREATE TABLE statements.
# 4. Optionally builds an empty `cdm.db` from the DDL + index scripts.
#
# Why not run the shipped PK/FK scripts as-is?
# --------------------------------------------
# The `*_primary_keys.sql` and `*_constraints.sql` files use
# `ALTER TABLE ... ADD CONSTRAINT`, which SQLite does not accept the same way
# as PostgreSQL / SQL Server / Oracle. For a working empty SQLite CDM, run the
# prepared `_ddl.sql` and `_indices.sql` files only.
#
# Foreign keys: the shipped SQLite primary-key list is incomplete for some
# vocabulary / results tables. Inlining every FOREIGN KEY therefore produces
# `foreign key mismatch` errors under SQLite. This script therefore does not
# inline foreign keys by default.
#
# Usage
# -----
#   ./prepare-sqlite-ddl.sh [--version 5.4] [--repo-root PATH] [--output DIR]
#                           [--inline-pk] [--no-db]
#
# Examples
# --------
#   # From the repository root (recommended):
#   extras/sqlite/prepare-sqlite-ddl.sh --version 5.4
#
#   # Prepare files only, do not create cdm.db:
#   extras/sqlite/prepare-sqlite-ddl.sh --version 5.5 --no-db
#
set -euo pipefail

VERSION="5.4"
REPO_ROOT=""
OUTPUT=""
BUILD_DB=1
INLINE_PK=0

usage() {
  sed -n '3,40p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2:?}"
      shift 2
      ;;
    --repo-root)
      REPO_ROOT="${2:?}"
      shift 2
      ;;
    --output)
      OUTPUT="${2:?}"
      shift 2
      ;;
    --inline-pk)
      INLINE_PK=1
      shift
      ;;
    --no-db)
      BUILD_DB=0
      shift
      ;;
    -h|--help)
      usage 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage 1
      ;;
  esac
done

if [[ -z "${REPO_ROOT}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
fi

DDL_DIR="${REPO_ROOT}/inst/ddl/${VERSION}/sqlite"
if [[ ! -d "${DDL_DIR}" ]]; then
  echo "SQLite DDL folder not found: ${DDL_DIR}" >&2
  echo "Supported versions are folders under inst/ddl/*/sqlite" >&2
  exit 1
fi

if [[ -z "${OUTPUT}" ]]; then
  OUTPUT="${PWD}/sqlite-cdm-${VERSION}"
fi
mkdir -p "${OUTPUT}"

echo "Copying SQLite DDL files for CDM v${VERSION}"
cp "${DDL_DIR}"/OMOPCDM_sqlite_"${VERSION}"_*.sql "${OUTPUT}/"

DDL_FILE="${OUTPUT}/OMOPCDM_sqlite_${VERSION}_ddl.sql"
PK_FILE="${OUTPUT}/OMOPCDM_sqlite_${VERSION}_primary_keys.sql"
FK_FILE="${OUTPUT}/OMOPCDM_sqlite_${VERSION}_constraints.sql"
IDX_FILE="${OUTPUT}/OMOPCDM_sqlite_${VERSION}_indices.sql"

for required in "${DDL_FILE}" "${PK_FILE}" "${FK_FILE}" "${IDX_FILE}"; do
  if [[ ! -f "${required}" ]]; then
    echo "Missing expected file: ${required}" >&2
    exit 1
  fi
done

echo "Removing @cdmDatabaseSchema. tokens"
tmp_sed="$(mktemp)"
for sql in "${OUTPUT}"/OMOPCDM_sqlite_"${VERSION}"_*.sql; do
  sed -e 's/@cdmDatabaseSchema\.//g' "${sql}" > "${tmp_sed}"
  mv "${tmp_sed}" "${sql}"
done

mark_pk() {
  local table="$1"
  local column="$2"
  local tmp
  tmp="$(mktemp)"

  # Normalize indentation so the first field token matches reliably.
  expand -t 4 "${DDL_FILE}" > "${tmp}.expanded"
  mv "${tmp}.expanded" "${DDL_FILE}"

  awk -v table="${table}" -v column="${column}" '
    BEGIN { target = 0; changed = 0 }
    {
      line = $0
      if (line ~ /^CREATE TABLE[[:space:]]+/) {
        target = (line ~ ("^CREATE TABLE[[:space:]]+" table "[[:space:]]*\\("))
      }
      if (target && !changed) {
        if ($1 == column && line !~ /PRIMARY KEY/) {
          if (line ~ /,[[:space:]]*$/) {
            sub(/,[[:space:]]*$/, " PRIMARY KEY,")
          } else if (line ~ /\);[[:space:]]*$/) {
            sub(/[[:space:]]*\);[[:space:]]*$/, " PRIMARY KEY);")
          }
          changed = 1
        }
      }
      print
    }
    END {
      if (!changed) {
        print "WARNING: could not add PRIMARY KEY for " table "." column > "/dev/stderr"
      }
    }
  ' "${DDL_FILE}" > "${tmp}"
  mv "${tmp}" "${DDL_FILE}"
}

if [[ "${INLINE_PK}" -eq 1 ]]; then
  echo "Inlining PRIMARY KEY constraints into ${DDL_FILE}"
  while IFS=$'\t' read -r table column; do
    [[ -z "${table}" || -z "${column}" ]] && continue
    mark_pk "${table}" "${column}"
  done < <(
    grep -E '^ALTER TABLE ' "${PK_FILE}" \
      | sed -E 's/^ALTER TABLE ([^ ]+) ADD CONSTRAINT [^ ]+ PRIMARY KEY \(([^)]+)\);/\1\t\2/'
  )
fi

cat <<EOF

Prepared files are in: ${OUTPUT}
  - Create tables with:  sqlite3 cdm.db < OMOPCDM_sqlite_${VERSION}_ddl.sql
  - Create indexes with: sqlite3 cdm.db < OMOPCDM_sqlite_${VERSION}_indices.sql
  - Keep *_primary_keys.sql and *_constraints.sql for reference only.
    Do not run them with sqlite3; ALTER TABLE ADD CONSTRAINT is not supported
    the same way as on other databases.

EOF

if [[ "${BUILD_DB}" -eq 1 ]]; then
  if ! command -v sqlite3 >/dev/null 2>&1; then
    echo "sqlite3 not found on PATH; skipping database creation." >&2
    exit 0
  fi
  DB_FILE="${OUTPUT}/cdm.db"
  rm -f "${DB_FILE}"
  echo "Creating empty database ${DB_FILE}"
  sqlite3 "${DB_FILE}" < "${DDL_FILE}"
  sqlite3 "${DB_FILE}" < "${IDX_FILE}"
  table_count="$(sqlite3 "${DB_FILE}" "SELECT count(*) FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%';")"
  echo "Created ${table_count} tables."
  echo "Done."
fi
