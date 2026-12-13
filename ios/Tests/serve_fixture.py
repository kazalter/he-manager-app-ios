"""Run the HE backend with disposable media on loopback for the iOS UI tests."""
from datetime import datetime, timedelta
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from urllib.parse import urlparse, urlsplit
import wave

from PIL import Image
import uvicorn


WNACG_BASE = "https://wnacg.fixture.invalid"
ASMR_BASE = "https://asmr.fixture.invalid"
X_MEDIA_BASE = "https://pbs.twimg.fixture.invalid"
X_FIXTURE_COOKIE = "auth_token=fixture-x-token; ct0=fixture-ct0; twid=u%3D90001"
X_SLOW_TWEET_ID = "900099"
PAWCHIVE_USERNAME = "fixture-pawchive"
PAWCHIVE_PASSWORD = "fixture-pawchive-password"
PAWCHIVE_SESSION_COOKIE = "fixture-pawchive-session"
WNACG_ITEMS = {
    101: "Fixture WNACG in library",
    102: "Fixture WNACG download",
    103: "Fixture WNACG retry",
    104: "Fixture WNACG slow",
    105: "Fixture WNACG discarded",
    **{index: f"Fixture page entry {index}" for index in range(201, 229)},
}


def _pawchive_hash_path(seed_name: str, ext: str) -> str:
    digest = hashlib.sha256(seed_name.encode("utf-8")).hexdigest()
    return f"/{digest[:2]}/{digest[2:4]}/{digest}.{ext}"


class _FakePawchiveConnection:
    def close(self) -> None:
        pass


class _FakePawchiveResponse:
    will_close = True

    def __init__(self, status: int, body: bytes, headers: dict[str, str]):
        self.status = status
        self._buf = io.BytesIO(body)
        self._headers = {key.lower(): value for key, value in headers.items()}

    def getheader(self, name: str, default: str | None = None) -> str | None:
        return self._headers.get(name.lower(), default)

    def read(self, size: int = -1) -> bytes:
        return self._buf.read(size)

    def read1(self, size: int = -1) -> bytes:
        return self._buf.read(size)

    def isclosed(self) -> bool:
        return self._buf.closed

    def close(self) -> None:
        self._buf.close()


def _parse_single_range(range_header: str, total: int) -> tuple[int, int] | None:
    match = re.fullmatch(r"bytes=(\d*)-(\d*)", range_header.strip())
    if not match or total <= 0:
        return None
    start_str, end_str = match.groups()
    if not start_str and not end_str:
        return None
    if not start_str:
        suffix = int(end_str)
        if suffix <= 0:
            return None
        start = max(0, total - suffix)
        end = total - 1
    else:
        start = int(start_str)
        if start >= total:
            return None
        end = int(end_str) if end_str else total - 1
        end = min(end, total - 1)
    if start > end:
        return None
    return start, end


