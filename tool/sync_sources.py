#!/usr/bin/env python3
"""Discover official Huangguo addresses without executing publisher JavaScript."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from collections import Counter
from io import BytesIO
import hashlib
import html
import ipaddress
import json
from pathlib import Path
import re
import subprocess
import urllib.parse
import urllib.request

RESOLVERS = (
    "https://huangguoai.com", "https://huangguoai.ai", "https://hgai16.com",
    "https://huangguoai.pages.dev", "https://huang-guo.pages.dev",
)
PATHS = ("/api/site/entries", "/api/site/go-home", "/publish.js", "/go-home/")
UA = "Mozilla/5.0 (compatible; GuomuSourceSync/1.0)"
MAX_BODY = 2 * 1024 * 1024


def normalize(value: str) -> str | None:
    value = html.unescape(value).strip().replace("\\/", "/")
    if not value or any(c in value for c in "{}<>"):
        return None
    if "://" not in value:
        value = "https://" + value.lstrip("/")
    try:
        uri = urllib.parse.urlsplit(value)
        host = (uri.hostname or "").lower().rstrip(".")
        if uri.scheme != "https" or uri.username or uri.password or uri.port not in (None, 443):
            return None
        if not re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?", host):
            return None
        if "." not in host or host.endswith((".local", ".internal", ".localhost", ".pages.dev")):
            return None
        if host in ("huangguoai.ai", "hgai16.com"):
            return None
        try:
            ipaddress.ip_address(host)
            return None  # Official entries are DNS names, never literal IPs.
        except ValueError:
            pass
        return "https://" + host
    except ValueError:
        return None


def _array(text: str, name: str) -> list[str]:
    match = re.search(r"\b(?:var|let|const)\s+" + re.escape(name) + r"\s*=\s*\[([\s\S]*?)\]", text)
    if not match:
        return []
    body = re.sub(r"//[^\n]*", "", match[1])
    return re.findall(r"['\"]([^'\"]+)['\"]", body)


def extract_sources(text: str) -> list[str]:
    """Only publisher responses feed this function; probes still gate inclusion."""
    text = html.unescape(text).replace("\\/", "/")
    candidates = re.findall(r"https://[a-zA-Z0-9.-]+", text)
    candidates += re.findall(r"['\"]([a-zA-Z0-9-]+\.[a-zA-Z0-9.-]+)/*['\"]", text)
    # The official publish.js builds newestUrls from these two arrays. Use a
    # stable subset rather than Math.random(), so identical input never churns.
    subdomains = _array(text, "subdomains")[:6]
    for root in _array(text, "urls")[:12]:
        candidates.append(f"https://{root.strip('/')}")
        for subdomain in subdomains:
            if re.fullmatch(r"[a-zA-Z0-9-]+", subdomain):
                candidates.append(f"https://{subdomain}.{root.strip('/')}")
    # Keep permanent/publication entries as fallbacks. Pages.dev domains are
    # filtered by normalize(), and every surviving address still has to pass
    # the content API probe below.
    for name in ("otherUrls", "foreverUrls"):
        candidates.extend(_array(text, name))
    return list(dict.fromkeys(source for item in candidates if (source := normalize(item))))


class PublicRedirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        parsed = urllib.parse.urlsplit(newurl)
        # Publication pages may redirect to another public DNS host.
        if parsed.scheme != "https" or not parsed.hostname or parsed.username:
            raise ValueError("untrusted redirect")
        try:
            ipaddress.ip_address(parsed.hostname)
        except ValueError:
            if parsed.hostname == "localhost" or parsed.hostname.endswith((".local", ".internal")):
                raise ValueError("local redirect")
        else:
            raise ValueError("literal IP redirect")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(url: str, *, body: dict | None = None, timeout: float = 8) -> str:
    headers = {"User-Agent": UA, "Accept": "application/json,text/plain,*/*"}
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        headers.update({"Content-Type": "application/json", "Referer": url.split("/api/")[0] + "/"})
    request = urllib.request.Request(url, data=data, headers=headers)
    with urllib.request.build_opener(PublicRedirects()).open(request, timeout=timeout) as response:
        data = response.read(MAX_BODY + 1)
        if len(data) > MAX_BODY:
            raise ValueError("response too large")
        return data.decode("utf-8")


def probe(source: str) -> bool:
    try:
        # Do not probe the retired edge envelope. The current nodes expose
        # the public content API directly, which is the same path the app uses.
        value = json.loads(fetch(source + "/api/home"))
        data = value.get("data") if isinstance(value, dict) else None
        return value.get("status") == 1 and isinstance(data, dict) and any(
            isinstance(data.get(key), list)
            for key in (
                "banners",
                "featured",
                "latest",
                "recommends",
                "sections",
                "categories",
                "cate_rec",
            )
        )
    except (OSError, ValueError, AttributeError):
        return False


def image_origin(value) -> str | None:
    if not isinstance(value, str) or not value.startswith("https://"):
        return None
    origin = normalize(value)
    if not origin or value.rstrip("/") != origin:
        return None
    if not re.fullmatch(r"https://(?:[a-z0-9-]+\.)+[a-z]{2,}", origin):
        return None
    return origin


def image_config(page: str) -> tuple[str, ...]:
    """Read only the official image configuration, never links or executable JS."""
    match = re.search(r"window\.__cloudfrontCompat\s*=\s*", page)
    if not match:
        return ()
    try:
        config, _ = json.JSONDecoder().raw_decode(page[match.end():])
        primary = image_origin(config.get("imageOrigin"))
    except (ValueError, AttributeError):
        return ()
    if not primary:
        return ()
    origins = [primary]
    match = re.search(r"""<script\b[^>]*\bid=["']crypto-image-config["'][^>]*>(.*?)</script>""",
                      page, re.S | re.I)
    if match:
        try:
            webp = json.loads(match[1]).get("cdn", {}).get("webp", {})
            backup = image_origin(webp.get("base"))
            if webp.get("enabled") is True and backup and backup != primary:
                origins.append(backup)
        except (ValueError, AttributeError):
            pass
    return tuple(origins)


