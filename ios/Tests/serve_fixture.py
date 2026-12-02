"""Run the HE backend with disposable media on loopback for the iOS UI tests."""
import os
from pathlib import Path
import shutil
import sys
import tempfile
import wave

from PIL import Image
import uvicorn


def main(repo, frontend=None):
    frontend = Path(frontend).resolve() if frontend else None
    repo = Path(repo).resolve()
    sample = repo / "desktop/resources/test/sample.mp4"
    if not sample.is_file():
        raise SystemExit("Pass the path to the HE_manager server checkout.")
    with tempfile.TemporaryDirectory(prefix="he-ios-ui-") as scratch:
        root = Path(scratch)
        os.chdir(root)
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

        with SessionLocal() as db:
            db.add(models.User(username="ios-fixture", password_hash=auth.hash_password("ios-test-only"), is_admin=True))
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
                db.add(item)
            second_movie = root / "second.mp4"
            shutil.copy(movie, second_movie)
            db.add(models.Media(id=5, title="Fixture second video", absolute_path=str(second_movie),
                                relative_path=second_movie.name, extension=".mp4", media_type="video",
                                cover_path="fixture-2.jpg" if art.is_file() else cover, file_size=second_movie.stat().st_size))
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