def install_x_upstreams(book, movie):
    from app.x_import import client as x_client, importer as x_importer, sync as x_sync

    photo_bytes = (book / "1.jpg").read_bytes()
    alt_photo_bytes = (book / "2.jpg").read_bytes()
    video_bytes = movie.read_bytes()
    retry_failed_once = False
    state_lock = threading.Lock()

    x_importer.TWEET_DELAY_SEC = 0.05
    x_importer.MEDIA_DELAY_SEC = 0.02
    x_sync.PAGE_DELAY_SEC = 0.05

    tweets = {
        "900001": x_client.TweetData(
            tweet_id="900001",
            author_screen_name="fixture_artist",
            author_name="Fixture Artist",
            posted_at="2026-11-28T10:00:00Z",
            full_text="Fixture X already imported photo",
            media=[
                x_client.TweetMedia(
                    media_index=0, media_type="photo",
                    url=f"{X_MEDIA_BASE}/900001/1.jpg", width=480, height=720,
                ),
            ],
        ),
        "900002": x_client.TweetData(
            tweet_id="900002",
            author_screen_name="fixture_artist",
            author_name="Fixture Artist",
            posted_at="2026-11-29T10:00:00Z",
            full_text="Fixture X pending photo and video #FixtureArt",
            media=[
                x_client.TweetMedia(
                    media_index=0, media_type="photo",
                    url=f"{X_MEDIA_BASE}/900002/1.jpg", width=480, height=720,
                ),
                x_client.TweetMedia(
                    media_index=1, media_type="video",
                    url=f"{X_MEDIA_BASE}/900002/2.mp4", width=320, height=240, duration_ms=2000,
                ),
            ],
        ),
        "900003": x_client.TweetData(
            tweet_id="900003",
            author_screen_name="fixture_retry",
            author_name="Fixture Retry",
            posted_at="2026-11-30T10:00:00Z",
            full_text="Fixture X retry photo",
            media=[
                x_client.TweetMedia(
                    media_index=0, media_type="photo",
                    url=f"{X_MEDIA_BASE}/900003/1.jpg", width=480, height=720,
                ),
            ],
        ),
        "900004": x_client.TweetData(
            tweet_id="900004",
            author_screen_name="fixture_text",
            author_name="Fixture Text",
            posted_at="2026-12-01T10:00:00Z",
            full_text="Fixture X skipped text-only post",
            media=[],
        ),
        "900005": x_client.TweetData(
            tweet_id="900005",
            author_screen_name="fixture_sync",
            author_name="Fixture Sync",
            posted_at="2026-12-01T12:00:00Z",
            full_text="Fixture X synced photo",
            media=[
                x_client.TweetMedia(
                    media_index=0, media_type="photo",
                    url=f"{X_MEDIA_BASE}/900005/1.jpg", width=480, height=720,
                ),
            ],
        ),
        "900006": x_client.TweetData(
            tweet_id="900006",
            author_screen_name="fixture_sync",
            author_name="Fixture Sync",
            posted_at="2026-12-01T14:00:00Z",
            full_text="Fixture X synced video",
            media=[
                x_client.TweetMedia(
                    media_index=0, media_type="video",
                    url=f"{X_MEDIA_BASE}/900006/1.mp4", width=320, height=240, duration_ms=2000,
                ),
            ],
        ),
        X_SLOW_TWEET_ID: x_client.TweetData(
            tweet_id=X_SLOW_TWEET_ID,
            author_screen_name="fixture_slow",
            author_name="Fixture Slow",
            posted_at="2026-12-02T09:00:00Z",
            full_text="Fixture X slow download",
            media=[
                x_client.TweetMedia(
                    media_index=0, media_type="photo",
                    url=f"{X_MEDIA_BASE}/{X_SLOW_TWEET_ID}/1.jpg", width=480, height=720,
                ),
            ],
        ),
    }

    likes_pages = {
        None: (
            [
                x_client.LikedTweet(
                    tweet_id="900005",
                    url="https://x.com/fixture_sync/status/900005",
                    author_screen_name="fixture_sync",
                    full_text="Fixture X synced photo",
                ),
                x_client.LikedTweet(
                    tweet_id="900002",
                    url="https://x.com/fixture_artist/status/900002",
                    author_screen_name="fixture_artist",
                    full_text="Fixture X pending photo and video #FixtureArt",
                ),
            ],
            "x-cursor-page-2",
        ),
        "x-cursor-page-2": (
            [
                x_client.LikedTweet(
                    tweet_id="900006",
                    url="https://x.com/fixture_sync/status/900006",
                    author_screen_name="fixture_sync",
                    full_text="Fixture X synced video",
                ),
                x_client.LikedTweet(
                    tweet_id="900001",
                    url="https://x.com/fixture_artist/status/900001",
                    author_screen_name="fixture_artist",
                    full_text="Fixture X already imported photo",
                ),
            ],
            None,
        ),
    }

    def fetch_likes_page(*, cookie, user_id, cursor=None, count=20, timeout=30):
        if not cookie or "invalid" in cookie.lower() or "expired" in cookie.lower():
            raise x_client.TweetUnavailable("Fixture X Cookie rejected")
        return likes_pages.get(cursor, ([], None))

    def fetch_tweet(tweet_id, *, cookie=None, timeout=20):
        if cookie and ("invalid" in cookie.lower() or "expired" in cookie.lower()):
            raise x_client.TweetUnavailable("Fixture X Cookie rejected")
        if tweet_id in tweets:
            return tweets[tweet_id]
        # Allow archive uploads with arbitrary tweet IDs to import cleanly in tests.
        return x_client.TweetData(
            tweet_id=str(tweet_id),
            author_screen_name="fixture_archive",
            author_name="Fixture Archive",
            posted_at="2026-12-02T10:00:00Z",
            full_text=f"Fixture X archived post {tweet_id}",
            media=[
                x_client.TweetMedia(
                    media_index=0, media_type="photo",
                    url=f"{X_MEDIA_BASE}/{tweet_id}/1.jpg", width=480, height=720,
                ),
            ],
        )

    def download_media(url, *, timeout=60, retries=2):
        nonlocal retry_failed_once
        path = urlparse(url).path
        if path.startswith("/900003/"):
            with state_lock:
                if not retry_failed_once:
                    retry_failed_once = True
                    raise x_client.TweetTransientError("Fixture X upstream failed once")
        if path.startswith(f"/{X_SLOW_TWEET_ID}/"):
            time.sleep(10)
        if path.endswith(".mp4"):
            return video_bytes, "video/mp4"
        if path.startswith("/900005/"):
            return alt_photo_bytes, "image/jpeg"
        return photo_bytes, "image/jpeg"

    x_client.fetch_likes_page = fetch_likes_page
    x_client.fetch_tweet = fetch_tweet
    x_client.download_media = download_media


