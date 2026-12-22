"""Failure modes of the civilian coordinator, without Godot or game resources."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import civil_baseline as runner


class BaselineEvidenceTests(unittest.TestCase):
    def test_registered_baseline_cases_are_unique_and_complete(self):
        self.assertEqual(set(runner.CORE), {"gut","hud","clock","provisioning","world-catalog",
                                           "architecture","architecture-tests","scheduler-tests"})
        self.assertEqual(set(runner.SANDBOX), {"v1-verify","v2-verify","v1-audit-tests","v1-sweep-tests",
                                               "v2-authored-tests","v2-analysis-tests","v3-payroll-tests","v3-paid-audit-tests","v3-paid-compare-tests","v3-retail-reorder-tests"})
        entries = [e[0] for e in {**runner.CORE,**runner.SANDBOX}.values()]
        self.assertEqual(len(set(entries)),len(entries))

    def test_missing_replayed_or_diagnostic_markers_fail(self):
        ids = (r"clock COMPLETE count=[1-9]\d* failures=0", "SECONDARY OK")
        ok = "clock COMPLETE count=3 failures=0\nSECONDARY OK\n"
        self.assertEqual(len(runner.validate("clock", None, ids, ok, None)["markers"]), 2)
        for bad in [ok.replace("3","0"), ok.replace("SECONDARY OK",""), ok+ok,
                    ok+"\x1b[31mSCRIPT ERROR: bad\x1b[0m\n"]:
            with self.subTest(log=bad), self.assertRaises(ValueError):
                runner.validate("clock", None, ids, bad, None)

    def test_unittest_total_cannot_substitute_a_different_test(self):
        with tempfile.TemporaryDirectory() as root:
            src = Path(root)/"test_money.py"
            src.write_text("class Funds:\n def test_payment(self): pass\n")
            log = "test_payment (test_money.Funds.test_payment) ... ok\nRan 1 test in 0.01s\nOK\n"
            self.assertEqual(runner.validate("python",src,(),log,None)["tests"],["test_money.Funds.test_payment"])
            for bad in [log.replace("test_payment)","test_other)"),log.replace("Ran 1","Ran 0"),
                        log.replace("\nOK","\nOK (skipped=1)")]:
                with self.subTest(log=bad), self.assertRaises(ValueError):
                    runner.validate("python",src,(),bad,None)

    def test_gut_requires_case_identity_status_and_assertion_total(self):
        with tempfile.TemporaryDirectory() as root:
            d = Path(root); (d/"tests").mkdir()
            (d/"tests"/"test_trade.gd").write_text("func test_trade():\n\tpass\n")
            xml = '<testsuites><testsuite name="tests/test_trade.gd"><testcase name="test_trade" assertions="3" status="pass"/></testsuite></testsuites>'
            j = d/"gut.xml"; source=d/"run.py"; marker=runner.CORE["gut"][1]
            def check(): return runner.validate("gut",source,marker,"R66 GUT OK: 1 tests, 3 assertions",j)
            j.write_text(xml);self.assertEqual(len(check()["tests"]),1)
            for old,new in [('name="test_trade"','name="another"'),('assertions="3"','assertions="2"'),('status="pass"','status="skipped"')]:
                j.write_text(xml.replace(old,new))
                with self.subTest(change=new), self.assertRaises(ValueError): check()

    def test_nonzero_missing_source_and_timeout_are_distinct(self):
        with tempfile.TemporaryDirectory() as root:
            d=Path(root);out=d/"logs";out.mkdir();src=d/"stub.py"
            with patch.object(runner,"HERE",d),patch.object(runner,"ROOT",d):
                for body,error in [(None,"No such file"),("print('PASS');raise SystemExit(2)","nonzero exit"),
                                   ("import time;time.sleep(4)","timeout"),("print('PASS')",None)]:
                    if body: src.write_text(body)
                    row=runner.launch("architecture",("stub.py",("PASS",)),out,"unused",None,.4)
                    if error:
                        self.assertEqual(row["status"],"failed");self.assertIn(error,row["error"])
                    else: self.assertEqual(row["status"],"passed")

    def test_default_refuses_dirty_and_only_clean_run_can_be_frozen(self):
        with tempfile.TemporaryDirectory() as root:
            d=Path(root);(d/"stub.py").write_text("print('PASS')")
            core={"architecture":("stub.py",("PASS",))}
            with patch.object(runner,"HERE",d),patch.object(runner,"CORE",core):
                for i,(start,end,allow,status,frozen) in enumerate([
                    (True,True,False,"failed",False), (True,True,True,"passed",False),
                    (False,False,True,"passed",False), (False,False,False,"passed",True),
                    (False,True,False,"failed",False)]):
                    out=d/f"out-{i}"
                    argv=["check","--godot",sys.executable,"--output",str(out)]+(["--allow-dirty"] if allow else [])
                    views=[{"commit":"fixed","dirty":start},{"commit":"fixed","dirty":end}]
                    with patch.object(sys,"argv",argv),patch.object(runner,"provenance",side_effect=views):
                        runner.main()
                    result=json.loads((out/"report.json").read_text())
                    self.assertEqual((result["status"],result["frozen"]),(status,frozen))
                    if start and not allow: self.assertEqual(result["cases"],[])
