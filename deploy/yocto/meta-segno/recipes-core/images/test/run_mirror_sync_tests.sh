#!/usr/bin/env bash
# Execute the release workflow's mirror sync step against a mirror that is
# current, late, stuck on the old version, already on a newer one, or missing
# the bundle its manifest names, with and without the token that triggers it.
set -euo pipefail
repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
python3 - "$repo/.github/workflows/appliance-release.yml" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import textwrap

workflow = Path(sys.argv[1]).read_text()
# Anchored at the end of the file: a step after this one would be skipped when
# the mirror is stuck.
match = re.search(
    r"^      - name: Trigger segno mirror sync\n(?:        .*\n)*?"
    r"        run: \|\n((?:          .*\n|\n)+)\Z",
    workflow, re.MULTILINE,
)
assert match, "mirror sync step not found, or no longer the last step"
step = textwrap.dedent(match.group(1))
version = "0.1.0-experimental.140"
payload = b"published bundle"
bundle = f"segno-appliance-{version}.raucb"

# curl serves $MIRROR/<file name>, and fails like `curl -f` when it is absent.
# Until the clock reaches $ARRIVES it serves the previous release's manifest.
CURL = """#!/bin/sh
echo "$*" >> "$CALLS"
for url; do :; done
case "$url" in */hooks/sync) echo ok; exit 0 ;; esac
name=${url##*/}
if [ "$name" = manifest.json ] && [ "$(cat "$CLOCK")" -lt "$ARRIVES" ]; then
  name=previous.json
fi
cat "$MIRROR/$name" 2>/dev/null || exit 22
"""
# Each call to `date` is a minute after the last, so the wait passes at once.
DATE = """#!/bin/sh
now=$(( $(cat "$CLOCK") + 60 ))
echo "$now" | tee "$CLOCK"
"""


def run(served_version, has_bundle, token="test-token", version=version,
        arrives_minute=0):
    with tempfile.TemporaryDirectory(prefix="segno-mirror-sync-") as temp:
        root = Path(temp)
        tools, mirror = root / "bin", root / "mirror"
        tools.mkdir()
        mirror.mkdir()
        for name, body in {"curl": CURL, "date": DATE,
                           "sleep": "#!/bin/sh\n"}.items():
            (tools / name).write_text(body)
            (tools / name).chmod(0o755)
        (root / "clock").write_text("0")
        (root / "calls").touch()
        (mirror / "manifest.json").write_text(json.dumps({
            "version": served_version, "bundle": bundle,
            "sha256": hashlib.sha256(payload).hexdigest(),
        }))
        (mirror / "previous.json").write_text(
            json.dumps({"version": "0.1.0-experimental.139"}))
        if has_bundle:
            (mirror / bundle).write_bytes(payload)
        env = dict(os.environ, PATH=f"{tools}:{os.environ['PATH']}",
                   MIRROR=str(mirror), CLOCK=str(root / "clock"),
                   ARRIVES=str(arrives_minute * 60),
                   CALLS=str(root / "calls"), SEGNO_SYNC_TOKEN=token,
                   SEGNO_SYNC_URL="https://segno.aquiles.dev/hooks/sync",
                   EXPECTED_VERSION=version, CHANNEL="experimental")
        # GitHub's default shell for a run step.
        result = subprocess.run(["bash", "-e", "-c", step], env=env,
                                capture_output=True, text=True, timeout=60)
        return result, (root / "calls").read_text()


result, _ = run(version, has_bundle=True)
assert result.returncode == 0, ("current", result.stdout, result.stderr)
assert "::error" not in result.stdout

for state, served, has_bundle in [
    ("stuck", "0.1.0-experimental.139", True),
    ("stuck, fewer digits", "0.1.0-experimental.99", True),
    ("manifest without its bundle", version, False),
]:
    result, _ = run(served, has_bundle)
    assert result.returncode != 0, (state, "reported as published")
    assert "::error" in result.stdout, (state, result.stdout)
    assert version in result.stdout.split("::error")[1], state

result, _ = run("1.0.0-rc.1", True, version="1.0.0")
assert result.returncode != 0, "a stuck release candidate passed as newer"

# A later run published first: the mirror is past this version, not stuck.
result, _ = run("0.1.0-experimental.141", True)
assert result.returncode == 0, ("superseded", result.stdout, result.stderr)
assert "::notice::" in result.stdout

# Without the token nothing is triggered, and the mirror's own poll has longer
# to bring the version. One that never arrives still fails.
result, calls = run("0.1.0-experimental.139", True, token="")
assert result.returncode != 0, "no token, stuck: reported as published"
assert "::warning::" in result.stdout and "::error" in result.stdout
assert "15 minutes" in result.stdout and "hooks/sync" not in calls

result, calls = run(version, True, token="", arrives_minute=10)
assert result.returncode == 0, ("no token, late", result.stdout, result.stderr)
assert "::error" not in result.stdout and "hooks/sync" not in calls

# With the token the limit is six minutes, so the same delay fails.
result, calls = run(version, True, arrives_minute=10)
assert result.returncode != 0, "token, late: waited longer than six minutes"
assert "6 minutes" in result.stdout and "hooks/sync" in calls
print("mirror sync: 9 behavior cases passed")
PY