def install_pawchive_upstreams(book, movie):
    from app.services.external.pawchive import client as paw_client

    pages = [(book / f"{idx}.jpg").read_bytes() for idx in range(1, 4)]
    video_bytes = movie.read_bytes()
    state_lock = threading.Lock()
    retry_failed_once = False

    creators_directory = [
        {
            "service": "fanbox",
            "id": "fixture-artist",
            "name": "Fixture Artist",
            "updated": 1764600000,
            "favorited": 1280,
        },
        {
            "service": "patreon",
            "id": "fixture-patreon",
            "name": "Fixture Patreon Studio",
            "updated": 1764500000,
            "favorited": 640,
        },
        {
            "service": "fantia",
            "id": "fixture-fantia",
            "name": "Fixture Fantia Creator",
            "updated": 1764400000,
            "favorited": 320,
        },
    ]
    creators_by_key = {(item["service"], item["id"]): item for item in creators_directory}
    account_favorites: list[tuple[str, str]] = [("fanbox", "fixture-artist")]

    blobs: dict[str, tuple[bytes, str]] = {}

    def register_blob(seed_name: str, ext: str, data: bytes, content_type: str) -> str:
        path = _pawchive_hash_path(seed_name, ext)
        blobs[path] = (data, content_type)
        return path

    p101_cover = register_blob("fanbox-101-cover", "jpg", pages[0], "image/jpeg")
    p101_page2 = register_blob("fanbox-101-page2", "jpg", pages[1], "image/jpeg")
    p101_clip = register_blob("fanbox-101-clip", "mp4", video_bytes, "video/mp4")
    p102_retry = register_blob("fanbox-102-retry", "jpg", pages[2], "image/jpeg")
    p103_zip = _pawchive_hash_path("fanbox-103-archive", "zip")
    p104_reel = register_blob("fanbox-104-reel", "mp4", video_bytes, "video/mp4")
    p201_art = register_blob("patreon-201-art", "jpg", pages[1], "image/jpeg")
    p301_art = register_blob("fantia-301-art", "jpg", pages[2], "image/jpeg")

    base_time = datetime(2026, 12, 1, 12, 0, 0)
    fanbox_posts = [
        {
            "id": "post-101",
            "user": "fixture-artist",
            "service": "fanbox",
            "title": "Fixture Pawchive mixed media",
            "published": base_time.isoformat(),
            "tags": ["illustration", "animation"],
            "file": {"name": "cover.jpg", "path": p101_cover},
            "attachments": [
                {"name": "page2.jpg", "path": p101_page2},
                {"name": "clip.mp4", "path": p101_clip},
            ],
        },
        {
            "id": "post-102",
            "user": "fixture-artist",
            "service": "fanbox",
            "title": "Fixture Pawchive retry gallery",
            "published": (base_time - timedelta(hours=1)).isoformat(),
            "tags": ["retry"],
            "file": {"name": "retry-1.jpg", "path": p102_retry},
            "attachments": [],
        },
        {
            "id": "post-103",
            "user": "fixture-artist",
            "service": "fanbox",
            "title": "Fixture Pawchive empty attachments",
            "published": (base_time - timedelta(hours=2)).isoformat(),
            "tags": ["notice"],
            "file": {},
            "attachments": [{"name": "archive.zip", "path": p103_zip}],
        },
        {
            "id": "post-104",
            "user": "fixture-artist",
            "service": "fanbox",
            "title": "Fixture Pawchive video only",
            "published": (base_time - timedelta(hours=3)).isoformat(),
            "tags": ["video"],
            "file": {},
            "attachments": [{"name": "reel.mp4", "path": p104_reel}],
        },
    ]
    # Add enough posts (total 52) so provider.list_posts produces a real signed
    # cursor for page 2 (PAGE_SIZE = 50).
    for index in range(105, 153):
        art_path = register_blob(f"fanbox-{index}", "jpg", pages[index % len(pages)], "image/jpeg")
        fanbox_posts.append({
            "id": f"post-{index}",
            "user": "fixture-artist",
            "service": "fanbox",
            "title": f"Fixture Pawchive gallery entry {index}",
            "published": (base_time - timedelta(hours=index - 100)).isoformat(),
            "tags": ["gallery"],
            "file": {"name": f"art-{index}.jpg", "path": art_path},
            "attachments": [
                {"name": f"gallery-{number:02}.jpg", "path": register_blob(
                    f"fanbox-{index}-gallery-{number}", "jpg", pages[number % len(pages)], "image/jpeg"
                )}
                for number in range(1, 38)
            ] if index == 152 else [],
        })

    patreon_posts = [
        {
            "id": "post-201",
            "user": "fixture-patreon",
            "service": "patreon",
            "title": "Fixture Patreon illustration",
            "published": (base_time - timedelta(days=1)).isoformat(),
            "tags": ["sketch"],
            "file": {"name": "patreon-art.jpg", "path": p201_art},
            "attachments": [],
        },
        {
            "id": "post-202",
            "user": "fixture-patreon",
            "service": "patreon",
            "title": "Fixture Patreon empty note",
            "published": (base_time - timedelta(days=2)).isoformat(),
            "tags": ["note"],
            "file": {},
            "attachments": [],
        },
    ]

    fantia_posts = [
        {
            "id": "post-301",
            "user": "fixture-fantia",
            "service": "fantia",
            "title": "Fixture Fantia pack",
            "published": (base_time - timedelta(days=3)).isoformat(),
            "tags": ["pack"],
            "file": {"name": "fantia-art.jpg", "path": p301_art},
            "attachments": [],
        },
    ]

    posts_by_creator = {
        ("fanbox", "fixture-artist"): fanbox_posts,
        ("patreon", "fixture-patreon"): patreon_posts,
        ("fantia", "fixture-fantia"): fantia_posts,
    }
    all_posts = fanbox_posts + patreon_posts + fantia_posts
    posts_by_key = {(p["service"], p["user"], p["id"]): p for p in all_posts}

    def get_creator_directory():
        return [dict(item) for item in creators_directory]

    def get_json(path: str, params: dict | None = None):
        params = params or {}
        if path == "/api/v1/posts":
            offset = int(params.get("o") or 0)
            query = str(params.get("q") or "").strip().lower()
            items = all_posts
            if query:
                items = [
                    p for p in items
                    if query in p["title"].lower()
                    or query in p["user"].lower()
                    or any(query in t.lower() for t in p.get("tags") or [])
                ]
            return [dict(p) for p in items[offset : offset + 50]]

        profile_match = re.fullmatch(r"/api/v1/([^/]+)/user/([^/]+)/profile", path)
        if profile_match:
            key = (profile_match.group(1), profile_match.group(2))
            creator = creators_by_key.get(key)
            if not creator:
                raise paw_client.PawchiveError("NOT_FOUND", "来源内容不存在", 404)
            return dict(creator)

        post_match = re.fullmatch(r"/api/v1/([^/]+)/user/([^/]+)/post/([^/]+)", path)
        if post_match:
            key = (post_match.group(1), post_match.group(2), post_match.group(3))
            post = posts_by_key.get(key)
            if not post:
                raise paw_client.PawchiveError("NOT_FOUND", "来源内容不存在", 404)
            return dict(post)

        creator_posts_match = re.fullmatch(r"/api/v1/([^/]+)/user/([^/]+)", path)
        if creator_posts_match:
            key = (creator_posts_match.group(1), creator_posts_match.group(2))
            if key not in creators_by_key:
                raise paw_client.PawchiveError("NOT_FOUND", "来源内容不存在", 404)
            offset = int(params.get("o") or 0)
            query = str(params.get("q") or "").strip().lower()
            tag = str(params.get("tag") or "").strip().lower()
            items = posts_by_creator.get(key, [])
            if query:
                items = [p for p in items if query in p["title"].lower()]
            if tag:
                items = [p for p in items if any(tag == t.lower() for t in p.get("tags") or [])]
            return [dict(p) for p in items[offset : offset + 50]]

        raise paw_client.PawchiveError("NOT_FOUND", "来源内容不存在", 404)

    def account_request(
        target: str,
        *,
        method: str = "GET",
        cookies: dict[str, str] | None = None,
        form: dict[str, str] | None = None,
        body_limit: int = paw_client.JSON_LIMIT,
        timeout: float = 20,
        budget: float | None = None,
    ):
        parsed = urlsplit(target)
        cookies = cookies or {}
        if parsed.path == "/account/login":
            if method == "GET":
                return 200, [("Set-Cookie", "csrf=fixture-csrf; Path=/")], b"<form></form>"
            if method == "POST":
                form = form or {}
                if form.get("username") == PAWCHIVE_USERNAME and form.get("password") == PAWCHIVE_PASSWORD:
                    return 302, [("Set-Cookie", f"session={PAWCHIVE_SESSION_COOKIE}; Path=/")], b""
                return 401, [], b""
        if parsed.path == "/account/logout" and method == "GET":
            return 200, [("Set-Cookie", "session=; Max-Age=0; Path=/")], b""
        if cookies.get("session") != PAWCHIVE_SESSION_COOKIE:
            return 401, [], b""
        if parsed.path == "/api/v1/account/favorites" and method == "GET":
            with state_lock:
                payload = [
                    {
                        "service": service,
                        "id": creator_id,
                        "name": creators_by_key.get((service, creator_id), {}).get("name", creator_id),
                        "updated": "2026-12-01T12:00:00Z",
                    }
                    for service, creator_id in account_favorites
                ]
            return 200, [("Content-Type", "application/json")], json.dumps(payload).encode("utf-8")
        fav_match = re.fullmatch(r"/api/v1/favorites/creator/([^/]+)/([^/]+)", parsed.path)
        if fav_match:
            key = (fav_match.group(1), fav_match.group(2))
            if key not in creators_by_key:
                return 404, [], b""
            with state_lock:
                if method == "POST":
                    if key not in account_favorites:
                        account_favorites.append(key)
                    return 200, [("Content-Type", "application/json")], b'{"ok":true}'
                if method == "DELETE":
                    if key in account_favorites:
                        account_favorites.remove(key)
                    return 200, [("Content-Type", "application/json")], b'{"ok":true}'
        return 404, [], b""

    def fake_request(host: str, target: str, *, range_header: str | None = None):
        art_match = re.fullmatch(r"/(icons|banners)/([^/]+)/([^/]+)", target)
        if host == paw_client.API_HOST and art_match:
            kind, service, creator_id = art_match.groups()
            if (service, creator_id) not in creators_by_key:
                return _FakePawchiveConnection(), _FakePawchiveResponse(404, b"", {})
            body = pages[0] if kind == "icons" else pages[1]
            return _FakePawchiveConnection(), _FakePawchiveResponse(
                200, body, {"Content-Type": "image/jpeg", "Content-Length": str(len(body))},
            )
        raise paw_client.PawchiveError("UPSTREAM_UNAVAILABLE", "Fixture blocked external Pawchive request", 502)

    def open_media(path: str, *, preview: bool = False, range_header: str | None = None, source_url: str | None = None):
        nonlocal retry_failed_once
        blob = blobs.get(path)
        if blob is None:
            raise paw_client.PawchiveError("NOT_FOUND", "来源内容不存在", 404)
        if path == p102_retry and not preview:
            with state_lock:
                if not retry_failed_once:
                    retry_failed_once = True
                    raise paw_client.PawchiveError("UPSTREAM_UNAVAILABLE", "Fixture Pawchive failed once", 502)
        body, content_type = blob
        if preview and content_type.startswith("video/"):
            body, content_type = pages[0], "image/jpeg"
        total = len(body)
        if range_header:
            parsed_range = _parse_single_range(range_header, total)
            if parsed_range is None:
                return _FakePawchiveConnection(), _FakePawchiveResponse(
                    416, b"", {"Content-Range": f"bytes */{total}"},
                )
            start, end = parsed_range
            chunk = body[start : end + 1]
            return _FakePawchiveConnection(), _FakePawchiveResponse(
                206,
                chunk,
                {
                    "Content-Type": content_type,
                    "Content-Length": str(len(chunk)),
                    "Content-Range": f"bytes {start}-{end}/{total}",
                    "Accept-Ranges": "bytes",
                },
            )
        return _FakePawchiveConnection(), _FakePawchiveResponse(
            200,
            body,
            {
                "Content-Type": content_type,
                "Content-Length": str(total),
                "Accept-Ranges": "bytes",
            },
        )

    paw_client.get_creator_directory = get_creator_directory
    paw_client.get_json = get_json
    paw_client.account_request = account_request
    paw_client._request = fake_request
    paw_client.open_media = open_media


