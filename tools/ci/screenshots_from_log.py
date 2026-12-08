"""Extracts the base64 screenshots that app.yml prints to the job log.

    gh api repos/OWNER/REPO/actions/jobs/JOB_ID/logs > job.log
    python3 -I tools/ci/screenshots_from_log.py job.log out_dir
"""
import base64
import os
import re
import sys

log, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
name, chunks = None, []
for raw in open(log, encoding="utf-8", errors="replace"):
    line = re.sub(r"^\S+Z ", "", raw.rstrip("\n"))   # drop the timestamp prefix
    if line.startswith("BEGIN-SHOT "):
        name, chunks = line.split(" ", 1)[1].strip(), []
    elif line.startswith("END-SHOT") and name:
        path = os.path.join(out, name + ".jpg")
        with open(path, "wb") as f:
            f.write(base64.b64decode("".join(chunks)))
        print(path)
        name = None
    elif name:
        chunks.append(line.strip())