def cover_samples(home: dict) -> list[str]:
    if not isinstance(home, dict) or home.get("status") != 1 or not isinstance(home.get("data"), dict):
        return []
    paths = []
    for section, field in (("featured", "cover"), ("latest", "cover"), ("banners", "image")):
        items = home["data"].get(section)
        if not isinstance(items, list):
            continue
        for item in items:
            path = item.get(field) if isinstance(item, dict) else None
            if isinstance(path, str) and re.fullmatch(r"/upload[\w-]*/[\w/-]+\.(?:jpe?g|png|webp|gif)", path, re.I):
                if path not in paths:
                    paths.append(path)
                    break
    return paths


def cover_digest(data: bytes) -> bytes:
    # Match the app's plain image and AES-CBC cover formats. An HTTP 200
    # can also contain an error page, a placeholder or a truncated file.
    from PIL import Image
    if not data.startswith((b"\xff\xd8", b"\x89PNG", b"GIF", b"RIFF")):
        if not data or len(data) % 16:
            raise ValueError("invalid cover length")
        data = subprocess.run(
            ["openssl", "enc", "-d", "-aes-128-cbc", "-K", b"f5d965df75336270".hex(),
             "-iv", b"97b60394abc2fbe1".hex()], input=data, capture_output=True,
            check=True, timeout=5,
        ).stdout
    with Image.open(BytesIO(data), formats=["JPEG", "PNG", "GIF", "WEBP"]) as image:
        if min(image.size) < 64 or image.width * image.height > 16_000_000:
            raise ValueError("invalid cover dimensions")
        image.load()
    return hashlib.sha256(data).digest()


def verify_images(origin: str, paths: list[str], source: str) -> bool:
    distinct = set()
    for path in paths[:3]:
        try:
            request = urllib.request.Request(origin + path, headers={"User-Agent": UA, "Referer": source + "/"})
            with urllib.request.build_opener(PublicRedirects()).open(request, timeout=7) as response:
                data = response.read(MAX_BODY + 1)
                if len(data) <= MAX_BODY:
                    distinct.add(cover_digest(data))
            if len(distinct) >= 2:
                return True
        except (OSError, ValueError, SyntaxError, subprocess.SubprocessError):
            continue
    return False


