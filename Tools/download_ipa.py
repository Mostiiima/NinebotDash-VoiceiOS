#!/usr/bin/env python3
# Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
# SPDX-License-Identifier: GPL-3.0-only
"""Download the newest IPA built by this repository's GitHub Actions run.

Needs no credentials: public-repository artifacts are downloadable with a plain request.
Requires GITHUB_TOKEN only if the repository is private.

Usage:
    python3 Tools/download_ipa.py                  # newest successful run
    python3 Tools/download_ipa.py --repo o/r       # override repository
    python3 Tools/download_ipa.py --out dist       # output directory
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
API = "https://api.github.com"


def request(url, token=None, accept="application/vnd.github+json", raw=False):
    req = urllib.request.Request(url)
    req.add_header("Accept", accept)
    req.add_header("User-Agent", "ninebotdash-ipa-downloader")
    if token:
        req.add_header("Authorization", "Bearer " + token)
    with urllib.request.urlopen(req, timeout=120) as resp:
        data = resp.read()
    return data if raw else json.loads(data)


def guess_repo():
    url = os.environ.get("GITHUB_REPOSITORY")
    if url:
        return url
    # Fall back to the git remote, if any.
    import subprocess

    try:
        out = subprocess.run(
            ["git", "remote", "get-url", "origin"],
            cwd=ROOT, capture_output=True, text=True, timeout=10,
        ).stdout.strip()
        if "github.com" in out:
            tail = out.split("github.com", 1)[1].lstrip(":/")
            return tail[:-4] if tail.endswith(".git") else tail
    except Exception:
        pass
    return "Mostiiima/NinebotDash-VoiceiOS"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", default=None, help="owner/repo (defaults to origin remote)")
    parser.add_argument("--out", default="dist", help="output directory")
    args = parser.parse_args()

    repo = args.repo or guess_repo()
    token = os.environ.get("GITHUB_TOKEN")
    out_dir = (ROOT / args.out) if not os.path.isabs(args.out) else Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)

    print(f"[ipa] repository: {repo}")
    runs = request(f"{API}/repos/{repo}/actions/runs?per_page=20", token)
    run = next(
        (r for r in runs.get("workflow_runs", [])
         if r.get("conclusion") == "success"),
        None,
    )
    if not run:
        print("[ipa] no successful run found", file=sys.stderr)
        return 1
    print(f"[ipa] run {run['id']} ({run['head_branch']} @ {run['head_sha'][:8]})")

    arts = request(f"{API}/repos/{repo}/actions/runs/{run['id']}/artifacts", token)
    artifact = next(
        (a for a in arts.get("artifacts", []) if "ipa" in a["name"].lower()),
        None,
    )
    if not artifact:
        print("[ipa] run has no IPA artifact", file=sys.stderr)
        return 1

    print(f"[ipa] downloading {artifact['name']} ({artifact['size_in_bytes']} bytes)")
    # GitHub requires authentication for artifact downloads even on public repositories.
    if not token:
        print(
            "\n[ipa] 需要凭据：GitHub 对 artifact 下载强制要求认证（公开仓库亦然）。\n"
            "      设置一个带 Actions: read 权限的 token 后重试：\n\n"
            "        export GITHUB_TOKEN=<your_pat>\n"
            "        python3 Tools/download_ipa.py\n\n"
            f"      或直接在浏览器下载：{run['html_url']}\n",
            file=sys.stderr,
        )
        return 2
    try:
        blob = request(
            f"{API}/repos/{repo}/actions/artifacts/{artifact['id']}/zip",
            token,
            accept="application/vnd.github+json",
            raw=True,
        )
    except urllib.error.HTTPError as exc:
        print(f"[ipa] artifact download failed: HTTP {exc.code}", file=sys.stderr)
        return 1
    zip_path = out_dir / (artifact["name"] + ".zip")
    zip_path.write_bytes(blob)

    with zipfile.ZipFile(zip_path) as zf:
        zf.extractall(out_dir)
        names = zf.namelist()
    zip_path.unlink()

    for name in names:
        target = out_dir / name
        if name.endswith(".ipa"):
            print(f"[ipa] wrote {target} ({target.stat().st_size} bytes)")
    print("[ipa] done")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
