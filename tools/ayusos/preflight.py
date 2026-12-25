#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Read-only graphical preflight. Never install, repair or acknowledge news."""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

FEED = "https://archlinux.org/feeds/news/"
DOCTOR = "/usr/lib/ayusos-control-center/doctor.py"
MAX_XML = 1024 * 1024
MAX_REVIEW = 4096
MAX_MESSAGE = 1400
MIN_CACHE = 1024 ** 3
SAFE_HOSTS = ("archlinux.org", "www.archlinux.org")
CONTROLS = re.compile(r"[\x00-\x1f\x7f-\x9f]")


def clean_message(text: str) -> str:
    return CONTROLS.sub(" ", text).strip()[:MAX_MESSAGE]


def gate(state: str, message: str = "", **extra) -> dict:
    return {"state": state, "message": clean_message(message), **extra}


def official_url(url: str, article=False) -> bool:
    try:
        p = urllib.parse.urlsplit(url)
        return bool(
            p.scheme == "https" and p.hostname in SAFE_HOSTS
            and p.port in (None, 443) and p.username is None and p.password is None
            and not p.fragment and not p.query
            and (p.path.startswith("/news/") and p.path != "/news/" if article
                 else p.path.rstrip("/") == "/feeds/news")
        )
    except ValueError:
        return False


class OfficialRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not official_url(newurl):
            raise ValueError("unexpected news redirect")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch_news() -> bytes:
    opener = urllib.request.build_opener(OfficialRedirect)
    request = urllib.request.Request(FEED, headers={"User-Agent": "AyusOS Software",
                                                   "Accept": "application/rss+xml, application/xml, text/xml"})
    with opener.open(request, timeout=15) as response:
        if not official_url(response.geturl()):
            raise ValueError("unexpected news origin")
        data = response.read(MAX_XML + 1)
    if len(data) > MAX_XML:
        raise ValueError("news feed too large")
    return data


