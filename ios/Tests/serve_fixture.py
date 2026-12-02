"""Run the HE backend with disposable media on loopback for the iOS UI tests."""
import io
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlparse
import wave

from PIL import Image
import uvicorn


WNACG_BASE = "https://wnacg.fixture.invalid"
ASMR_BASE = "https://asmr.fixture.invalid"
WNACG_ITEMS = {
    101: "Fixture WNACG in library",
    102: "Fixture WNACG download",
    103: "Fixture WNACG retry",
    104: "Fixture WNACG slow",
    105: "Fixture WNACG discarded",
    **{index: f"Fixture page entry {index}" for index in range(201, 229)},
}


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
        os.environ["HE_DATABASE_URL"] = f"sqlite:///{root / 'fixture.db'}"
        os.environ["HE_PAWCHIVE_ENABLED"] = "0"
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

        with SessionLocal() as db:
            db.add(models.User(username="ios-fixture", password_hash=auth.hash_password("ios-test-only"), is_admin=True))
            db.add(models.User(username="ios-reader", password_hash=auth.hash_password("ios-test-only"), is_admin=False))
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
            seed_external_favorites(db, models, root)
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
        uvicorn.run(served, host="127.0.0.1", port=18642, access_log=False)


if __name__ == "__main__":
    main(*sys.argv[1:])
