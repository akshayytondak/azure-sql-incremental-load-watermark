"""Rebuilds the orders table from the Parquet files and compares every row with the source."""
import pathlib, sys

EXPECTED_TYPES = {
    "order_id": "int32", "customer": "string", "status": "string", "quantity": "int32",
    "unit_price": "decimal128(10, 2)", "modified_at": "timestamp", "row_version": "int64",
}

def latest(rows):
    """Keep the newest version of each order. This is what a reader of the lake must do."""
    current = {}
    for r in rows:
        if r["order_id"] not in current or r["row_version"] > current[r["order_id"]]["row_version"]:
            current[r["order_id"]] = r
    return current

def as_text(r):
    return (str(r["order_id"]), r["customer"], r["status"], str(r["quantity"]), str(r["unit_price"]),
            r["modified_at"].isoformat(timespec="milliseconds"), str(r["row_version"]))

def type_problems(schema):
    found = {f.name: str(f.type) for f in schema}
    return [f"{n}: expected {t}, got {found.get(n)}" for n, t in EXPECTED_TYPES.items()
            if not str(found.get(n)).startswith(t)]

def main(folder, source_file):
    import pyarrow.parquet as pq
    rows, problems = [], []
    files = sorted(pathlib.Path(folder).glob("*.parquet"), key=lambda p: int(p.stem.split("_")[1]))
    for i, f in enumerate(files):
        t = pq.read_table(f)
        if i == 0:
            print("Columns:", ", ".join(f"{c.name} {c.type}" for c in t.schema))
        print(f"{f.name}: {t.num_rows} rows")
        problems += [f"{f.name} {p}" for p in type_problems(t.schema)]
        rows += t.to_pylist()
    lake = {as_text(r) for r in latest(rows).values()}
    # sqlcmd prints a datetime2(3) without its milliseconds when they are zero
    source = set()
    for line in pathlib.Path(source_file).read_text().splitlines():
        if line.strip():
            c = line.strip().split("|")
            c[5] = c[5] if "." in c[5] else c[5] + ".000"
            source.add(tuple(c))
    print("Newest row:", max(latest(rows).values(), key=lambda r: r["row_version"]))
    print(f"{len(rows)} versions in the lake -> {len(lake)} current orders, source has {len(source)}")
    if lake != source:
        problems.append(f"{len(lake ^ source)} rows differ, for example {sorted(lake ^ source)[:2]}")
    print("\n".join(problems) if problems else "Lake and source match, row by row: OK")
    return 1 if problems else 0

if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