def parse_news(data: bytes) -> dict:
    if not data or len(data) > MAX_XML or re.search(br"<!\s*(?:DOCTYPE|ENTITY)\b", data, re.I):
        raise ValueError("unsupported news feed")
    # Arch publishes an UTF-8 RSS feed; reject alternate XML encodings before
    # parsing to ensure the entity/DTD check above is not bypassed.
    data.decode("utf-8", "strict")
    if b"\x00" in data:
        raise ValueError("invalid feed encoding")
    root = ET.fromstring(data)
    if root.tag != "rss":
        raise ValueError("not RSS")
    channel = root.find("channel")
    if channel is None or channel.findtext("title", "").strip() != "Arch Linux: Recent news updates":
        raise ValueError("unexpected feed identity")
    item = channel.find("item")
    if item is None:
        raise ValueError("no news items")
    title = item.findtext("title", "").strip()
    url = item.findtext("link", "").strip()
    published = item.findtext("pubDate", "").strip()
    description = item.findtext("description", "").strip()
    if (not title or len(title) > 512 or CONTROLS.search(title) or not official_url(url, article=True)
            or not published or len(published) > 128 or CONTROLS.search(published) or not description):
        raise ValueError("incomplete news item")
    # Digest covers the complete article metadata/body rather than just its title.
    digest = hashlib.sha256(json.dumps([title, url, published, description],
                                       ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()
    return {"title": title, "url": url, "published": published, "digest": digest}


def read_reviewed(directory: Path, filename: str) -> str:
    """Only trust a small regular file belonging to this user; never follow links."""
    root = fd = None
    try:
        root = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
        if os.fstat(root).st_uid != os.getuid():
            return ""
        fd = os.open(filename, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=root)
        entry = os.fstat(fd)
        if not stat.S_ISREG(entry.st_mode) or entry.st_uid != os.getuid() or entry.st_size > MAX_REVIEW:
            return ""
        with os.fdopen(fd, "rb", closefd=False) as handle:
            data = handle.read(MAX_REVIEW + 1)
        if len(data) > MAX_REVIEW:
            return ""
        return data.decode("utf-8", "strict").strip()
    except (OSError, UnicodeError):
        return ""
    finally:
        if fd is not None:
            os.close(fd)
        if root is not None:
            os.close(root)


def news_check(directory: Path, fetch=fetch_news) -> dict:
    try:
        news = parse_news(fetch())
    except (OSError, ValueError, UnicodeError, ET.ParseError):
        return gate("failed", "No se pudieron comprobar las noticias oficiales de Arch.")
    reviewed = read_reviewed(directory, "ayus_news_reviewed_v2")
    if reviewed == news["digest"]:
        return gate("clear", **news)
    # Older AyusOS Update records only the last headline. It is included as a
    # hint, not a bypass for the future native engine's exact article review.
    previous = read_reviewed(directory, "ayus_news_reviewed")
    return gate("attention", "Hay una noticia oficial pendiente de confirmar.", **news,
                legacy_reviewed=previous == news["title"])


def query(args, timeout=120):
    return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                          errors="replace", timeout=timeout, check=False,
                          env={**os.environ, "LC_ALL": "C", "PATH": "/usr/bin"})


def doctor_check(run=query) -> dict:
    try:
        result = run(["/usr/bin/python3", "-I", DOCTOR, "check"])
    except (OSError, subprocess.SubprocessError):
        return gate("failed", "No se pudo completar AyusOS Doctor.")
    if result.returncode != 0:
        return gate("failed", result.stderr or result.stdout or "AyusOS Doctor no pudo verificar el equipo.")
    return gate("clear", "AyusOS Doctor ha validado las comprobaciones previas.")


def cache_check(run=query, disk_usage=shutil.disk_usage) -> dict:
    try:
        result = run(["/usr/bin/pacman-conf", "CacheDir"], timeout=10)
        if result.returncode:
            raise ValueError("pacman-conf")
        paths = result.stdout.splitlines()
        if not paths or not paths[0].startswith("/") or CONTROLS.search(paths[0]):
            raise ValueError("cache path")
        free = disk_usage(paths[0]).free
        if free < MIN_CACHE:
            return gate("failed", "Se necesita al menos 1 GiB libre en la caché de descargas.")
        return gate("clear", "Espacio disponible en la caché.", free_bytes=free)
    except (OSError, ValueError, subprocess.SubprocessError):
        return gate("failed", "No se pudo comprobar el espacio de la caché.")


def repository_plan(run=query) -> dict:
    """Verify the machine-readable libalpm preview; never execute its contents."""
    try:
        result = run(["/usr/bin/ayusos-software-plan"], timeout=270)
        if result.returncode or len(result.stdout) > 8 * 1024 * 1024:
            raise ValueError("preview incomplete")
        report = json.loads(result.stdout)
        if not isinstance(report, dict) or report.get("protocol") != 1 or report.get("state") != "ready":
            raise ValueError("invalid preview")
        plan = report.get("plan")
        identity = report.get("id")
        if (not isinstance(plan, list) or len(plan) != 6 or plan[0] != 1
                or not isinstance(identity, str) or not re.fullmatch(r"[a-f0-9]{64}", identity)
                or not isinstance(report.get("needs_attention"), bool)
                or not all(isinstance(digest, str) and re.fullmatch(r"[a-f0-9]{64}", digest)
                           for digest in plan[1:3])
                or type(plan[5]) is not int or not 0 <= plan[5] < 2**32):
            raise ValueError("invalid plan identity")
        for group in plan[3:5]:
            if not isinstance(group, list) or len(group) > 20000:
                raise ValueError("invalid plan rows")
            for row in group:
                if (not isinstance(row, list) or len(row) != 6
                        or not all(isinstance(field, str) and len(field) <= 256
                                   and not CONTROLS.search(field) for field in row)):
                    raise ValueError("invalid plan row")
        canonical = json.dumps(plan, ensure_ascii=False, separators=(",", ":")).encode()
        if hashlib.sha256(canonical).hexdigest() != identity:
            raise ValueError("preview identity mismatch")
        if (bool(plan[4] or plan[5]) != report["needs_attention"]):
            raise ValueError("unreported special changes")
        return gate("attention" if report["needs_attention"] else "clear",
                    "Propuesta completa de paquetes del sistema.",
                    id=identity, plan=plan, additions=len(plan[3]), removals=len(plan[4]),
                    native_config_attention=report.get("native_config_attention", []))
    except (OSError, ValueError, UnicodeError, subprocess.SubprocessError, TypeError):
        return gate("failed", "No se pudo preparar una propuesta completa de los paquetes del sistema.")


def flatpak_plan(run=query, installed=Path("/usr/bin/flatpak").is_file) -> dict:
    """Read the typed libflatpak plan, including all user/system scopes."""
    if not installed():
        return gate("not_installed", "Flatpak no está instalado.", operations=0)
    try:
        result = run(["/usr/bin/ayusos-flatpak-plan"], timeout=180)
        if result.returncode or len(result.stdout) > 8 * 1024 * 1024:
            raise ValueError("Flatpak preview incomplete")
        report = json.loads(result.stdout)
        if not isinstance(report, dict) or report.get("protocol") != 1 or report.get("state") != "ready":
            raise ValueError("invalid Flatpak preview")
        scopes = report.get("scopes")
        if not isinstance(scopes, list) or not scopes or len(scopes) > 64:
            raise ValueError("invalid Flatpak scopes")
        seen = set()
        operations = 0
        attention = False
        for scope in scopes:
            if not isinstance(scope, dict):
                raise ValueError("invalid scope")
            plan, identity, name = (scope.get(key) for key in ("plan", "id", "scope"))
            if (not isinstance(name, str) or name in seen or
                    not re.fullmatch(r"user|system:[A-Za-z0-9_.-]{1,256}", name)
                    or not isinstance(identity, str) or not re.fullmatch(r"[a-f0-9]{64}", identity)
                    or not isinstance(plan, list) or len(plan) != 4 or plan[0] != 1 or plan[1] != name
                    or not isinstance(plan[2], str) or not re.fullmatch(r"[a-f0-9]{64}", plan[2])
                    or not isinstance(plan[3], list) or len(plan[3]) > 20000):
                raise ValueError("invalid Flatpak scope plan")
            seen.add(name)
            canonical = json.dumps(plan, ensure_ascii=False, separators=(",", ":")).encode()
            if hashlib.sha256(canonical).hexdigest() != identity:
                raise ValueError("Flatpak plan identity mismatch")
            scope_attention = False
            for row in plan[3]:
                if (not isinstance(row, list) or len(row) != 15 or row[0] != name
                        or not all(isinstance(v, str) and len(v) <= 1024 and not CONTROLS.search(v) for v in row[:11])
                        or not all(type(v) is bool for v in row[11:])):
                    raise ValueError("invalid Flatpak row")
                scope_attention |= row[13]
            if type(scope.get("needs_attention")) is not bool or scope_attention != scope["needs_attention"]:
                raise ValueError("Flatpak attention not reported")
            attention |= scope_attention
            operations += len(plan[3])
        if "user" not in seen or "system:default" not in seen or type(report.get("needs_attention")) is not bool or attention != report["needs_attention"]:
            raise ValueError("missing Flatpak scopes")
        return gate("attention" if attention else "clear", "Propuesta completa de aplicaciones Flatpak.",
                    operations=operations, scopes=scopes)
    except (OSError, ValueError, UnicodeError, subprocess.SubprocessError, TypeError):
        return gate("failed", "No se pudo preparar una propuesta completa de Flatpak.")


def preflight(directory: Path) -> dict:
    # Each query is read-only. Independent remote checks need not keep the
    # user waiting one after another, but no package plan runs after a failed
    # Doctor/cache check.
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(max_workers=4) as pool:
        doctor_future = pool.submit(doctor_check)
        cache_future = pool.submit(cache_check)
        news_future = pool.submit(news_check, directory)
        doctor, cache = doctor_future.result(), cache_future.result()
        if all(g["state"] == "clear" for g in (doctor, cache)):
            plan_future = pool.submit(repository_plan)
            flatpak_future = pool.submit(flatpak_plan)
            plan, flatpak = plan_future.result(), flatpak_future.result()
        else:
            plan, flatpak = gate("not_checked"), gate("not_checked")
        news = news_future.result()
    return {"protocol": 1, "doctor": doctor, "cache": cache,
            "arch_news": news, "repository_plan": plan, "flatpak_plan": flatpak}


def main():
    directory = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "arch-update"
    print(json.dumps(preflight(directory), ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main()
