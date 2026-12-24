#!/usr/bin/env python3
"""
ShortsMix downloader 2.0  (Windows / macOS / Linux)

- Randomised downloading from a source list (sources.txt)
- 1080p max, HEVC (H.265) preferred, H.264 fallback, AV1/VP9/others never selected
- ffprobe verification of the *actual* codec, resolution and duration
- Title-based, Windows-safe, collision-free filenames: 00001_Title_Words_VIDEOID.mp4
- Comments + metadata as structured JSON (comment failure never loses a video)
- Persistent history: download_manifest.json (atomic writes) + archive.txt
- Crash recovery, resume of .part files, retry of failed downloads
- Storage limit management and statistics

Requires: pip install -U yt-dlp   and ffmpeg/ffprobe on PATH.
"""
from __future__ import annotations
import argparse, datetime as dt, json, os, random, re, shutil, subprocess, sys, time, unicodedata

VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{11}$")
ALLOWED_VCODECS = {"hevc": ("hvc1", "hev1", "hevc", "h265"), "h264": ("avc1", "avc3", "h264")}
FORBIDDEN_PREFIXES = ("av01", "av1", "vp9", "vp09", "vp8", "vp08")
WIN_RESERVED = {"CON", "PRN", "AUX", "NUL", *(f"COM{i}" for i in range(1, 10)), *(f"LPT{i}" for i in range(1, 10))}
DEFAULT_SOURCES = [  # used only if sources.txt is missing; edit sources.txt instead
    "https://www.youtube.com/@ICC/shorts",
    "https://www.youtube.com/@BCCI/shorts",
]

# ---------------------------------------------------------------- utilities
def now() -> str:
    return dt.datetime.now().isoformat(timespec="seconds")

def atomic_write_json(path: str, data) -> None:
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.flush(); os.fsync(f.fileno())
    os.replace(tmp, path)

def human(n: float) -> str:
    for u in ("B", "KB", "MB", "GB", "TB"):
        if n < 1024: return f"{n:.1f} {u}"
        n /= 1024
    return f"{n:.1f} PB"