def seed_x_import(db, models, root, picture):
    downloads_x = root / "downloads-x"
    downloads_x.mkdir(parents=True, exist_ok=True)
    base_time = datetime(2026, 12, 1, 10, 0, 0)
    source = models.XImportSource(
        id=1,
        name="Fixture X",
        cookie=X_FIXTURE_COOKIE,
        download_root_path=str(downloads_x),
        last_archive_name="fixture-archive.zip",
        last_archive_imported_at=base_time,
    )
    db.add(source)
    db.flush()

    imported_post = models.XPost(
        id=1,
        source_id=source.id,
        tweet_id="900001",
        url="https://x.com/fixture_artist/status/900001",
        author_screen_name="fixture_artist",
        author_name="Fixture Artist",
        posted_at=base_time - timedelta(days=3),
        full_text="Fixture X already imported photo",
        media_count=1,
        has_media=True,
        status="completed",
        completed_at=base_time,
        discovered_at=base_time - timedelta(minutes=30),
        archive_name="fixture-archive.zip",
    )
    pending_ok = models.XPost(
        id=2,
        source_id=source.id,
        tweet_id="900002",
        url="https://x.com/fixture_artist/status/900002",
        author_screen_name="fixture_artist",
        author_name="Fixture Artist",
        posted_at=base_time - timedelta(days=2),
        full_text="Fixture X pending photo and video #FixtureArt",
        media_count=0,
        has_media=False,
        status="pending",
        discovered_at=base_time - timedelta(minutes=20),
        archive_name="fixture-archive.zip",
    )
    pending_retry = models.XPost(
        id=3,
        source_id=source.id,
        tweet_id="900003",
        url="https://x.com/fixture_retry/status/900003",
        author_screen_name="fixture_retry",
        author_name="Fixture Retry",
        posted_at=base_time - timedelta(days=1),
        full_text="Fixture X retry photo",
        media_count=0,
        has_media=False,
        status="pending",
        discovered_at=base_time - timedelta(minutes=10),
        archive_name="fixture-archive.zip",
    )
    skipped_post = models.XPost(
        id=4,
        source_id=source.id,
        tweet_id="900004",
        url="https://x.com/fixture_text/status/900004",
        author_screen_name="fixture_text",
        author_name="Fixture Text",
        posted_at=base_time,
        full_text="Fixture X skipped text-only post",
        media_count=0,
        has_media=False,
        status="skipped",
        error_message="无媒体",
        completed_at=base_time,
        discovered_at=base_time,
        archive_name="fixture-archive.zip",
    )
    db.add_all([imported_post, pending_ok, pending_retry, skipped_post])
    db.flush()
    db.add(models.XMediaItem(
        post_id=imported_post.id,
        media_index=0,
        media_type="photo",
        remote_url=f"{X_MEDIA_BASE}/900001/1.jpg",
        local_path=str(picture),
        file_size=picture.stat().st_size,
        width=480,
        height=720,
        library_media_id=3,
        status="downloaded",
        downloaded_at=base_time,
    ))
    media_row = db.get(models.Media, 3)
    if media_row is not None:
        media_row.source_site = "x"
        media_row.source_url = imported_post.url
        media_row.relative_path = "fixture_artist/900001/photograph.jpg"


