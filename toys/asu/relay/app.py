#!/usr/bin/env python3
"""ASU-compatible relay backed by GitHub Actions ImageBuilder builds.

This is a small interim service for a device that is not yet available on the
official ImmortalWrt ASU server. It implements the subset of the ASU API used
by luci-app-attendedsysupgrade and owut:

  GET  /api/v1/overview
  GET  /api/v1/revision/{version}/{target}
  POST /api/v1/build
  GET  /api/v1/build/{request_hash}
  GET  /store/{bin_dir}/{filename}
  POST /internal/run/{request_hash}

The actual image build runs in the `asu-build` GitHub Actions workflow. The
relay validates the request, dispatches the workflow, polls the run and serves
the artifact. It is intentionally small enough to run on a low-spec server
behind nginx or Cloudflare Tunnel.
"""

from __future__ import annotations

import hashlib
import io
import json
import os
import re
import sqlite3
import time
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import httpx
from fastapi import APIRouter, FastAPI, Form, Header, HTTPException
from fastapi.responses import FileResponse, JSONResponse
from pydantic import BaseModel, Field

ROOT = Path(__file__).resolve().parent
STORE_DIR = Path(os.getenv("ASU_STORE_DIR", ROOT / "store")).resolve()
DB_PATH = Path(os.getenv("ASU_DB_PATH", ROOT / "asu-relay.db")).resolve()

GITHUB_API = os.getenv("GITHUB_API_URL", "https://api.github.com").rstrip("/")
GITHUB_REPO = os.getenv("GITHUB_REPOSITORY", "").strip()
GITHUB_TOKEN = os.getenv("GITHUB_TOKEN", "").strip()

OFFICIAL_ASU = os.getenv("ASU_OFFICIAL_SERVER", "https://sysupgrade.kyarucloud.moe").rstrip("/")
UPSTREAM = os.getenv("ASU_UPSTREAM", "https://downloads.immortalwrt.org").rstrip("/")

ALLOWED_PROFILE = os.getenv("ASU_ALLOWED_PROFILE", "hinlink_h29k").strip()
ALLOWED_TARGET = os.getenv("ASU_ALLOWED_TARGET", "rockchip/armv8").strip()
VERSION_PATTERN = os.getenv("ASU_VERSION_PATTERN", r"^25\.12\.\d+$")
MAX_PACKAGES = int(os.getenv("ASU_MAX_PACKAGES", "200"))
MAX_DEFAULTS = int(os.getenv("ASU_MAX_DEFAULTS", "4096"))
DEFAULT_VERSION = os.getenv("ASU_DEFAULT_VERSION", "25.12.2").strip()
FALLBACK_REVISION = os.getenv("ASU_REVISION", "r38135-0c4cd0f9920a").strip()
ACCESS_TOKEN = os.getenv("ASU_ACCESS_TOKEN", "").strip()

PACKAGE_RE = re.compile(r"^[A-Za-z0-9+._,~-]+$")
VERSION_RE = re.compile(VERSION_PATTERN)

_versions_cache: tuple[float, list[str]] = (0.0, [])
VERSIONS_TTL = 300


class BuildRequest(BaseModel):
    distro: str = "openwrt"
    version: str
    version_code: str = ""
    target: str
    profile: str
    packages: list[str] = Field(default_factory=list)
    packages_versions: dict[str, str] = Field(default_factory=dict)
    diff_packages: bool = False
    defaults: str | None = None
    rootfs_size_mb: int | None = None
    filesystem: str | None = None
    repositories: dict[str, str] = Field(default_factory=dict)
    repositories_mode: str = "replace"
    repository_keys: list[str] = Field(default_factory=list)
    client: str | None = None

    model_config = {"extra": "allow"}


def _db() -> sqlite3.Connection:
    DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(DB_PATH, timeout=30)
    conn.row_factory = sqlite3.Row
    return conn


def init_db() -> None:
    with _db() as conn:
        conn.execute(
            """
            CREATE TABLE IF NOT EXISTS jobs (
                request_hash TEXT PRIMARY KEY,
                status TEXT NOT NULL,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                run_id TEXT,
                payload TEXT,
                result TEXT,
                error TEXT
            )
            """
        )


def get_job(request_hash: str) -> dict[str, Any] | None:
    conn = _db()
    try:
        row = conn.execute(
            "SELECT * FROM jobs WHERE request_hash = ?", (request_hash,)
        ).fetchone()
        return dict(row) if row else None
    finally:
        conn.close()


