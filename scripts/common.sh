#!/usr/bin/env bash
# Shared by the other scripts.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
RG="${RG:-rg-incremental-watermark}"
SQLCMD_VERSION=v1.11.0

out() { az deployment group show -g "$RG" -n incremental --query "properties.outputs.$1.value" -o tsv; }

# Cloud Shell has no sqlcmd, so fetch Microsoft's single-file version into .tools/ once.
get_sqlcmd() {
  [ -x .tools/sqlcmd ] && return
  mkdir -p .tools
  curl -fsSL "https://github.com/microsoft/go-sqlcmd/releases/download/$SQLCMD_VERSION/sqlcmd-linux-amd64.tar.bz2" \
    | tar -xj -C .tools sqlcmd
}

# Runs T-SQL as you, with your Azure CLI sign-in. Needs SERVER and DB.
sql() { .tools/sqlcmd -S "$SERVER" -d "$DB" --authentication-method ActiveDirectoryAzCli -l 60 -b "$@"; }
value() { sql -h -1 -W -Q "SET NOCOUNT ON; $1"; }

# A paused serverless database refuses the first connection and then wakes up.
wake_sql() {
  for i in $(seq 1 12); do
    if value "SELECT 1" >/dev/null 2>"$ERR"; then return; fi
    echo "  database not ready yet ($i/12)"; sleep 15
  done
  cat "$ERR"; exit 1
}
ERR=$(mktemp)