def discover_images(sources: list[str]) -> list[str]:
    def read_config(source):
        try:
            return image_config(fetch(source + "/"))
        except (ValueError, OSError):
            return ()

    # Two different content sites must agree before a new domain is published.
    candidates = list(dict.fromkeys(s for s in sources if image_origin(s)))[:6]
    with ThreadPoolExecutor(max_workers=4) as pool:
        configs = list(pool.map(read_config, candidates))
    counts = Counter(origins[0] for origins in configs if origins)
    if not counts or counts.most_common(1)[0][1] < 2:
        return []
    primary = counts.most_common(1)[0][0]
    matches = [(s, origins) for s, origins in zip(candidates, configs) if origins and origins[0] == primary]
    backups = Counter(o for _, origins in matches for o in origins[1:])
    origins = [primary] + [o for o, count in backups.most_common(1) if count >= 2]
    for source, _ in matches[:3]:
        try:
            paths = cover_samples(json.loads(fetch(source + "/api/home")))
        except (ValueError, OSError):
            continue
        if len(paths) < 2:
            continue
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda origin: verify_images(origin, paths, source), origins))
        if results[0]:
            return [origin for origin, passed in zip(origins, results) if passed]
    return []


def merge_manifest(previous: dict, verified: list[str], now: str, images: list[str] | None = None) -> dict:
    existing = list(dict.fromkeys(source for item in previous.get("sources", []) if isinstance(item, str) and (source := normalize(item))))
    additions = sorted(set(verified) - set(existing))
    updates = {}
    if additions:
        updates["sources"] = (additions + existing)[:24]
    if images:
        old = previous.get("image_origins", [])
        combined = list(dict.fromkeys(images + [s for s in old if image_origin(s)]))[:4]
        if combined != old:
            updates["image_origins"] = combined
    if not updates:
        return previous
    # A CI runner's failed check cannot prove an address fails in the user's
    # network. Keep prior sources as fallbacks rather than deleting them.
    return {**previous, "version": int(previous.get("version", 1)) + 1,
            "updated_at": now, **updates}


def sync(manifest: Path, report: Path, *, dry_run: bool = False) -> int:
    previous = json.loads(manifest.read_text())
    urls = [base + path for base in RESOLVERS for path in PATHS]
    candidates: set[str] = set()
    publishers: list[str] = []

    def discover(url):
        try:
            return url, extract_sources(fetch(url))
        except (OSError, ValueError):
            return url, []

    with ThreadPoolExecutor(max_workers=6) as pool:
        for url, discovered in pool.map(discover, urls):
            if discovered:
                publishers.append(url)
                candidates.update(discovered)
        ordered = sorted(candidates)[:60]
        healthy = [source for source, valid in zip(ordered, pool.map(probe, ordered)) if valid]
    now = datetime.now(timezone.utc).isoformat(timespec="seconds")
    seeds = previous.get("sources", [])
    images = discover_images(healthy[:3] + seeds[:3] + healthy[3:] + seeds[3:])
    updated = merge_manifest(previous, healthy, now, images)
    print(f"Verified image origins: {images}" if images else
          "::warning::No verified image CDN update, retaining previous configuration.")
    changed = updated != previous
    report.parent.mkdir(parents=True, exist_ok=True)
    report.write_text(json.dumps({"checked_at": now, "probe_path": "/api/home",
        "publishers": publishers, "candidate_count": len(candidates), "verified": healthy,
        "image_origins": images, "retained_previous_images": not images,
        "changed": changed, "retained_previous": not healthy}, ensure_ascii=False, indent=2) + "\n")
    if changed and not dry_run:
        temporary = manifest.with_suffix(".json.next")
        temporary.write_text(json.dumps(updated, ensure_ascii=False, indent=2) + "\n")
        temporary.replace(manifest)
    print(f"publishers={len(publishers)} candidates={len(candidates)} verified={len(healthy)} changed={changed}")
    if not healthy:
        print("No new source passed the content API check. Keeping the existing sources.")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=Path("assets/data/source_manifest.json"))
    parser.add_argument("--report", type=Path, default=Path(".tmp/source-sync-report.json"))
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    raise SystemExit(sync(args.manifest, args.report, dry_run=args.dry_run))