def put_job(request_hash: str, **fields: Any) -> None:
    now = time.time()
    conn = _db()
    try:
        existing = conn.execute(
            "SELECT 1 FROM jobs WHERE request_hash = ?", (request_hash,)
        ).fetchone()
        if existing:
            fields["updated_at"] = now
            assignments = ", ".join(f"{key} = ?" for key in fields)
            conn.execute(
                f"UPDATE jobs SET {assignments} WHERE request_hash = ?",
                (*fields.values(), request_hash),
            )
        else:
            fields.setdefault("status", "queued")
            fields.setdefault("created_at", now)
            fields.setdefault("updated_at", now)
            keys = ", ".join(fields)
            marks = ", ".join("?" for _ in fields)
            conn.execute(
                f"INSERT INTO jobs ({keys}, request_hash) VALUES ({marks}, ?)",
                (*fields.values(), request_hash),
            )
        conn.commit()
    finally:
        conn.close()


def queue_position() -> int:
    conn = _db()
    try:
        row = conn.execute(
            "SELECT COUNT(*) AS n FROM jobs WHERE status IN ('queued', 'building')"
        ).fetchone()
        return int(row["n"]) if row else 0
    finally:
        conn.close()


def gh_headers() -> dict[str, str]:
    if not GITHUB_TOKEN or not GITHUB_REPO:
        raise HTTPException(
            status_code=503,
            detail="relay is not configured with GITHUB_TOKEN/GITHUB_REPOSITORY",
        )
    return {
        "Authorization": f"Bearer {GITHUB_TOKEN}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }


def release_versions() -> list[str]:
    """Return published firmware versions, newest first.

    The ASU client only offers versions listed by ``overview``. Reading our
    GitHub releases keeps the relay in sync with ``prepare`` workflow builds,
    so a version bump becomes visible without editing relay configuration.
    """
    global _versions_cache
    now = time.monotonic()
    cached_at, cached = _versions_cache
    if cached and now - cached_at < VERSIONS_TTL:
        return cached
    if not GITHUB_TOKEN or not GITHUB_REPO:
        return [DEFAULT_VERSION]

    try:
        with httpx.Client(timeout=15) as client:
            response = client.get(
                f"{GITHUB_API}/repos/{GITHUB_REPO}/releases",
                headers=gh_headers(),
                params={"per_page": 30},
            )
        if response.status_code >= 300:
            return cached or [DEFAULT_VERSION]
        releases = response.json()
        if not isinstance(releases, list):
            return cached or [DEFAULT_VERSION]
        versions = []
        for release in releases:
            if not isinstance(release, dict) or release.get("draft"):
                continue
            tag = str(release.get("tag_name", ""))
            version = tag[1:] if tag.startswith("v") else tag
            if VERSION_RE.fullmatch(version):
                versions.append(version)
        versions = sorted(
            set(versions),
            key=lambda v: [int(p) for p in v.split(".")],
            reverse=True,
        )
        if versions:
            _versions_cache = (now, versions)
            return versions
    except httpx.HTTPError:
        pass
    return cached or [DEFAULT_VERSION]


def validate(req: BuildRequest) -> None:
    if req.profile != ALLOWED_PROFILE:
        raise HTTPException(400, f"unsupported profile: {req.profile}")
    if req.target != ALLOWED_TARGET:
        raise HTTPException(400, f"unsupported target: {req.target}")
    if not VERSION_RE.fullmatch(req.version):
        raise HTTPException(400, f"unsupported version: {req.version}")
    if req.repositories or req.repository_keys:
        raise HTTPException(400, "external repositories are not allowed")
    if len(req.packages) > MAX_PACKAGES:
        raise HTTPException(400, "too many packages")
    for pkg in req.packages:
        if not PACKAGE_RE.fullmatch(pkg):
            raise HTTPException(400, f"invalid package name: {pkg}")
    if req.defaults and len(req.defaults) > MAX_DEFAULTS:
        raise HTTPException(400, "defaults script is too large")
    if req.rootfs_size_mb is not None and not 1 <= req.rootfs_size_mb <= 2048:
        raise HTTPException(400, "invalid rootfs_size_mb")
    if req.filesystem and req.filesystem not in ("squashfs", "ext4"):
        raise HTTPException(400, "unsupported filesystem")


def request_hash(req: BuildRequest) -> str:
    data = req.model_dump()
    data.pop("client", None)
    data.pop("version_code", None)
    canonical = json.dumps(data, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canonical.encode()).hexdigest()


def dispatch(req: BuildRequest, digest: str) -> None:
    payload = {
        "request_hash": digest,
        "version": req.version,
        "version_code": req.version_code,
        "target": req.target,
        "profile": req.profile,
        "packages": req.packages,
        "packages_versions": req.packages_versions,
        "diff_packages": req.diff_packages,
        "defaults": req.defaults or "",
        "rootfs_size_mb": req.rootfs_size_mb,
        "filesystem": req.filesystem,
        "client": req.client,
    }
    with httpx.Client(timeout=30) as client:
        response = client.post(
            f"{GITHUB_API}/repos/{GITHUB_REPO}/dispatches",
            headers=gh_headers(),
            json={"event_type": "asu-build", "client_payload": payload},
        )
        if response.status_code >= 300:
            raise HTTPException(
                502,
                f"GitHub dispatch failed: {response.status_code} {response.text[:300]}",
            )


def run_status(run_id: str) -> dict[str, Any]:
    with httpx.Client(timeout=30) as client:
        response = client.get(
            f"{GITHUB_API}/repos/{GITHUB_REPO}/actions/runs/{run_id}",
            headers=gh_headers(),
        )
        if response.status_code >= 300:
            raise HTTPException(502, "failed to query GitHub Actions run")
        return response.json()


def find_artifact(run_id: str, name: str) -> dict[str, Any] | None:
    with httpx.Client(timeout=30) as client:
        response = client.get(
            f"{GITHUB_API}/repos/{GITHUB_REPO}/actions/runs/{run_id}/artifacts",
            headers=gh_headers(),
        )
        if response.status_code >= 300:
            return None
        for item in response.json().get("artifacts", []):
            if item.get("name") == name and not item.get("expired"):
                return item
    return None


def download_artifact(item: dict[str, Any]) -> bytes:
    url = item.get("archive_download_url")
    if not url:
        raise HTTPException(502, "artifact has no download URL")
    with httpx.Client(timeout=120, follow_redirects=True) as client:
        response = client.get(url, headers=gh_headers())
        if response.status_code >= 300:
            raise HTTPException(502, "failed to download artifact")
        return response.content


def finalize(digest: str, run_id: str) -> dict[str, Any]:
    artifact = find_artifact(run_id, f"asu-{digest}")
    if not artifact:
        raise HTTPException(404, "build artifact is not ready yet")

    blob = download_artifact(artifact)
    target = STORE_DIR / digest
    target.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(io.BytesIO(blob)) as archive:
        for member in archive.namelist():
            if member.endswith("/"):
                continue
            name = Path(member).name
            if not name or name.startswith("."):
                continue
            (target / name).write_bytes(archive.read(member))

    result_path = target / "asu-result.json"
    if not result_path.is_file():
        raise HTTPException(502, "asu-result.json missing from artifact")
    result = json.loads(result_path.read_text(encoding="utf-8"))
    result["bin_dir"] = digest
    put_job(
        digest,
        status="done",
        result=json.dumps(result),
        error=None,
    )
    return result


# ---------------------------------------------------------------------------
# API
# ---------------------------------------------------------------------------

app = FastAPI(title="ImmortalWrt H29K ASU relay")
router = APIRouter()


@router.get("/healthz")
def healthz() -> dict[str, Any]:
    return {"ok": True, "repo": GITHUB_REPO or None}


@router.get("/api/v1/overview")
def overview() -> dict[str, Any]:
    versions = release_versions()
    branches: dict[str, dict[str, Any]] = {}
    for version in versions:
        branch = ".".join(version.split(".")[:2])
        entry = branches.setdefault(
            branch,
            {
                "name": branch,
                "versions": [],
                "targets": {ALLOWED_TARGET: ALLOWED_TARGET},
                "package_changes": [],
            },
        )
        entry["versions"].append(version)
    return {
        "latest": versions,
        "branches": branches,
        "upstream_url": UPSTREAM,
        "server": {
            "version": "asu-relay",
            "contact": "",
            "allow_defaults": False,
            "repository_allow_list": [],
            "max_custom_rootfs_size_mb": 1024,
            "max_defaults_length": MAX_DEFAULTS,
        },
    }


@router.get("/api/v1/revision/{version}/{target:path}")
def revision(version: str, target: str) -> dict[str, Any]:
    try:
        with httpx.Client(timeout=10) as client:
            response = client.get(
                f"{OFFICIAL_ASU}/api/v1/revision/{version}/{target}"
            )
            if response.status_code == 200:
                return response.json()
    except httpx.HTTPError:
        pass
    return {"revision": FALLBACK_REVISION}


@router.post("/api/v1/build")
def create_build(req: BuildRequest) -> JSONResponse:
    validate(req)
    digest = request_hash(req)

    job = get_job(digest)
    if job and job["status"] == "done" and job["result"]:
        return JSONResponse(json.loads(job["result"]))
    if job and job["status"] in ("queued", "building"):
        return JSONResponse(
            status_code=202,
            content={
                "request_hash": digest,
                "queue_position": queue_position(),
                "imagebuilder_status": "init" if job["status"] == "queued" else "building_image",
            },
        )

    put_job(
        digest,
        status="queued",
        payload=json.dumps(req.model_dump()),
        result=None,
        error=None,
        run_id=None,
    )
    try:
        dispatch(req, digest)
    except HTTPException as exc:
        put_job(digest, status="failed", error=str(exc.detail))
        raise

    return JSONResponse(
        status_code=202,
        content={
            "request_hash": digest,
            "queue_position": queue_position(),
            "imagebuilder_status": "init",
        },
    )


@router.get("/api/v1/build/{digest}")
def build_status(digest: str) -> JSONResponse:
    job = get_job(digest)
    if not job:
        raise HTTPException(404, "unknown build request")
    if job["status"] == "done" and job["result"]:
        return JSONResponse(json.loads(job["result"]))
    if job["status"] == "failed":
        raise HTTPException(500, job.get("error") or "build failed")

    run_id = job.get("run_id")
    if not run_id:
        return JSONResponse(
            status_code=202,
            content={
                "request_hash": digest,
                "queue_position": queue_position(),
                "imagebuilder_status": "init",
            },
        )

    info = run_status(run_id)
    status = info.get("status")
    conclusion = info.get("conclusion")

    if status == "completed":
        if conclusion == "success":
            result = finalize(digest, run_id)
            return JSONResponse(result)
        put_job(digest, status="failed", error=f"workflow {conclusion}")
        raise HTTPException(500, f"build failed: {conclusion}")

    return JSONResponse(
        status_code=202,
        content={
            "request_hash": digest,
            "queue_position": queue_position(),
            "imagebuilder_status": "building_image" if status == "in_progress" else "init",
        },
    )


@router.post("/internal/run/{digest}")
def register_run(
    digest: str,
    run_id: str = Form(...),
    x_relay_token: str | None = Header(default=None, alias="X-Relay-Token"),
) -> dict[str, Any]:
    if ACCESS_TOKEN and x_relay_token != ACCESS_TOKEN:
        raise HTTPException(403, "invalid relay token")
    if not get_job(digest):
        raise HTTPException(404, "unknown build request")
    put_job(digest, status="building", run_id=run_id)
    return {"ok": True, "request_hash": digest, "run_id": run_id}


@router.get("/store/{bin_dir}/{filename}")
def store(bin_dir: str, filename: str) -> FileResponse:
    base = STORE_DIR.resolve()
    path = (base / bin_dir / filename).resolve()
    if base not in path.parents or not path.is_file():
        raise HTTPException(404, "not found")
    return FileResponse(path, media_type="application/octet-stream", filename=path.name)


@router.api_route("/api/v1/{path:path}", methods=["GET"])
def proxy_api(path: str) -> JSONResponse:
    """Proxy metadata endpoints not implemented locally to the official ASU."""
    try:
        with httpx.Client(timeout=15) as client:
            response = client.get(f"{OFFICIAL_ASU}/api/v1/{path}")
            if response.status_code == 200:
                return JSONResponse(response.json())
    except httpx.HTTPError:
        pass
    raise HTTPException(404, "not found")


if ACCESS_TOKEN and not re.fullmatch(r"[A-Za-z0-9_-]+", ACCESS_TOKEN):
    raise SystemExit("ASU_ACCESS_TOKEN must contain only letters, digits, _ and -")

PREFIX = f"/t/{ACCESS_TOKEN}" if ACCESS_TOKEN else ""
app.include_router(router, prefix=PREFIX)
init_db()

if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=int(os.getenv("PORT", "8000")))
