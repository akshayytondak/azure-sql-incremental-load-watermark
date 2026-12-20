"""Offline checks: no Azure account needed. Run with: python -m unittest discover tests"""
import json, pathlib, re, sys, unittest
ROOT = pathlib.Path(__file__).parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
from check_lake import latest

class Project(unittest.TestCase):
    def setUp(self):
        self.pipeline = json.loads((ROOT / "adf/pl_incremental_orders.json").read_text())
        self.bicep = (ROOT / "infra/main.bicep").read_text()
        lookup, branch = self.pipeline["activities"]
        self.lookup = lookup["typeProperties"]["source"]["sqlReaderQuery"]
        self.copy, self.move = branch["typeProperties"]["ifTrueActivities"]

    def test_watermark_moves_only_after_a_good_copy(self):
        self.assertEqual(self.move["dependsOn"],
                         [{"activity": "CopyChangedRows", "dependencyConditions": ["Succeeded"]}])

    def test_copy_has_a_lower_and_an_upper_limit(self):
        query = self.copy["typeProperties"]["source"]["sqlReaderQuery"]["value"]
        self.assertRegex(query, r"row_version > .*old_watermark.*row_version <= .*new_watermark")

    def test_open_transactions_are_not_skipped(self):
        self.assertIn("MIN_ACTIVE_ROWVERSION()", self.lookup)

    def test_rerun_overwrites_the_same_file(self):
        name = self.copy["outputs"][0]["parameters"]["file"]["value"]
        self.assertIn("old_watermark", name)
        self.assertNotRegex(name, r"new_watermark|RunId|utcnow")

    def test_runs_do_not_overlap(self):
        self.assertEqual(self.pipeline["concurrency"], 1)

    def test_procedure_parameters_match(self):
        sql = (ROOT / "sql/01_setup.sql").read_text()
        header = re.search(r"PROCEDURE etl\.finish_load(.*?)\nAS", sql, re.S).group(1)
        self.assertEqual(set(re.findall(r"@(\w+)", header)),
                         set(self.move["typeProperties"]["storedProcedureParameters"]))

    def test_pipeline_references_exist_in_bicep(self):
        used = set(re.findall(r'"referenceName": "(\w+)"', json.dumps(self.pipeline)))
        self.assertEqual(used, {"ds_sql", "ds_lake_parquet", "ls_sql"})
        for name in used:
            self.assertIn(f"name: '{name}'", self.bicep)

    def test_no_passwords(self):
        self.assertIn("azureADOnlyAuthentication: true", self.bicep)
        self.assertIn("allowSharedKeyAccess: false", self.bicep)
        self.assertNotIn("administratorLoginPassword", self.bicep)

    def test_latest_keeps_the_newest_version(self):
        rows = [{"order_id": 1, "row_version": 9, "status": "shipped"},
                {"order_id": 1, "row_version": 4, "status": "new"},
                {"order_id": 2, "row_version": 5, "status": "new"}]
        self.assertEqual({k: v["status"] for k, v in latest(rows).items()}, {1: "shipped", 2: "new"})

if __name__ == "__main__":
    unittest.main()
