#!/usr/bin/env python3

"""Deterministic media filename cleaner used by Tare and its Quick Actions."""

import argparse
import json
import os
from pathlib import Path
import re
import sys
import time

RELEASE_TAGS = {
    "aac", "ac3", "av1", "bdrip", "bluray", "brrip", "ddp", "dts", "dvdrip",
    "h264", "h265", "hdrip", "hdtv", "hevc", "web", "web-dl", "webdl", "webrip", "x264", "x265",
}
SMALL_WORDS = {"a", "an", "and", "as", "at", "but", "by", "for", "in", "of", "on", "or", "the", "to", "with"}
EPISODE_PATTERN = re.compile(r"(?<![A-Za-z0-9])(?:s(\d{1,2})[ ._-]*e(\d{1,3})|(\d{1,2})x(\d{1,3}))(?![A-Za-z0-9])", re.IGNORECASE)


def main() -> int:
    parser = argparse.ArgumentParser(description="Clean media filenames without sending them to a service.")
    parser.add_argument("paths", nargs="+")
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--progress", action="store_true")
    parser.add_argument("--no-table-of-contents", action="store_true")
    args = parser.parse_args()

    started = time.monotonic()
    results = [clean_path(Path(raw_path).expanduser(), started) for raw_path in args.paths]
    if args.json:
        print(json.dumps(results, ensure_ascii=False))
    else:
        for result in results:
            action = "renamed" if result["renamed"] else "skipped"
            print(f"{action}: {result['old_name']} -> {result['new_name']} ({result['reason']})")
    return 1 if any(result["reason"].startswith("error:") for result in results) else 0


def clean_path(path: Path, started: float) -> dict:
    old_name = path.name
    result = {
        "path": str(path),
        "old_name": old_name,
        "new_name": old_name,
        "target_path": str(path),
        "changed": False,
        "renamed": False,
        "reason": "unchanged",
        "category": "file",
        "confidence": 0.0,
        "elapsed_seconds": round(time.monotonic() - started, 3),
    }

    if not path.exists():
        result["reason"] = "error: file does not exist"
        return result
    if path.is_symlink() or not path.is_file():
        result["reason"] = "not a regular file"
        return result

    cleaned_stem, category, confidence = clean_stem(path.stem)
    new_name = cleaned_stem + path.suffix.lower()
    target = path.with_name(new_name)
    result.update(
        new_name=new_name,
        target_path=str(target),
        category=category,
        confidence=confidence,
        elapsed_seconds=round(time.monotonic() - started, 3),
    )

    if target == path:
        return result
    result["changed"] = True
    # exists() is false for a dangling symlink, but rename() would replace it.
    if target.exists() or target.is_symlink():
        result["reason"] = "target already exists"
        return result

    try:
        path.rename(target)
    except OSError as exc:
        result["reason"] = f"error: {exc}"
        return result

    result["renamed"] = True
    result["reason"] = "cleaned deterministic release formatting"
    return result


def clean_stem(stem: str) -> tuple[str, str, float]:
    episode_match = EPISODE_PATTERN.search(stem)
    episode_suffix = ""
    category = "file"
    if episode_match:
        season = episode_match.group(1) or episode_match.group(3) or "0"
        episode = episode_match.group(2) or episode_match.group(4) or "0"
        episode_suffix = f" S{int(season):02d}E{int(episode):02d}"
        category = "episode"

    text = episode_match and stem[: episode_match.start()] + stem[episode_match.end() :] or stem
    text = re.sub(r"[\[({][^\])}]*(?:x26[45]|h26[45]|hevc|aac|dts|bluray|web|hdrip)[^\])}]*[\])}]", " ", text, flags=re.IGNORECASE)
    has_release_format = re.search(r"(?:\b(?:480|720|1080|2160)p\b|\b(?:x|h)[ ._-]?26[45]\b|\bhevc\b|\b(?:ddp|aac|ac3|dts)\b|\b(?:web[ ._-]?dl|webrip|bluray|bdrip|hdrip)\b)", text, flags=re.IGNORECASE) is not None
    if has_release_format:
        text = re.sub(r"-[A-Za-z0-9]{2,16}\s*$", " ", text)
    text = re.sub(r"\b(?:x|h)[ ._-]?26[45]\b", " ", text, flags=re.IGNORECASE)
    text = re.sub(r"\b(?:ddp|dd|aac|ac3|dts)(?:[ ._-]?\d(?:[ ._-]\d)?)?\b", " ", text, flags=re.IGNORECASE)
    text = re.sub(r"[_]+", " ", text)
    text = text.replace(".", " ")
    text = re.sub(r"-{2,}", " ", text)

    words = []
    for raw_word in re.split(r"\s+", text):
        word = raw_word.strip(" ,;:")
        if not word:
            continue
        normalized = re.sub(r"[^a-z0-9]", "", word.lower())
        if normalized in RELEASE_TAGS or re.fullmatch(r"(?:480|720|1080|2160)p", normalized):
            continue
        if re.fullmatch(r"(?:\d+ch|51|71)", normalized):
            continue
        words.append(word)

    cleaned = title_words(words)
    if not cleaned:
        cleaned = title_words(re.split(r"\s+", re.sub(r"[_\.]+", " ", stem)))
    cleaned = re.sub(r"\s+", " ", cleaned).strip(" .-_")
    if episode_suffix and episode_suffix.strip().lower() not in cleaned.lower():
        cleaned += episode_suffix
    confidence = 0.9 if category == "episode" else 0.75
    return cleaned or stem, category, confidence


def title_words(words) -> str:
    titled = []
    for index, raw_word in enumerate(word for word in words if word):
        lower = raw_word.lower()
        if raw_word.isupper() and len(raw_word) <= 4:
            titled.append(raw_word)
        elif index > 0 and lower in SMALL_WORDS:
            titled.append(lower)
        else:
            titled.append("-".join(part[:1].upper() + part[1:].lower() for part in raw_word.split("-")))
    return " ".join(titled)


if __name__ == "__main__":
    raise SystemExit(main())
