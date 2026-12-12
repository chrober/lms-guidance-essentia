import importlib.util
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch

spec=importlib.util.spec_from_file_location("stage",Path(__file__).resolve().parents[1]/"scripts/stage_local_native.py")
stage=importlib.util.module_from_spec(spec)
spec.loader.exec_module(stage)

class StagingTest(unittest.TestCase):
    def test_machine_mismatch_and_arm_hard_float(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"binary"
            data=bytearray(64)
            data[:6]=b"\x7fELF\x01\x01"
            struct.pack_into("<H",data,18,40)
            struct.pack_into("<I",data,36,0x400)
            p.write_bytes(data)
            stage.verify_machine(p,"armv7-unknown-linux-gnueabihf")
            with self.assertRaises(ValueError):
                stage.verify_machine(p,"aarch64-unknown-linux-gnu")
            struct.pack_into("<I",data,36,0)
            p.write_bytes(data)
            with self.assertRaises(ValueError):
                stage.verify_machine(p,"armv7-unknown-linux-gnueabihf")
    def test_lock_verification_only_allows_crlf_conversion(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            lock=root/"Cargo.lock"
            expected=stage.hashlib.sha256(b"a\nb\n").hexdigest()
            with patch.object(stage,"LOCK_SHA",expected), patch.object(stage,"command",return_value=stage.LOCK_BLOB):
                for data in (b"a\nb\n", b"a\r\nb\r\n"):
                    lock.write_bytes(data)
                    stage.verify_lock(root)
                lock.write_bytes(b"a\nc\n")
                with self.assertRaises(ValueError):
                    stage.verify_lock(root)
            with patch.object(stage,"command",return_value="wrong"):
                with self.assertRaises(ValueError):
                    stage.verify_lock(root)

    def test_wrong_version(self):
        with patch.object(stage,"command",return_value='{"spi_version":2}'):
            with self.assertRaises(ValueError):
                stage.verify_version(Path("unused"),Path("."))
    def test_existing_output_refused_before_build(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)
            with patch.object(stage.subprocess,"run") as run:
                with self.assertRaises(ValueError):
                    stage.stage(p,p,"x86_64-unknown-linux-gnu")
                run.assert_not_called()

if __name__=="__main__":
    unittest.main()
