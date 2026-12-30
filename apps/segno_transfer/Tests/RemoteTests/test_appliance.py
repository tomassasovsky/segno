import importlib.util
import json
from pathlib import Path
import struct
import tempfile
import unittest
import sys
import subprocess

sys.dont_write_bytecode = True

HELPER = Path(__file__).parents[2] / "Sources/TransferCore/Resources/appliance.py"
spec = importlib.util.spec_from_file_location("appliance", HELPER)
appliance = importlib.util.module_from_spec(spec)
spec.loader.exec_module(appliance)


def wav(payload=b"\0" * 128):
    return (b"RIFF" + struct.pack("<I", len(payload) + 36) + b"WAVEfmt "
            + struct.pack("<IHHIIHH", 16, 3, 2, 48000, 384000, 8, 32)
            + b"data" + struct.pack("<I", len(payload)) + payload)


def part(payload=b"\0" * 128, stream=0, index=1, sealed=True):
    """A recorded part as the appliance writes it since #1198: fmt, a 32-byte
    sgno chunk, then data. An open part still has zero sizes."""
    sgno = bytes(range(16)) + struct.pack("<HH", stream, index) + b"\0" * 12
    riff = 4 + 24 + 40 + 8 + len(payload) if sealed else 0
    return (b"RIFF" + struct.pack("<I", riff) + b"WAVEfmt "
            + struct.pack("<IHHIIHH", 16, 3, 2, 48000, 384000, 8, 32)
            + b"sgno" + struct.pack("<I", 32) + sgno
            + b"data" + struct.pack("<I", len(payload) if sealed else 0) + payload)


class ApplianceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.take = self.make_take("perf-20260915-144716")

    def make_take(self, name, finalized=True):
        directory = self.root / name
        directory.mkdir(parents=True)
        (directory / "performance.json").write_text(json.dumps({
            "slug": "perf-20260915-144716", "finalized": finalized,
            "sample_rate": 48000, "capture_frames": 96000}))
        (directory / "master.wav").write_bytes(wav())
        return directory

    def test_lists_complete_main_and_additional_files(self):
        (self.take / "live-input-0.wav").write_bytes(wav())
        result = appliance.catalog(self.root)
        self.assertEqual(result["unavailable"], 0)
        recording = result["recordings"][0]
        self.assertEqual(recording["duration"], 2)
        self.assertEqual(recording["timestamp"], "20260915144716")
        self.assertEqual([f["path"] for f in recording["files"]], ["master.wav", "live-input-0.wav"])

    def test_lists_a_take_recorded_in_parts(self):
        take = self.root / "perf-20261006-120000"
        take.mkdir()
        (take / "performance.json").write_text(json.dumps({
            "slug": "perf-20261006-120000", "finalized": True,
            "sample_rate": 48000, "capture_frames": 96000}))
        (take / "master-002.wav").write_bytes(part(index=2))
        (take / "master-001.wav").write_bytes(part())
        (take / "input-0-001.wav").write_bytes(part(stream=1))
        result = appliance.catalog(self.root)
        self.assertEqual(result["unavailable"], 0)
        recording = next(r for r in result["recordings"] if r["name"] == take.name)
        self.assertEqual([f["path"] for f in recording["files"]],
                         ["master-001.wav", "master-002.wav", "input-0-001.wav"])

    def test_lists_the_listening_copy_once_it_is_complete(self):
        unfinished = self.take / "listening.part"
        unfinished.mkdir()
        (unfinished / "master.wav").write_bytes(wav())
        files = appliance.catalog(self.root)["recordings"][0]["files"]
        self.assertEqual([f["path"] for f in files], ["master.wav"])
        unfinished.rename(self.take / "listening")
        (self.take / "input-0-001.wav").write_bytes(part(stream=1))
        files = appliance.catalog(self.root)["recordings"][0]["files"]
        self.assertEqual([f["path"] for f in files],
                         ["listening/master.wav", "master.wav", "input-0-001.wav"])

    def test_an_open_part_is_not_offered(self):
        take = self.make_take("parts")
        (take / "master.wav").unlink()
        (take / "master-001.wav").write_bytes(part())
        (take / "master-002.wav").write_bytes(part(index=2, sealed=False))
        recording = next(r for r in appliance.catalog(self.root)["recordings"] if r["name"] == "parts")
        self.assertEqual([f["path"] for f in recording["files"]], ["master-001.wav"])

    def test_a_take_without_its_first_main_part_is_unavailable(self):
        take = self.make_take("inputs-only")
        (take / "master.wav").unlink()
        (take / "input-0-001.wav").write_bytes(part(stream=1))
        self.assertEqual(appliance.catalog(self.root)["unavailable"], 1)

    def test_unfinished_and_corrupt_captures_are_unavailable(self):
        self.make_take("unfinished", finalized=False)
        bad = self.make_take("bad")
        (bad / "performance.json").write_text("{")
        result = appliance.catalog(self.root)
        self.assertEqual(result["unavailable"], 2)
        self.assertEqual(len(result["recordings"]), 1)

    def test_truncated_wav_is_not_offered(self):
        (self.take / "partial.wav").write_bytes(wav()[:-10])
        self.assertEqual(len(appliance.catalog(self.root)["recordings"][0]["files"]), 1)

    def test_recovered_take_and_renamed_folder_preserve_timestamp(self):
        self.make_take("recovered/renamed song")
        names = {r["id"]: r for r in appliance.catalog(self.root)["recordings"]}
        self.assertEqual(names["recovered/renamed song"]["timestamp"], "20260915144716")

    def test_symlinks_are_not_followed(self):
        (self.take / "linked.wav").symlink_to(self.take / "master.wav")
        (self.root / "alias").symlink_to(self.take, target_is_directory=True)
        result = appliance.catalog(self.root)
        self.assertEqual(len(result["recordings"]), 1)
        self.assertEqual(len(result["recordings"][0]["files"]), 1)
        with self.assertRaises(ValueError):
            appliance.safe_path(self.root, self.take.name + "/linked.wav")

    def test_path_traversal_rejected(self):
        for path in ("../outside", "/etc/passwd", "a/../b", "a//b", ""):
            with self.subTest(path=path), self.assertRaises(ValueError):
                appliance.safe_path(self.root, path)

    def test_stale_file_is_rejected(self):
        request = {"recording": self.take.name, "file": "master.wav",
                   "version": appliance.version(self.take / "master.wav")}
        (self.take / "master.wav").write_bytes(wav(b"\1" * 256))
        with self.assertRaisesRegex(ValueError, "changed"):
            appliance.selected_file(self.root, request)

    def test_hash_reads_exact_original(self):
        import hashlib
        source = self.take / "master.wav"
        request = {"root": str(self.root), "action": "hash", "recording": self.take.name,
                   "file": "master.wav", "version": appliance.version(source)}
        self.assertEqual(appliance.run(request)["sha256"], hashlib.sha256(source.read_bytes()).hexdigest())

    def test_read_ranges_are_exact_and_invalid_ranges_fail(self):
        source = self.take / "master.wav"
        command = [sys.executable, str(HELPER), "read", str(self.root), self.take.name,
                   "master.wav", appliance.version(source)]
        for offset, length in [(0, 2), (32, 16), (160, 12)]:
            output = subprocess.check_output(command + [str(offset), str(length)])
            self.assertEqual(output, source.read_bytes()[offset:offset + length])
        for offset, length in [(-1, 2), (0, 0), (0, 1048577), (172, 1), (171, 2)]:
            result = subprocess.run(command + [str(offset), str(length)], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, b"")

    def test_raw_pcm_cannot_be_requested_as_audio(self):
        source = self.take / "master.pcm"
        source.write_bytes(b"not a WAV")
        request = {"recording": self.take.name, "file": "master.pcm", "version": appliance.version(source)}
        with self.assertRaisesRegex(ValueError, "audio file"):
            appliance.selected_file(self.root, request)

    def test_incomplete_main_hides_whole_recording(self):
        (self.take / "master.wav").write_bytes(wav()[:44])
        result = appliance.catalog(self.root)
        self.assertEqual(result, {"recordings": [], "unavailable": 1})

    def test_bad_duration_does_not_hide_healthy_recordings(self):
        for name, frames in [("infinite", "1e400"), ("overflow", "1" + "0" * 400)]:
            bad = self.make_take(name)
            (bad / "performance.json").write_text('{"finalized":true,"sample_rate":1,"capture_frames":' + frames + '}')
        output = subprocess.check_output([sys.executable, str(HELPER), "catalog", str(self.root), "", "", ""])
        result = json.loads(output)
        self.assertEqual(len(result["recordings"]), 1)
        self.assertEqual(result["unavailable"], 2)

    def test_catalog_json_preserves_quotes_unicode_and_newlines_in_names(self):
        self.make_take("take 'quoted' café\nsecond line")
        output = subprocess.check_output([sys.executable, str(HELPER), "catalog", str(self.root), "", "", ""])
        result = json.loads(output)
        self.assertIn("take 'quoted' café\nsecond line", [r["name"] for r in result["recordings"]])

    def test_empty_catalog_emits_valid_json(self):
        empty = self.root / "empty"
        empty.mkdir()
        output = subprocess.check_output([sys.executable, str(HELPER), "catalog", str(empty), "", "", ""])
        self.assertEqual(json.loads(output), {"recordings": [], "unavailable": 0})

    def test_catalog_lists_the_live_set(self):
        (self.take / "project.als").write_bytes(b"\x1f\x8bset")
        other = self.make_take("no-set")
        (other / "project.als").symlink_to(self.take / "project.als")
        output = subprocess.check_output([sys.executable, str(HELPER), "catalog", str(self.root), "", "", ""])
        recordings = {r["name"]: r for r in json.loads(output)["recordings"]}
        self.assertEqual(recordings[self.take.name]["liveSet"], {
            "path": "project.als", "bytes": 5, "version": appliance.version(self.take / "project.als")})
        self.assertIsNone(recordings["no-set"]["liveSet"])
        self.assertEqual([f["path"] for f in recordings[self.take.name]["files"]], ["master.wav"])

    def test_an_unreadable_live_set_hides_only_the_set(self):
        (self.take / "project.als").write_bytes(b"set")
        original = appliance.version
        def failing(path):
            if path.name == "project.als":
                raise FileNotFoundError(path)
            return original(path)
        appliance.version = failing
        self.addCleanup(setattr, appliance, "version", original)
        recording = appliance.catalog(self.root)["recordings"][0]
        self.assertIsNone(recording["live_set"])
        self.assertEqual([f["path"] for f in recording["files"]], ["master.wav"])

    def test_live_set_downloads_and_hashes_but_does_not_stream(self):
        import hashlib
        source = self.take / "project.als"
        source.write_bytes(b"\x1f\x8bset")
        command = [sys.executable, str(HELPER), "download", str(self.root), self.take.name,
                   "project.als", appliance.version(source)]
        self.assertEqual(subprocess.check_output(command), source.read_bytes())
        request = {"root": str(self.root), "action": "hash", "recording": self.take.name,
                   "file": "project.als", "version": appliance.version(source)}
        self.assertEqual(appliance.run(request)["sha256"], hashlib.sha256(source.read_bytes()).hexdigest())
        result = subprocess.run(command[:2] + ["read"] + command[3:] + ["0", "2"], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, b"")

    def test_only_the_take_own_live_set_is_served(self):
        nested = self.take / "loops"
        nested.mkdir()
        (nested / "project.als").write_bytes(b"set")
        (self.take / "fx-chains.txt").write_text("chains")
        for name in ("loops/project.als", "fx-chains.txt", "../project.als"):
            request = {"action": "download", "recording": self.take.name, "file": name, "version": ""}
            with self.subTest(name=name), self.assertRaises(ValueError):
                appliance.selected_file(self.root, request)


if __name__ == "__main__":
    unittest.main()
