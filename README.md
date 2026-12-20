# 💧 Incremental loading with a watermark: Azure SQL to ADLS with Data Factory

[![ci](https://github.com/akshayytondak/azure-sql-incremental-load-watermark/actions/workflows/ci.yml/badge.svg)](https://github.com/akshayytondak/azure-sql-incremental-load-watermark/actions/workflows/ci.yml) ![Azure Data Factory](https://img.shields.io/badge/Azure%20Data%20Factory-0078D4?logo=microsoftazure&logoColor=white) ![Azure SQL](https://img.shields.io/badge/Azure%20SQL-serverless-0078D4) ![Bicep](https://img.shields.io/badge/IaC-Bicep-0078D4) ![License](https://img.shields.io/badge/license-MIT-green)

Copy only the rows that changed since the last run. **If a run breaks halfway, run it again: nothing is lost and nothing is loaded twice.**

The *watermark* is a number that says how far the last good run got. Each run copies what is newer, then moves the number.

```mermaid
flowchart LR
  W[(etl.watermark)] --> L[Look up old and new watermark]
  L --> Q{Any changed rows?}
  Q -- no --> D[Done, nothing written]
  Q -- yes --> C[Copy rows between old and new]
  S[(dbo.orders in Azure SQL)] --> C
  C --> P[ADLS Gen2: typed Parquet]
  P --> M[Move watermark and write log, in one transaction]
```

## What you will learn
- Loading changes only, with a control table and **Lookup → If → Copy → Stored procedure**
- Why `rowversion` and `MIN_ACTIVE_ROWVERSION()` are safer than a "last modified" date
- Making a rerun safe by naming each file after its **old** watermark
- Connecting Data Factory to Azure SQL and ADLS with a **managed identity**: SQL passwords and storage keys are switched off
- Testing a pipeline by **breaking it on purpose**

## Run it yourself
You need an Azure subscription where you are **Owner** (the template assigns roles). Open [Azure Cloud Shell](https://shell.azure.com) in **Bash** mode.

```bash
git clone https://github.com/akshayytondak/azure-sql-incremental-load-watermark
cd azure-sql-incremental-load-watermark

az account show --query name -o tsv     # check this is the subscription you want
export LOCATION=eastus                  # any region your subscription allows

./scripts/deploy.sh                     # about 2 minutes
./scripts/run_and_verify.sh             # about 9 minutes
```

The test script changes the source table, runs the pipeline seven times and checks each result. Output from a real first run:

```
case                               run        expected   loaded  result
1 first run loads everything       Succeeded      1000     1000  OK
2 nothing changed                  Succeeded         0        0  OK
3 three updates, two inserts       Succeeded         5        5  OK
4a run breaks after the copy       Failed            0        0  OK
4b next run repairs it             Succeeded         5        5  OK
5a older order not committed yet   Succeeded         0        0  OK
5b both orders arrive              Succeeded         2        2  OK

Columns: order_id int32, customer string, status string, quantity int32, unit_price decimal128(10, 2), modified_at timestamp[ns], row_version int64
from_0.parquet: 1000 rows
from_3004.parquet: 5 rows
from_3011.parquet: 5 rows
from_3016.parquet: 2 rows
1012 versions in the lake -> 1009 current orders, source has 1009
Lake and source match, row by row: OK
```

`Failed` in case 4a is the correct result. The script also lists what each step did in that run. You can run the script again: case 1 then expects 0 rows, because everything is already loaded.

## How it stays correct
**A broken run (case 4).** The script takes away the factory's right to move the watermark. The file is written, then the run fails. The watermark has not moved, so the next run starts from the same place and writes to the same file name, `from_<old watermark>.parquet`. The half-finished file is replaced, not added to.

**A slow transaction (case 5).** Order A is inserted but not committed. Order B is inserted after it and committed. If you take the highest value you can see as the new watermark, you move past A, and A is never loaded. `MIN_ACTIVE_ROWVERSION()` gives the lowest value still in use by an open transaction, so this pipeline stops just before A. Both orders arrive in the next run. Microsoft describes the same risk in [its documentation](https://learn.microsoft.com/sql/t-sql/functions/min-active-rowversion-transact-sql).

**Reading the lake.** An updated order appears in more than one file. Keep the row with the highest `row_version` for each `order_id`, as [`scripts/check_lake.py`](scripts/check_lake.py) does.

## What it does not do
- **Deletes are not seen.** A deleted row has no `row_version` to find. Use a "deleted" flag column, or change tracking.
- **The firewall lets in all Azure services**, so that Data Factory and Cloud Shell can connect. They still need an Entra sign-in with rights on the database. For production, look at private endpoints.

## Clean up
```bash
./scripts/teardown.sh    # deletes the resource group and everything in it
```

**Cost:** the database uses the [Azure SQL free offer](https://learn.microsoft.com/azure/azure-sql/database/free-offer) and pauses when the monthly free amount is used up. You pay for pipeline runs ([Data Factory pricing](https://azure.microsoft.com/pricing/details/data-factory/)) and a few KB of storage. The hourly trigger is created **stopped**.

If the free offer is not available to you, run `FREE_SQL=false ./scripts/deploy.sh`. You then pay for the seconds the database is awake, and it pauses after 15 idle minutes. I have not tested this option.

## Problems I met
**The free database refused my pause time.** I asked for a 15-minute pause delay and the deployment failed:

```
ProvisioningDisabled: Only default value for auto pause delay is allowed for Free Limit database with auto pause exhaustion behavior
```

The free offer accepts only the default, 60 minutes. The template now uses 60 with the free offer and 15 without it.

**Cloud Shell had no `sqlcmd`.** The scripts download Microsoft's single-file [go-sqlcmd](https://github.com/microsoft/go-sqlcmd) into `.tools/` and sign in with your Azure CLI session, so there is no password.

## Good to know
**A sleeping database refuses the first connection.** A paused serverless database answers with error 40613 and then [wakes up, usually in under a minute](https://learn.microsoft.com/azure/azure-sql/database/serverless-tier-auto-pause-resume). The first pipeline step retries three times, one minute apart. My database was awake during the test, so I have not seen this retry happen.

**"Location not allowed" errors.** Some subscriptions limit which regions you can use. List yours, then set `LOCATION` to one of them:

```bash
az policy assignment list --query "[].parameters.listOfAllowedLocations.value" -o json
```

## What is in the repo
| Path | Purpose |
|---|---|
| `infra/main.bicep` | SQL server and database, storage, factory, roles, trigger |
| `adf/pl_incremental_orders.json` | The pipeline |
| `sql/` | Tables, sample data, the stored procedure, the factory's database rights |
| `scripts/` | Deploy, run and verify, tear down |
| `tests/` | Offline checks, run on every push |

## Ideas to extend it
- Load many tables by adding rows to `etl.watermark` and a ForEach
- Merge the files into one Delta table
- Catch deletes with change tracking

## 👤 Author
**Akshay Tondak**, Microsoft Certified Trainer · [LinkedIn](https://www.linkedin.com/in/akshay-tondak)

Data: invented orders, created by `sql/01_setup.sql`.
