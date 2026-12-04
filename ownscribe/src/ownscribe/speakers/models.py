"""Download and locate the speaker models (about 37 MB in all, fetched once).

Both come from sherpa-onnx's GitHub releases and are checked against pinned SHA-256
hashes before use:

- pyannote segmentation 3.0 (MIT), converted to ONNX: finds who speaks when.
- 3D-Speaker CAM++ trained on VoxCeleb (Apache-2.0): a 512-number "voiceprint" per voice.
"""

from __future__ import annotations

import hashlib
import logging
import os
import tarfile
import tempfile
import urllib.request
from dataclasses import dataclass
from pathlib import Path

logger = logging.getLogger(__name__)

_RELEASES = "https://github.com/k2-fsa/sherpa-onnx/releases/download"

SEGMENTATION_ARCHIVE_URL = f"{_RELEASES}/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2"
SEGMENTATION_ARCHIVE_SHA256 = "24615ee884c897d9d2ba09bb4d30da6bb1b15e685065962db5b02e76e4996488"
SEGMENTATION_MEMBER = "sherpa-onnx-pyannote-segmentation-3-0/model.onnx"
SEGMENTATION_SHA256 = "220ad67ca923bef2fa91f2390c786097bf305bceb5e261d4af67b38e938e1079"

EMBEDDING_FILE = "3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx"
EMBEDDING_URL = f"{_RELEASES}/speaker-recongition-models/{EMBEDDING_FILE}"  # sic: "recongition"
EMBEDDING_SHA256 = "98daf9bcf1c8abf3db374fec4c27a5eda7c58705bb3f180d057b085a72a88bb5"


@dataclass(frozen=True)
class SpeakerModels:
    segmentation: Path
    embedding: Path


def models_dir() -> Path:
    base = os.environ.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    return Path(base) / "ownscribe" / "speaker-models"


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def _download(url: str, target: Path) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=target.parent, prefix=".download-")
    os.close(fd)
    try:
        logger.info("Downloading %s", url)
        with urllib.request.urlopen(url, timeout=60) as response, open(tmp, "wb") as out:  # fixed https URL
            while block := response.read(1 << 20):
                out.write(block)
        os.replace(tmp, target)
    finally:
        Path(tmp).unlink(missing_ok=True)


def _verified(path: Path, sha256: str) -> bool:
    return path.is_file() and _sha256(path) == sha256


def ensure_models(download: bool = True) -> SpeakerModels | None:
    """Paths to both models, downloading them if needed (and allowed).

    Returns None when they're missing and *download* is False. Raises on a failed
    download or a file that doesn't match its pinned hash.
    """
    root = models_dir()
    segmentation = root / "pyannote-segmentation-3.0.onnx"
    embedding = root / EMBEDDING_FILE

    if not _verified(segmentation, SEGMENTATION_SHA256):
        if not download:
            return None
        archive = root / "segmentation.tar.bz2"
        _download(SEGMENTATION_ARCHIVE_URL, archive)
        try:
            if _sha256(archive) != SEGMENTATION_ARCHIVE_SHA256:
                raise RuntimeError("The speaker segmentation model download didn't match its checksum.")
            with tarfile.open(archive, "r:bz2") as tar:
                member = tar.getmember(SEGMENTATION_MEMBER)
                source = tar.extractfile(member)
                if source is None:
                    raise RuntimeError("The speaker segmentation archive is missing its model.")
                tmp = segmentation.with_suffix(".tmp")
                tmp.write_bytes(source.read())
                os.replace(tmp, segmentation)
        finally:
            archive.unlink(missing_ok=True)
        if not _verified(segmentation, SEGMENTATION_SHA256):
            segmentation.unlink(missing_ok=True)
            raise RuntimeError("The speaker segmentation model didn't match its checksum.")

    if not _verified(embedding, EMBEDDING_SHA256):
        if not download:
            return None
        _download(EMBEDDING_URL, embedding)
        if not _verified(embedding, EMBEDDING_SHA256):
            embedding.unlink(missing_ok=True)
            raise RuntimeError("The speaker embedding model didn't match its checksum.")

    return SpeakerModels(segmentation=segmentation, embedding=embedding)