def safe_title(title: str, max_len: int = 80) -> str:
    """Windows-compatible, underscore-separated, meaningful title."""
    t = unicodedata.normalize("NFKC", title or "")
    t = re.sub(r"#\S+", " ", t)                       # drop hashtags noise
    t = re.sub(r'[<>:"/\\|?*\x00-\x1f]', " ", t)      # Windows-illegal chars
    t = re.sub(r"[^\w\s\-]", " ", t, flags=re.UNICODE) # emoji & punctuation
    t = re.sub(r"[\s\-]+", "_", t).strip("_. ")
    t = re.sub(r"_+", "_", t)
    if len(t) > max_len:
        cut = t[:max_len]
        t = cut.rsplit("_", 1)[0] if "_" in cut[max_len // 2:] else cut
        t = t.strip("_")
    if not t: t = "Untitled"
    if t.upper() in WIN_RESERVED: t += "_"
    return t

def build_filename(index: int, title: str, vid: str, ext: str = "mp4", existing: set[str] | None = None) -> str:
    base = f"{index:05d}_{safe_title(title)}_{vid}"
    name, n = f"{base}.{ext}", 2
    existing = existing or set()
    while name.lower() in existing:
        name = f"{base}_{n}.{ext}"; n += 1
    return name

def codec_family(vcodec: str | None) -> str | None:
    v = (vcodec or "").lower()
    if not v or v == "none" or v.startswith(FORBIDDEN_PREFIXES): return None
    for fam, prefixes in ALLOWED_VCODECS.items():
        if v.startswith(prefixes): return fam
    return None

def select_formats(formats: list[dict], max_height: int = 1080):
    """Return (format_spec, family, height) or (None, None, reason). Pure function -> unit tested."""
    videos, audios = [], []
    for f in formats or []:
        vc, ac = (f.get("vcodec") or "none"), (f.get("acodec") or "none")
        if vc != "none":
            fam = codec_family(vc); h = f.get("height") or 0
            if fam and 0 < h <= max_height:
                videos.append((f, fam, h, ac != "none"))
        elif ac != "none":
            audios.append(f)
    if not videos:
        return None, None, "no H.265/H.264 stream at <=%dp" % max_height
    rank = {"hevc": 1, "h264": 0}
    # highest resolution first, then HEVC over H.264, then MP4 container, then bitrate
    videos.sort(key=lambda x: (x[2], rank[x[1]], x[0].get("ext") == "mp4", x[0].get("tbr") or 0), reverse=True)
    best, fam, h, has_audio = videos[0]
    if has_audio:
        return best["format_id"], fam, h
    good_audio = [a for a in audios if (a.get("acodec") or "").lower().startswith(("mp4a", "aac"))] \
              or [a for a in audios if (a.get("ext") == "m4a")]
    if not good_audio:
        return None, None, "no MP4-compatible (AAC) audio track"
    good_audio.sort(key=lambda a: a.get("abr") or a.get("tbr") or 0, reverse=True)
    return f"{best['format_id']}+{good_audio[0]['format_id']}", fam, h

def ffprobe(path: str) -> dict:
    out = subprocess.run(["ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", path],
                         capture_output=True, text=True, timeout=120)
    if out.returncode != 0: raise RuntimeError(out.stderr.strip() or "ffprobe failed")
    return json.loads(out.stdout)

def verify_media(path: str, max_height: int = 1080, expected_duration: float | None = None) -> dict:
    info = ffprobe(path)
    v = [s for s in info.get("streams", []) if s.get("codec_type") == "video"]
    a = [s for s in info.get("streams", []) if s.get("codec_type") == "audio"]
    if not v: raise ValueError("no video stream")
    codec = v[0].get("codec_name", "")
    fam = {"hevc": "hevc", "h264": "h264"}.get(codec)
    if not fam: raise ValueError(f"actual codec is {codec!r}, not HEVC/H.264")
    w, h = int(v[0].get("width", 0)), int(v[0].get("height", 0))
    if min(w, h) > max_height: raise ValueError(f"resolution {w}x{h} exceeds {max_height}p")
    dur = float(info.get("format", {}).get("duration") or 0)
    if dur <= 0: raise ValueError("zero/unknown duration (incomplete file?)")
    if expected_duration and abs(dur - expected_duration) > max(3.0, expected_duration * 0.1):
        raise ValueError(f"duration {dur:.1f}s differs from expected {expected_duration:.1f}s (truncated?)")
    return {"codec": fam, "codec_tag": v[0].get("codec_tag_string"), "width": w, "height": h,
            "duration": round(dur, 2), "audio_codec": a[0].get("codec_name") if a else None,
            "container": info.get("format", {}).get("format_name")}

# ---------------------------------------------------------------- comments
def build_comments_doc(info: dict, error: str | None = None) -> dict:
    raw = info.get("comments")
    comments = []
    for c in raw or []:
        comments.append({
            "id": c.get("id"), "parent": c.get("parent", "root"),
            "author": c.get("author"), "author_id": c.get("author_id"),
            "text": c.get("text"), "timestamp": c.get("timestamp"),
            "time_text": c.get("_time_text") or c.get("time_text"),
            "like_count": c.get("like_count"), "is_pinned": bool(c.get("is_pinned")),
            "is_uploader": bool(c.get("author_is_uploader")),
        })
    reported = info.get("comment_count")
    if error: status = "error"
    elif raw is None: status = "unavailable"
    elif not comments and reported == 0: status = "none"
    elif not comments: status = "disabled_or_empty"
    elif reported and len(comments) < reported: status = "partial"
    else: status = "complete"
    return {"schema": "shortsmix.comments.v1", "video_id": info.get("id"), "title": info.get("title"),
            "url": info.get("webpage_url") or f"https://www.youtube.com/shorts/{info.get('id')}",
            "retrieved_at": now(), "status": status, "error": error,
            "comment_count_reported": reported, "comments_saved": len(comments),
            "top_level_count": sum(1 for c in comments if c["parent"] == "root"),
            "comments": comments}

def build_metadata_doc(info: dict, filename: str, probe: dict, fmt: str) -> dict:
    keys = ["id", "title", "description", "uploader", "uploader_id", "channel", "channel_id", "channel_url",
            "upload_date", "timestamp", "duration", "view_count", "like_count", "comment_count", "tags",
            "categories", "webpage_url", "thumbnail"]
    d = {k: info.get(k) for k in keys}
    d.update({"schema": "shortsmix.metadata.v1", "video_id": info.get("id"), "file": filename,
              "format_id": fmt, "verified": probe, "downloaded_at": now()})
    return d

# ---------------------------------------------------------------- state
class Library:
    def __init__(self, root: str):
        self.root = root
        self.d = {k: os.path.join(root, k) for k in ("videos", "comments", "metadata", "staging")}
        for p in self.d.values(): os.makedirs(p, exist_ok=True)
        self.manifest_path = os.path.join(root, "download_manifest.json")
        self.archive_path = os.path.join(root, "archive.txt")
        self.log_path = os.path.join(root, "download_log.txt")
        self.m3u_path = os.path.join(root, "playback_order.m3u")
        self.manifest = self._load()

    def log(self, msg: str):
        line = f"[{now()}] {msg}"
        print(line)
        with open(self.log_path, "a", encoding="utf-8") as f: f.write(line + "\n")

    def _load(self) -> dict:
        if os.path.exists(self.manifest_path):
            try:
                with open(self.manifest_path, encoding="utf-8") as f: m = json.load(f)
                m.setdefault("videos", {}); return m
            except Exception as e:
                bak = self.manifest_path + f".corrupt-{int(time.time())}"
                shutil.copy2(self.manifest_path, bak)
                print(f"!! manifest unreadable ({e}); backed up to {bak}; rebuilding from files")
        m = {"schema": "shortsmix.manifest.v1", "created": now(), "next_index": 1, "videos": {}}
        return m

    def save(self):
        self.manifest["updated"] = now()
        atomic_write_json(self.manifest_path, self.manifest)

    def entry(self, vid): return self.manifest["videos"].get(vid)

    def archive_ids(self) -> set[str]:
        ids = set()
        if os.path.exists(self.archive_path):
            with open(self.archive_path, encoding="utf-8") as f:
                for line in f:
                    p = line.split()
                    if len(p) >= 2: ids.add(p[1])
        return ids

    def append_archive(self, vid):
        if vid not in self.archive_ids():
            with open(self.archive_path, "a", encoding="utf-8") as f: f.write(f"youtube {vid}\n")

    def rewrite_archive(self):
        ids = [v for v, e in self.manifest["videos"].items() if e.get("status") == "completed"]
        tmp = self.archive_path + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            for v in ids: f.write(f"youtube {v}\n")
        os.replace(tmp, self.archive_path)

    def reconcile(self) -> dict:
        """Crash recovery + verify existing files. Runs at every start."""
        r = {"interrupted": 0, "missing": 0, "adopted": 0, "ok": 0}
        files_by_id = {}
        for fn in os.listdir(self.d["videos"]):
            m = re.search(r"_([A-Za-z0-9_-]{11})(?:_\d+)?\.(mp4|mov|m4v)$", fn)
            if m: files_by_id[m.group(1)] = fn
        vids = self.manifest["videos"]
        for vid, e in vids.items():
            st = e.get("status")
            if st == "downloading":
                e.update(status="failed", error="interrupted (crash or Ctrl+C) - will retry", updated=now()); r["interrupted"] += 1
            elif st == "completed":
                p = os.path.join(self.d["videos"], e.get("file", ""))
                if not e.get("file") or not os.path.exists(p) or os.path.getsize(p) == 0:
                    if vid in files_by_id:   # renamed file -> relink by ID
                        e["file"] = files_by_id[vid]; r["ok"] += 1
                    else:
                        e.update(status="missing", error="file no longer present - will retry", updated=now()); r["missing"] += 1
                else: r["ok"] += 1
        # adopt files that exist on disk but are unknown (e.g. manifest lost / old version)
        for vid, fn in files_by_id.items():
            if vid not in vids:
                vids[vid] = {"status": "completed", "file": fn, "title": None, "adopted": True, "updated": now()}
                r["adopted"] += 1
        # legacy archive.txt entries whose file is gone are NOT trusted
        idx = [int(e["file"][:5]) for e in vids.values() if e.get("file", "")[:5].isdigit()]
        self.manifest["next_index"] = max([self.manifest.get("next_index", 1)] + [i + 1 for i in idx])
        self.save(); self.rewrite_archive()
        return r

    def is_done(self, vid) -> bool:
        e = self.entry(vid)
        return bool(e and e.get("status") == "completed")

    def storage_used(self) -> int:
        tot = 0
        for d in ("videos", "comments", "metadata"):
            for fn in os.listdir(self.d[d]):
                p = os.path.join(self.d[d], fn)
                if os.path.isfile(p): tot += os.path.getsize(p)
        return tot

    def write_m3u(self):
        done = sorted((e for e in self.manifest["videos"].values() if e.get("status") == "completed"),
                      key=lambda e: e.get("file", ""))
        with open(self.m3u_path, "w", encoding="utf-8") as f:
            f.write("#EXTM3U\n")
            for e in done:
                f.write(f"#EXTINF:{int((e.get('verified') or {}).get('duration') or -1)},{e.get('title') or ''}\n")
                f.write(f"videos/{e['file']}\n")

    def clean_staging(self, keep_parts=True):
        for fn in os.listdir(self.d["staging"]):
            if keep_parts and (fn.endswith(".part") or ".part-Frag" in fn or fn.endswith(".ytdl")): continue
            try: os.remove(os.path.join(self.d["staging"], fn))
            except OSError: pass

# ---------------------------------------------------------------- downloader
class Downloader:
    def __init__(self, lib: Library, args, ydl_factory=None):
        self.lib, self.a = lib, args
        self.stats = dict(discovered=0, candidates=0, already=0, success=0, failed=0, skipped=0,
                          hevc=0, h264=0, with_comments=0, without_comments=0)
        self._ydl_factory = ydl_factory

    def ydl(self, opts):
        if self._ydl_factory: return self._ydl_factory(opts)
        import yt_dlp
        return yt_dlp.YoutubeDL(opts)

    def discover(self, sources):
        ids, seen = [], set()
        for src in sources:
            try:
                with self.ydl({"quiet": True, "extract_flat": "in_playlist", "skip_download": True,
                               "playlistend": self.a.per_source, "ignoreerrors": True}) as y:
                    info = y.extract_info(src, download=False) or {}
                entries = info.get("entries") or [info]
                n = 0
                for e in entries:
                    vid = (e or {}).get("id")
                    if vid and VIDEO_ID_RE.match(vid) and vid not in seen:
                        seen.add(vid); ids.append(vid); n += 1
                self.lib.log(f"source ok: {src} -> {n} ids")
            except Exception as ex:
                self.lib.log(f"source FAILED: {src}: {ex}")
        return ids

    def storage_ok(self) -> bool:
        if self.a.max_storage_gb and self.lib.storage_used() >= self.a.max_storage_gb * 1024**3:
            self.lib.log("storage limit reached - stopping"); return False
        free = shutil.disk_usage(self.lib.root).free
        if free < self.a.min_free_gb * 1024**3:
            self.lib.log(f"free disk below {self.a.min_free_gb} GB - stopping"); return False
        return True

    def process(self, vid) -> bool:
        lib, vids = self.lib, self.lib.manifest["videos"]
        url = f"https://www.youtube.com/shorts/{vid}"
        prev = vids.get(vid, {})
        vids[vid] = {**prev, "status": "downloading", "url": url, "attempts": prev.get("attempts", 0) + 1, "updated": now()}
        lib.save()
        try:
            # 1) metadata + comments (comments failure tolerated)
            info, cerr = None, None
            base = {"quiet": True, "no_warnings": True, "skip_download": True}
            if self.a.comments:
                try:
                    with self.ydl({**base, "getcomments": True,
                                   "extractor_args": {"youtube": {"max_comments": [str(self.a.max_comments), "all", "all", "all"],
                                                                  "comment_sort": ["top"]}}}) as y:
                        info = y.extract_info(url, download=False)
                except Exception as ex:
                    cerr = f"comments: {ex}"
            if info is None:
                with self.ydl(base) as y: info = y.extract_info(url, download=False)
            if (info.get("duration") or 0) > self.a.max_duration:
                return self._skip(vid, f"duration {info.get('duration')}s > {self.a.max_duration}s")
            fmt, fam, h = select_formats(info.get("formats") or [], self.a.max_height)
            if not fmt:
                return self._skip(vid, h)   # h holds reason
            # 2) download to staging (resumable .part files)
            stem = os.path.join(lib.d["staging"], vid)
            opts = {"quiet": not self.a.verbose, "no_warnings": True, "format": fmt,
                    "merge_output_format": "mp4", "outtmpl": stem + ".%(ext)s", "continuedl": True,
                    "retries": 10, "fragment_retries": 10, "noprogress": not self.a.verbose,
                    "postprocessors": [{"key": "FFmpegVideoRemuxer", "preferedformat": "mp4"}],
                    "postprocessor_args": {"merger": ["-movflags", "+faststart"]}}
            with self.ydl(opts) as y:
                y.process_ie_result(info, download=True) if hasattr(y, "process_ie_result") else y.download([url])
            staged = stem + ".mp4"
            if not os.path.exists(staged):
                raise RuntimeError("merged mp4 not produced")
            # 3) verify actual stream
            probe = verify_media(staged, self.a.max_height, info.get("duration"))
            # 4) commit: move, write json, manifest, archive
            existing = {f.lower() for f in os.listdir(lib.d["videos"])}
            idx = lib.manifest["next_index"]
            fname = build_filename(idx, info.get("title") or vid, vid, "mp4", existing)
            os.replace(staged, os.path.join(lib.d["videos"], fname))
            lib.manifest["next_index"] = idx + 1
            cdoc = build_comments_doc(info, cerr) if self.a.comments else None
            if cdoc: atomic_write_json(os.path.join(lib.d["comments"], f"{vid}.json"), cdoc)
            atomic_write_json(os.path.join(lib.d["metadata"], f"{vid}.json"), build_metadata_doc(info, fname, probe, fmt))
            has_c = bool(cdoc and cdoc["comments_saved"])
            vids[vid] = {"status": "completed", "file": fname, "title": info.get("title"), "url": url,
                         "format": fmt, "verified": probe, "comments_saved": cdoc["comments_saved"] if cdoc else 0,
                         "comments_status": cdoc["status"] if cdoc else "not_requested",
                         "attempts": vids[vid]["attempts"], "completed_at": now(), "updated": now()}
            lib.save(); lib.append_archive(vid)
            self.stats["success"] += 1; self.stats[probe["codec"]] += 1
            self.stats["with_comments" if has_c else "without_comments"] += 1
            lib.log(f"OK  {fname}  [{probe['codec']} {probe['width']}x{probe['height']} {probe['duration']}s, "
                    f"comments={cdoc['comments_saved'] if cdoc else 0}]")
            return True
        except KeyboardInterrupt:
            raise
        except Exception as ex:
            vids[vid].update(status="failed", error=str(ex)[:500], updated=now()); lib.save()
            for fn in os.listdir(lib.d["staging"]):   # drop broken merged output, keep .part for resume
                if fn.startswith(vid) and fn.endswith(".mp4"):
                    try: os.remove(os.path.join(lib.d["staging"], fn))
                    except OSError: pass
            self.stats["failed"] += 1; lib.log(f"FAIL {vid}: {ex}")
            return False

    def _skip(self, vid, reason):
        self.lib.manifest["videos"][vid].update(status="skipped", error=reason, updated=now())
        self.lib.save(); self.stats["skipped"] += 1
        self.lib.log(f"SKIP {vid}: {reason}")
        return False

    def run(self, sources):
        rec = self.lib.reconcile()
        self.lib.log(f"history: {rec['ok']} verified, {rec['interrupted']} interrupted, {rec['missing']} missing, {rec['adopted']} adopted")
        ids = self.discover(sources); self.stats["discovered"] = len(ids)
        cands = []
        for v in ids:
            e = self.lib.entry(v)
            if self.lib.is_done(v): self.stats["already"] += 1
            elif e and e.get("status") == "skipped" and not self.a.retry_skipped: self.stats["already"] += 0; self.stats["skipped"] += 0
            elif e and e.get("attempts", 0) >= self.a.max_attempts: pass
            else: cands.append(v)
        random.shuffle(cands)
        self.stats["candidates"] = len(cands)
        self.lib.log(f"discovered {len(ids)}, already downloaded {self.stats['already']}, new candidates {len(cands)}")
        try:
            for v in cands[: self.a.limit]:
                if not self.storage_ok(): break
                self.process(v)
                time.sleep(random.uniform(self.a.sleep_min, self.a.sleep_max))
        except KeyboardInterrupt:
            self.lib.log("interrupted by user - history saved, rerun to resume")
        finally:
            self.lib.clean_staging(keep_parts=True); self.lib.write_m3u(); self.print_stats()

    def print_stats(self):
        s = self.stats
        rows = [("Total discovered", s["discovered"]), ("New candidates", s["candidates"]),
                ("Already downloaded", s["already"]), ("Successfully downloaded", s["success"]),
                ("Failed", s["failed"]), ("Skipped", s["skipped"]), ("H.265 count", s["hevc"]),
                ("H.264 count", s["h264"]), ("Videos with comments", s["with_comments"]),
                ("Videos without comments", s["without_comments"]),
                ("Library total (all runs)", sum(1 for e in self.lib.manifest["videos"].values() if e.get("status") == "completed")),
                ("Total storage used", human(self.lib.storage_used()))]
        print("\n" + "=" * 44)
        for k, v in rows: print(f"  {k:<28}{v}")
        print("=" * 44)
        self.lib.log("stats " + json.dumps(s))

def load_sources(path):
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            return [l.strip() for l in f if l.strip() and not l.strip().startswith("#")]
    return list(DEFAULT_SOURCES)

def main(argv=None):
    p = argparse.ArgumentParser(description="ShortsMix downloader 2.0")
    p.add_argument("--root", default="ShortsMix")
    p.add_argument("--sources", default="sources.txt")
    p.add_argument("--limit", type=int, default=50, help="max new downloads this run")
    p.add_argument("--per-source", type=int, default=200)
    p.add_argument("--max-height", type=int, default=1080)
    p.add_argument("--max-duration", type=int, default=180)
    p.add_argument("--max-comments", type=int, default=300)
    p.add_argument("--no-comments", dest="comments", action="store_false")
    p.add_argument("--max-storage-gb", type=float, default=50)
    p.add_argument("--min-free-gb", type=float, default=5)
    p.add_argument("--max-attempts", type=int, default=3)
    p.add_argument("--retry-skipped", action="store_true")
    p.add_argument("--sleep-min", type=float, default=2); p.add_argument("--sleep-max", type=float, default=6)
    p.add_argument("--verbose", action="store_true")
    a = p.parse_args(argv)
    for tool in ("ffmpeg", "ffprobe"):
        if not shutil.which(tool): sys.exit(f"{tool} not found on PATH")
    Downloader(Library(a.root), a).run(load_sources(a.sources))

if __name__ == "__main__":
    main()