def seed_m4_management(db, models):
    db.add(models.Tag(name="ZeroRefFixtureTag", namespace="general"))
    db.add(models.DuplicateCandidate(
        existing_media_id=2,
        candidate_media_id=5,
        level="suspected_duplicate",
        similarity=92,
        reason="Fixture video fingerprint similarity",
        status="pending",
    ))
    db.add(models.DiscardedContent(
        id="fixture-discard-restore",
        title="Fixture Restore Candidate",
        source_type="wnacg",
        targets_json="[]",
        cleanup_status="completed",
    ))
    db.flush()
    db.add(models.DiscardedIdentity(key="wnacg:999", discard_id="fixture-discard-restore"))


def seed_m5_galleries(root: Path):
    bd2_root = root / "bd2"
    seed_bd2_preview(bd2_root)

    l2d_root = root / "l2d-models"
    l2d_skin = l2d_root / "fixture_ship" / "fixture_ship_1"
    l2d_skin.mkdir(parents=True, exist_ok=True)
    (l2d_skin / "fixture_ship_1.model3.json").write_text(
        json.dumps({"Version": 3, "FileReferences": {"Moc": "fixture_ship_1.moc3", "Textures": []}}),
        encoding="utf-8",
    )
    (l2d_skin / "fixture_ship_1.moc3").write_bytes(b"MOC3")
    (l2d_skin / "fixture_ship_1.l2d.json").write_text(
        json.dumps({"name": "Fixture Ship Girl", "shop_id": 1001}),
        encoding="utf-8",
    )
    return bd2_root, l2d_root


