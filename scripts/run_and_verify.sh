#!/usr/bin/env bash
# Changes the source, runs the pipeline and checks what arrived. Five cases, one of them a forced failure.
# shellcheck source=scripts/common.sh
source "$(dirname "$0")/common.sh"
get_sqlcmd
SERVER=$(out sqlServerName); DB=$(out databaseName); FACTORY=$(out factoryName)
STORAGE=$(out storageAccountName)
BASE="https://management.azure.com$(out factoryId)"
API="api-version=2018-06-01"
BAD=0
wake_sql

start_run() { az rest --method post --url "$BASE/pipelines/pl_incremental_orders/createRun?$API" --query runId -o tsv; }
wait_run() {
  while :; do
    STATUS=$(az rest --method get --url "$BASE/pipelineruns/$1?$API" --query status -o tsv)
    case "$STATUS" in Succeeded|Failed|Cancelled) return;; esac
    sleep 10
  done
}
steps() { # what each activity in a run did
  az rest --method post --url "$BASE/pipelineruns/$1/queryActivityruns?$API" \
    --body '{"lastUpdatedAfter":"2026-01-01T00:00:00Z","lastUpdatedBefore":"2100-01-01T00:00:00Z"}' \
    --query "value[?activityType!='IfCondition'].[activityName, status, error.message]" -o json \
    | jq -r '.[] | "     \(.[0]): \(.[1]) \((.[2] // "")[0:230])"'
}
watermark() { value "SELECT last_watermark FROM etl.watermark WHERE table_name = 'dbo.orders'"; }
add_orders() { # how many
  sql -Q "SET NOCOUNT ON; INSERT dbo.orders (order_id, customer, status, quantity, unit_price)
    SELECT m.top_id + s.value, 'New customer', 'new', 1, 9.99
    FROM GENERATE_SERIES(1, $1) AS s CROSS JOIN (SELECT MAX(order_id) AS top_id FROM dbo.orders) AS m"
}
check() { # label, expected status, expected rows
  local RUN GOT RESULT=OK
  RUN=$(start_run); wait_run "$RUN"
  GOT=$(value "SELECT COALESCE(SUM(rows_copied), 0) FROM etl.load_log WHERE run_id = '$RUN'")
  if [ "$STATUS" != "$2" ] || [ "$GOT" != "$3" ]; then RESULT=WRONG; BAD=1; fi
  printf '%-34s %-10s %8s %8s  %s\n' "$1" "$STATUS" "$3" "$GOT" "$RESULT"
  if [ "$STATUS" = Failed ]; then steps "$RUN"; fi
}

printf '%-34s %-10s %8s %8s  %s\n' case run expected loaded result
check "1 first run loads everything" Succeeded \
  "$(value "SELECT COUNT(*) FROM dbo.orders WHERE CONVERT(bigint, row_version) > $(watermark)")"
check "2 nothing changed" Succeeded 0

sql -Q "SET NOCOUNT ON; UPDATE dbo.orders SET status = 'shipped', modified_at = SYSUTCDATETIME() WHERE order_id <= 3"
add_orders 2
check "3 three updates, two inserts" Succeeded 5

# Force a failure AFTER the file is written: take away the right to move the watermark.
add_orders 4
BEFORE=$(watermark)
sql -Q "DENY EXECUTE ON etl.finish_load TO [$FACTORY]"
check "4a run breaks after the copy" Failed 0
sql -Q "GRANT EXECUTE ON etl.finish_load TO [$FACTORY]"
if [ "$(watermark)" != "$BEFORE" ]; then echo "   watermark moved after a failed run: WRONG"; BAD=1; fi
add_orders 1
check "4b next run repairs it" Succeeded 5

# An order is saved late: its transaction is still open while a newer order is committed.
value "BEGIN TRANSACTION;
  INSERT dbo.orders (order_id, customer, status, quantity, unit_price)
  SELECT MAX(order_id) + 1000, 'Slow customer', 'new', 1, 9.99 FROM dbo.orders;
  WAITFOR DELAY '00:03:00'; COMMIT" >/dev/null &
SLOW=$!
sleep 20
sql -Q "SET NOCOUNT ON; INSERT dbo.orders (order_id, customer, status, quantity, unit_price)
  SELECT MAX(order_id) + 1, 'Fast customer', 'new', 1, 9.99 FROM dbo.orders"
check "5a older order not committed yet" Succeeded 0
wait "$SLOW"
check "5b both orders arrive" Succeeded 2

echo
TMP=$(mktemp -d); trap 'rm -rf "$TMP" "$ERR"' EXIT
python3 -m venv "$TMP/venv"
"$TMP/venv/bin/pip" install --quiet --disable-pip-version-check pyarrow
az storage fs directory download --account-name "$STORAGE" --file-system lake --source-path orders \
  --destination-path "$TMP" --recursive --auth-mode login --only-show-errors --output none >/dev/null
sql -h -1 -W -s '|' -Q "SET NOCOUNT ON; SELECT order_id, customer, status, quantity, unit_price,
  CONVERT(varchar(23), modified_at, 126), CONVERT(bigint, row_version) FROM dbo.orders ORDER BY order_id" > "$TMP/source.txt"
"$TMP/venv/bin/python" scripts/check_lake.py "$TMP/orders" "$TMP/source.txt" || BAD=1
exit $BAD
