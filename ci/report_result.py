#!/usr/bin/env python3
"""把最后一次构建的结果和日志写回仓库的 ci/last-build-log.txt，便于在会话里读取。"""
import base64
import json
import os
import sys
import urllib.error
import urllib.request

repo = os.environ.get("GITHUB_REPOSITORY", "")
token = os.environ.get("GH_TOKEN", "")
outcome = os.environ.get("BUILD_OUTCOME", "unknown")
run_url = os.environ.get("RUN_URL", "")
log_path = sys.argv[1] if len(sys.argv) > 1 else ""

log = ""
if log_path and os.path.exists(log_path):
    log = open(log_path, "rb").read()[-160000:].decode("utf-8", "replace")

content = f"outcome: {outcome}\nrun: {run_url}\n\n{log}".encode("utf-8")
api = f"https://api.github.com/repos/{repo}/contents/ci/last-build-log.txt"
hdrs = {
    "Authorization": f"Bearer {token}",
    "Accept": "application/vnd.github+json",
    "User-Agent": "packagehub-ci",
}

sha = None
try:
    req = urllib.request.Request(api + "?ref=main", headers=hdrs)
    with urllib.request.urlopen(req) as r:
        sha = json.load(r)["sha"]
except Exception:
    pass

body = {
    "message": f"ci: build log ({outcome})",
    "content": base64.b64encode(content).decode("ascii"),
    "branch": "main",
}
if sha:
    body["sha"] = sha

req = urllib.request.Request(api, data=json.dumps(body).encode("utf-8"), headers=hdrs, method="PUT")
try:
    with urllib.request.urlopen(req) as r:
        print("reported:", r.status)
except urllib.error.HTTPError as e:
    print("report failed:", e.code, e.read().decode("utf-8", "replace")[:500])