def seed_bd2_preview(root: Path):
    (root / "spine").mkdir(parents=True, exist_ok=True)
    preview = root / "preview"
    revision = "0000000000000001"
    pose = "illust_dating999"
    model = {
        "skeleton": {"spine": "4.2.00", "width": 64, "height": 64},
        "bones": [{"name": "root"}],
        "slots": [{"name": "tile", "bone": "root", "attachment": "tile"}],
        "skins": [{"name": "default", "attachments": {"tile": {"tile": {"width": 64, "height": 64}}}}],
        "animations": {"idle": {"bones": {"root": {"rotate": [
            {"time": 0, "value": 0}, {"time": 1, "value": 15}, {"time": 2, "value": 0},
        ]}}}},
    }

    def write_model(directory, name, color):
        directory.mkdir(parents=True, exist_ok=True)
        (directory / f"{name}.json").write_text(json.dumps(model), encoding="utf-8")
        (directory / f"{name}.atlas").write_text(
            "tile.png\nsize:64,64\nfilter:Linear,Linear\npma:false\ntile\nbounds:0,0,64,64\n",
            encoding="utf-8",
        )
        Image.new("RGBA", (64, 64), color).save(directory / "tile.png")

    catalog = {}
    for owner, kind, label, color in [
        ("990001", "standing", "Fixture BD2: Blue", "#6677d1"),
        ("990001", "cutscene", "Fixture BD2: Blue", "#a282dd"),
        ("990002", "standing", "Fixture BD2: Green", "#54896d"),
    ]:
        write_model(preview / "release" / kind / owner / revision, "model", color)
        catalog.setdefault(owner, {})[kind] = {
            "revision": revision, "runtime": "4.2", "label": label, "skeleton": "model.json", "atlas": "model.atlas",
        }
    (preview / "release" / "catalog.json").write_text(
        json.dumps({"schemaVersion": 1, "models": catalog}), encoding="utf-8",
    )
    (preview / "index.json").write_text(
        json.dumps({"9900": {"englishName": "Fixture BD2", "datingIds": [pose]}}), encoding="utf-8",
    )
    write_model(preview / "guest" / pose, pose, "#c28350")
    (preview / "guest" / f"{pose}.json").write_text(json.dumps({
        "schemaVersion": 1, "sceneId": pose,
        "scene": {"skeleton": pose, "groups": [{"id": 1, "animation": "idle", "tools": []}], "points": []},
    }), encoding="utf-8")


def seed_pawchive(db, models, admin_user_id: int):
    db.add(models.PawchiveAccountSession(
        user_id=admin_user_id,
        cookies_json=json.dumps({"session": PAWCHIVE_SESSION_COOKIE}),
    ))
    db.add(models.PawchiveCreatorFavorite(
        user_id=admin_user_id,
        service="patreon",
        creator_id="fixture-patreon",
        creator_name="Fixture Patreon Studio",
        source_url="https://pawchive.pw/patreon/user/fixture-patreon",
    ))


def install_external_upstreams(book, recording, root):
    from app import asmr_source, external_sources

    cover = (book / "1.jpg").read_bytes()
    failure_injected = False
    mp3 = root / "tone.mp3"
    if shutil.which("ffmpeg"):
        subprocess.run(["ffmpeg", "-v", "error", "-i", str(recording), str(mp3)], check=True)
    else:
        shutil.copy(recording, mp3)
    files = {"voice.mp3": mp3.read_bytes(), "voice.wav": recording.read_bytes(), "effects.mp3": mp3.read_bytes()}
    asmr_work = asmr_source.ParsedAsmrWork(
        external_id="RJ00000101", title="Fixture ASMR download", url=f"{ASMR_BASE}/work/101",
        cover_url=f"{ASMR_BASE}/cover.jpg",
    )

    def wnacg_html(url, cookie=""):
        path = urlparse(url).path
        if cookie != "fixture-cookie":
            raise RuntimeError("Fixture WNACG Cookie rejected")
        if "users_fav" in path:
            return "".join(
                f'<a href="/photos-index-aid-{number}.html"><img src="/cover.jpg">{title}</a>'
                for number, title in WNACG_ITEMS.items()
            )
        match = re.fullmatch(r"/photos-item-aid-(\d+)\.html", path)
        if match:
            return "".join(f'<img src="{WNACG_BASE}/page/{match[1]}/{index}.jpg">' for index in range(1, 4))
        return "<html></html>"

    def wnacg_binary(url, cookie="", referer=None):
        nonlocal failure_injected
        path = urlparse(url).path
        if path.startswith("/page/103/") and not failure_injected:
            failure_injected = True
            raise RuntimeError("Fixture upstream failed once")
        if path.startswith("/page/104/"):
            time.sleep(12)
        return cover, "image/jpeg"

    def asmr_login(preferred_base, name, password, mirrors=None):
        if (name, password) != ("fixture-asmr", "fixture-upstream-password"):
            raise asmr_source.AsmrApiError(401, None, "Fixture ASMR credentials rejected")
        return "fixture-asmr-token", ASMR_BASE

    def asmr_tracks(working_base, token, rj_or_id, mirrors=None):
        def track(name):
            return {"type": "audio", "title": name, "size": len(files[name]),
                    "mediaDownloadUrl": f"{ASMR_BASE}/{name}"}
        return [
            {"type": "folder", "title": "SEなし", "children": [track("voice.mp3"), track("voice.wav")]},
            {"type": "folder", "title": "SEあり", "children": [track("effects.mp3")]},
        ]

    external_sources.fetch_html = wnacg_html
    external_sources.fetch_binary = wnacg_binary
    asmr_source.login = asmr_login
    asmr_source.fetch_marked_works = lambda **kwargs: [asmr_work]
    asmr_source.fetch_playlist_works = lambda **kwargs: [asmr_work]
    asmr_source.fetch_work_tracks = asmr_tracks
    asmr_source.fetch_work_detail = lambda *args, **kwargs: asmr_source.ParsedAsmrWorkDetail(
        external_id=asmr_work.external_id, title=asmr_work.title,
    )
    asmr_source.fetch_file = lambda *args, **kwargs: (cover, "image/jpeg")
    asmr_source.open_file_stream = lambda url: io.BytesIO(files[Path(urlparse(url).path).name])


def seed_external_favorites(db, models, root):
    wnacg = models.ExternalFavoriteSource(
        id=1, source_type="wnacg", name="Fixture WNACG", cookie="fixture-cookie",
        favorites_url=f"{WNACG_BASE}/users-users_fav.html", download_root_path=str(root / "downloads-wnacg"),
    )
    asmr = models.ExternalFavoriteSource(
        id=2, source_type="asmr", name="Fixture ASMR", cookie="fixture-asmr-token",
        favorites_url=ASMR_BASE, download_root_path=str(root / "downloads-asmr"),
        api_mirrors=f"{ASMR_BASE}/mirror", playlist_url=f"{ASMR_BASE}/playlist?id=fixture",
        audio_format_filter="mp3_only", audio_version_filter="no_se",
    )
    db.add_all([wnacg, asmr])
    for position, (number, title) in enumerate(WNACG_ITEMS.items()):
        db.add(models.ExternalFavoriteItem(
            id=number, source=wnacg, source_type="wnacg", external_id=str(number), title=title,
            url=f"{WNACG_BASE}/photos-index-aid-{number}.html",
            cover_url=f"{WNACG_BASE}/cover.jpg", sync_position=position,
        ))
    db.add(models.ExternalFavoriteItem(
        id=301, source=asmr, source_type="asmr", external_id="RJ00000101", title="Fixture ASMR download",
        url=f"{ASMR_BASE}/work/101", cover_url=f"{ASMR_BASE}/cover.jpg", sync_position=0,
    ))
    db.add(models.DiscardedContent(id="fixture-discard", title=WNACG_ITEMS[105], source_type="wnacg", targets_json="[]"))
    db.flush()
    db.add(models.DiscardedIdentity(key="wnacg:105", discard_id="fixture-discard"))


def main(repo, frontend=None):
    frontend = Path(frontend).resolve() if frontend else None
    repo = Path(repo).resolve()
    sample = repo / "desktop/resources/test/sample.mp4"
    if not sample.is_file():
        raise SystemExit("Pass the path to the HE_manager server checkout.")
    with tempfile.TemporaryDirectory(prefix="he-ios-ui-") as scratch:
        root = Path(scratch)
        runtime = root / "runtime"
        runtime.mkdir()
        os.chdir(runtime)
        # Set before importing any backend module.
        downloads_pawchive = root / "downloads-pawchive"
        downloads_pawchive.mkdir(parents=True, exist_ok=True)
        bd2_root, l2d_root = seed_m5_galleries(root)
        if live_models := os.environ.get("HE_FIXTURE_LIVE2D_MODELS"):
            shutil.copytree(live_models, l2d_root, dirs_exist_ok=True)
        os.environ["HE_DATABASE_URL"] = f"sqlite:///{root / 'fixture.db'}"
        os.environ["HE_PAWCHIVE_ENABLED"] = os.environ.get("HE_FIXTURE_PAWCHIVE_ENABLED", "1")
        os.environ["HE_PAWCHIVE_DOWNLOAD_ROOT"] = str(downloads_pawchive)
        os.environ["HE_PAWCHIVE_STORAGE_SENTINEL"] = ""
        os.environ["HE_STORAGE_SENTINEL"] = ""
        os.environ["HE_REQUIRE_STORAGE_MOUNT"] = "0"
        os.environ["HE_BD2_ASSET_ROOT"] = str(bd2_root)
        os.environ["HE_L2D_MODELS_DIR"] = str(l2d_root)
        sys.path.insert(0, str(repo / "backend"))
        from app import auth, models
        from app.database import Base, SessionLocal, engine
        from app.main import app
        from app.services.thumbnails import THUMBNAIL_DIR

        Base.metadata.create_all(engine)
        book = root / "book"
        book.mkdir()
        for page, color in enumerate(["#7066b3", "#246377", "#58654d"]):
            Image.new("RGB", (480, 720), color).save(book / f"{page + 1}.jpg")
        cover = "fixture.jpg"
        shutil.copy(book / "1.jpg", Path(THUMBNAIL_DIR) / cover)
        picture = root / "photograph.jpg"
        shutil.copy(book / "2.jpg", picture)
        movie = root / "film.mp4"
        shutil.copy(sample, movie)
        recording = root / "tone.wav"
        with wave.open(str(recording), "wb") as audio:
            audio.setparams((1, 2, 8000, 0, "NONE", ""))
            audio.writeframes(bytes(12 * 8000 * 2))
        install_external_upstreams(book, recording, root)
        install_x_upstreams(book, movie)
        install_pawchive_upstreams(book, movie)

        with SessionLocal() as db:
            admin = models.User(username="ios-fixture", password_hash=auth.hash_password("ios-test-only"), is_admin=True)
            reader = models.User(username="ios-reader", password_hash=auth.hash_password("ios-test-only"), is_admin=False)
            db.add_all([admin, reader])
            db.flush()
            for number, (kind, path) in enumerate([("audio", recording), ("video", movie), ("image", picture), ("manga", book)], start=1):
                # Crop the server project's public demo artwork to avoid private covers in UI snapshots.
                art = repo / "docs/screenshots/library-desktop.jpg"
                item_cover = cover
                if art.is_file():
                    with Image.open(art) as sheet:
                        scale = sheet.width / 720
                        x = 126 + 98 * (number - 1)
                        rect = tuple(round(v * scale) for v in (x, 126, x + 80, 209))
                        item_cover = f"fixture-{number}.jpg"
                        sheet.crop(rect).save(Path(THUMBNAIL_DIR) / item_cover)
                item = models.Media(id=number, title=f"Fixture {kind}", absolute_path=str(path), relative_path=path.name,
                                    extension=path.suffix or ".dir", media_type=kind, cover_path=item_cover, file_size=12345,
                                    artist="Fixture Studio" if kind == "manga" else None, page_count=3 if kind == "manga" else None)
                if kind == "manga":
                    item.tags.append(models.Tag(name="Landscape", namespace="general"))
                    item.rating = 4
                    item.source_url = f"{WNACG_BASE}/photos-index-aid-101.html"
                    item.source_site = "wnacg"
                db.add(item)
            second_movie = root / "second.mp4"
            shutil.copy(movie, second_movie)
            db.add(models.Media(id=5, title="Fixture second video", absolute_path=str(second_movie),
                                relative_path=second_movie.name, extension=".mp4", media_type="video",
                                cover_path="fixture-2.jpg" if art.is_file() else cover, file_size=second_movie.stat().st_size))
            extra_images = int(os.environ.get("HE_FIXTURE_EXTRA_IMAGES", "0"))
            for extra_idx in range(extra_images):
                extra_pic = root / f"extra-image-{extra_idx + 1}.jpg"
                shutil.copy(picture, extra_pic)
                db.add(models.Media(
                    id=100 + extra_idx,
                    title=f"Fixture extra image {extra_idx + 1}",
                    absolute_path=str(extra_pic),
                    relative_path=extra_pic.name,
                    extension=".jpg",
                    media_type="image",
                    cover_path="fixture-3.jpg" if art.is_file() else cover,
                    file_size=12345,
                    width=480,
                    height=720,
                    created_at=datetime(2025, 1, 1) + timedelta(minutes=extra_idx),
                ))
            extra_manga = int(os.environ.get("HE_FIXTURE_EXTRA_MANGA", "0"))
            for extra_idx in range(extra_manga):
                extra_book = root / f"book-extra-{extra_idx}"
                shutil.copytree(book, extra_book)
                db.add(models.Media(
                    id=200 + extra_idx,
                    title=f"Fixture extra manga {extra_idx + 1}",
                    absolute_path=str(extra_book),
                    relative_path=extra_book.name,
                    extension=".dir",
                    media_type="manga",
                    cover_path="fixture-4.jpg" if art.is_file() else cover,
                    file_size=12345,
                    artist="Fixture Studio",
                    page_count=3,
                    created_at=datetime(2025, 1, 1) + timedelta(minutes=extra_idx),
                ))
            # Two eligible works, plus an unwatched video to catch a lost worth filter.
            db.flush()
            for media_id, days_ago in [(4, [4, 3, 2]), (2, [3, 3, 2, 2])]:
                for index, offset in enumerate(days_ago):
                    start = datetime.utcnow().replace(hour=index * 2, minute=0) - timedelta(days=offset)
                    db.add(models.ViewingSession(user_id=admin.id, media_id=media_id, started_at=start,
                                                 last_at=start + timedelta(minutes=1), active_ms=60000))
            seed_external_favorites(db, models, root)
            seed_x_import(db, models, root, picture)
            seed_pawchive(db, models, admin.id)
            seed_m4_management(db, models)
            db.commit()
        if frontend:
            from starlette.applications import Starlette
            from starlette.responses import FileResponse
            from starlette.routing import Mount, Route
            from starlette.staticfiles import StaticFiles
            from contextlib import asynccontextmanager

            @asynccontextmanager
            async def backend_lifespan(_):
                async with app.router.lifespan_context(app):
                    yield

            async def index(request):
                return FileResponse(frontend / "index.html")

            async def theme(request):
                return FileResponse(frontend / "theme-init.js")

            served = Starlette(routes=[Route("/", index), Route("/theme-init.js", theme),
                                       Mount("/assets", StaticFiles(directory=frontend / "assets")),
                                       Mount("/app-icons", StaticFiles(directory=frontend / "app-icons")),
                                       Mount("/", app)], lifespan=backend_lifespan)
        else:
            served = app
        live2d_web = os.environ.get("HE_FIXTURE_LIVE2D_WEB")
        assistant_preview = os.environ.get("HE_FIXTURE_ASSISTANT_PREVIEW") == "1"
        if live2d_web or assistant_preview:
            from starlette.responses import FileResponse, JSONResponse
            from starlette.staticfiles import StaticFiles

            api_app = served
            web_app = StaticFiles(directory=live2d_web, html=True) if live2d_web else None
            assistant_responses = {
                "/assistant/status": {"enabled": True, "busy": False},
                "/assistant/capabilities": {"read_tools": ["get_media_preview"], "proposal_tools": []},
                "/assistant/sessions": {"items": [{"id": "fixture-assistant", "title": "Fixture Preview"}], "has_more": False},
                "/assistant/sessions/fixture-assistant/messages": {
                    "items": [{"id": "preview-message", "role": "assistant", "content": "Fixture image result",
                               "run_id": "preview-run", "status": "completed"}], "has_more": False,
                },
                "/assistant/sessions/fixture-assistant/proposals": {"items": [], "has_more": False},
                "/assistant/approvals": {"items": [], "has_more": False, "pending_count": 0},
                "/assistant/runs/preview-run/results": {
                    "items": [{"tool_call_id": "fixture-preview", "tool_name": "get_media_preview",
                               "result": {"media_id": 3, "media_type": "image", "page_index": 0,
                                          "title": "Fixture result card"}}], "truncated": False,
                },
                "/assistant/media": [{"id": 3, "title": "Fixture photograph", "media_type": "image", "cover_path": cover}],
            }

            async def served(scope, receive, send):
                path = scope.get("path", "")
                if web_app and path.startswith("/l2d/") and not path.startswith("/l2d/models/"):
                    await web_app(dict(scope, root_path="/l2d"), receive, send)
                elif assistant_preview and path in assistant_responses:
                    await JSONResponse(assistant_responses[path])(scope, receive, send)
                elif assistant_preview and path == "/assistant/media/3/preview":
                    await FileResponse(picture, media_type="image/jpeg")(scope, receive, send)
                else:
                    await api_app(scope, receive, send)

        uvicorn.run(served, host="127.0.0.1", port=int(os.environ.get("HE_FIXTURE_PORT", "18642")), access_log=False)


if __name__ == "__main__":
    main(*sys.argv[1:])
