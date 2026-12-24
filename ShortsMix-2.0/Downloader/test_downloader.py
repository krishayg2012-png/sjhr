"""Offline tests: real ffmpeg/ffprobe media, mocked yt-dlp network layer."""
import json, os, shutil, subprocess, tempfile, types, unittest
import shorts_downloader_improved as sd

def make_media(path, vcodec="libx264", w=1080, h=1920, dur=2):
    args = ["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", f"testsrc=size={w}x{h}:rate=15:duration={dur}",
            "-f", "lavfi", "-i", f"sine=duration={dur}", "-c:v", vcodec, "-c:a", "aac", "-shortest"]
    if vcodec == "libx265": args += ["-tag:v", "hvc1", "-x265-params", "log-level=none"]
    if vcodec == "libaom-av1": args += ["-cpu-used", "8", "-b:v", "200k"]
    subprocess.run(args + [path], check=True)

FMT = lambda i, vc, h, ac="none", ext="mp4": {"format_id": i, "vcodec": vc, "acodec": ac, "height": h, "ext": ext, "tbr": h}
AUD = {"format_id": "140", "vcodec": "none", "acodec": "mp4a.40.2", "ext": "m4a", "abr": 128}
OPUS = {"format_id": "251", "vcodec": "none", "acodec": "opus", "ext": "webm", "abr": 160}

class Selection(unittest.TestCase):
    def test_hevc_preferred_at_same_height(self):
        f = [FMT("137", "avc1.640028", 1080), FMT("hv", "hvc1.1.6.L120", 1080), OPUS, AUD]
        self.assertEqual(sd.select_formats(f), ("hv+140", "hevc", 1080))
    def test_h264_fallback(self):
        f = [FMT("137", "avc1.640028", 1080), FMT("399", "av01.0.08M.08", 1080), FMT("248", "vp9", 1080, ext="webm"), AUD]
        self.assertEqual(sd.select_formats(f)[:2], ("137+140", "h264"))
    def test_av1_vp9_only_skipped(self):
        f = [FMT("399", "av01.0.08M.08", 1080), FMT("248", "vp09.00", 1080, ext="webm"), AUD]
        spec, fam, reason = sd.select_formats(f)
        self.assertIsNone(spec); self.assertIn("H.265/H.264", reason)
    def test_max_1080(self):
        f = [FMT("hi", "avc1", 1440), FMT("137", "avc1", 1080), FMT("136", "avc1", 720), AUD]
        self.assertEqual(sd.select_formats(f)[0], "137+140")
    def test_highest_quality_within_limit_beats_codec(self):
        f = [FMT("hv720", "hvc1", 720), FMT("137", "avc1", 1080), AUD]
        self.assertEqual(sd.select_formats(f)[0], "137+140")
    def test_no_aac_audio_skips(self):
        self.assertIsNone(sd.select_formats([FMT("137", "avc1", 1080), OPUS])[0])
    def test_progressive_with_audio(self):
        self.assertEqual(sd.select_formats([FMT("18", "avc1.42001E", 360, ac="mp4a.40.2")])[0], "18")

class Names(unittest.TestCase):
    def test_title(self):
        self.assertEqual(sd.build_filename(1, "Virat Kohli Century Edit 🔥 #cricket #shorts", "ABC123def45"),
                         "00001_Virat_Kohli_Century_Edit_ABC123def45.mp4")
    def test_illegal_and_long(self):
        n = sd.build_filename(7, 'What?! <A>/B\\C:"D"|E* ' + "word " * 60, "X" * 11)
        self.assertNotRegex(n, r'[<>:"/\\|?*]'); self.assertLess(len(n), 110); self.assertTrue(n.endswith("_XXXXXXXXXXX.mp4"))
    def test_empty_reserved_collision(self):
        self.assertIn("_Untitled_", sd.build_filename(1, "🔥🔥", "ABCDEFGHIJK"))
        self.assertIn("_con__", sd.build_filename(1, "con", "ABCDEFGHIJK"))
        first = sd.build_filename(1, "A", "ABCDEFGHIJK")
        self.assertTrue(sd.build_filename(1, "A", "ABCDEFGHIJK", existing={first.lower()}).endswith("_2.mp4"))

class Probe(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.d = tempfile.mkdtemp()
        for n, c, w, h in [("h264", "libx264", 1080, 1920), ("hevc", "libx265", 1080, 1920),
                           ("av1", "libaom-av1", 320, 568), ("big", "libx264", 1440, 2560)]:
            make_media(os.path.join(cls.d, n + ".mp4"), c, w, h)
    def test_h264(self): self.assertEqual(sd.verify_media(f"{self.d}/h264.mp4")["codec"], "h264")
    def test_hevc(self):
        r = sd.verify_media(f"{self.d}/hevc.mp4"); self.assertEqual((r["codec"], r["codec_tag"], r["height"]), ("hevc", "hvc1", 1920))
    def test_av1_rejected_even_in_mp4(self):
        with self.assertRaisesRegex(ValueError, "av1"): sd.verify_media(f"{self.d}/av1.mp4")
    def test_over_1080_rejected(self):
        with self.assertRaisesRegex(ValueError, "exceeds"): sd.verify_media(f"{self.d}/big.mp4")
    def test_truncated_duration_rejected(self):
        with self.assertRaisesRegex(ValueError, "differs"): sd.verify_media(f"{self.d}/h264.mp4", expected_duration=60)
    def test_garbage_rejected(self):
        p = f"{self.d}/bad.mp4"; open(p, "wb").write(b"\0" * 1000)
        with self.assertRaises(Exception): sd.verify_media(p)

# ---------------- end-to-end with fake yt-dlp ----------------
class FakeYDL:
    catalog = {}; calls = []; crash_on = set(); comments_fail = set()
    def __init__(self, opts): self.o = opts
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def extract_info(self, url, download=False):
        if "@" in url: return {"entries": [{"id": v} for v in self.catalog]}
        vid = url.rsplit("/", 1)[-1]
        if self.o.get("getcomments") and vid in self.comments_fail: raise RuntimeError("comments are turned off")
        c = self.catalog[vid]
        info = {"id": vid, "title": c["title"], "duration": 2, "comment_count": 3, "formats": c["formats"],
                "webpage_url": f"https://www.youtube.com/shorts/{vid}"}
        if self.o.get("getcomments"):
            info["comments"] = [{"id": "c1", "parent": "root", "author": "@a", "text": "great", "like_count": 5, "timestamp": 1700000000},
                                {"id": "c2", "parent": "c1", "author": "@b", "text": "agreed", "like_count": 0},
                                {"id": "c3", "parent": "root", "author": "@c", "text": "wow"}]
        return info
    def process_ie_result(self, info, download=True):
        FakeYDL.calls.append(info["id"])
        if info["id"] in self.crash_on: raise RuntimeError("HTTP 403 mid-download")
        codec = "libx265" if self.o["format"].startswith("hv") else "libx264"
        make_media(self.o["outtmpl"].replace("%(ext)s", "mp4"), codec)

def args(**k):
    a = sd.argparse.Namespace(limit=50, per_source=100, max_height=1080, max_duration=180, max_comments=100, comments=True,
        max_storage_gb=0, min_free_gb=0, max_attempts=3, retry_skipped=False, sleep_min=0, sleep_max=0, verbose=False)
    a.__dict__.update(k); return a

class EndToEnd(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        FakeYDL.catalog = {
            "AAAAAAAAAA1": {"title": "Virat Kohli Century Edit", "formats": [FMT("hv", "hvc1", 1080), FMT("137", "avc1", 1080), AUD]},
            "BBBBBBBBBB2": {"title": "Catch of the year", "formats": [FMT("137", "avc1", 1080), FMT("399", "av01", 1080), AUD]},
            "CCCCCCCCCC3": {"title": "AV1 only", "formats": [FMT("399", "av01", 1080), AUD]},
            "DDDDDDDDDD4": {"title": "No comments here", "formats": [FMT("136", "avc1", 720), AUD]},
        }
        FakeYDL.calls, FakeYDL.crash_on, FakeYDL.comments_fail = [], set(), {"DDDDDDDDDD4"}
    def run_once(self, **k):
        d = sd.Downloader(sd.Library(self.root), args(**k), ydl_factory=FakeYDL); d.run(["https://x/@chan/shorts"]); return d
    def test_full_flow_and_persistence(self):
        d = self.run_once()
        self.assertEqual((d.stats["success"], d.stats["skipped"], d.stats["hevc"], d.stats["h264"]), (3, 1, 1, 2))
        self.assertEqual((d.stats["with_comments"], d.stats["without_comments"]), (2, 1))
        vids = sorted(os.listdir(f"{self.root}/videos"))
        self.assertTrue(any(v.endswith("_Virat_Kohli_Century_Edit_AAAAAAAAAA1.mp4") for v in vids), vids)
        c = json.load(open(f"{self.root}/comments/AAAAAAAAAA1.json"))
        self.assertEqual((c["comments_saved"], c["top_level_count"], c["comments"][1]["parent"], c["status"]), (3, 2, "c1", "complete"))
        cd = json.load(open(f"{self.root}/comments/DDDDDDDDDD4.json"))
        self.assertEqual(cd["status"], "error")                        # comment failure, video kept
        self.assertTrue(os.path.exists(f"{self.root}/metadata/DDDDDDDDDD4.json"))
        self.assertEqual(len(open(f"{self.root}/archive.txt").read().split("\n")) - 1, 3)
        self.assertTrue(os.path.exists(f"{self.root}/playback_order.m3u"))
        # second run (new process) downloads nothing
        FakeYDL.calls = []; d2 = self.run_once()
        self.assertEqual(FakeYDL.calls, []); self.assertEqual(d2.stats["already"], 3)
    def test_failed_is_retried_not_recorded(self):
        FakeYDL.crash_on = {"BBBBBBBBBB2"}; d = self.run_once()
        self.assertEqual(d.stats["failed"], 1)
        self.assertNotIn("BBBBBBBBBB2", open(f"{self.root}/archive.txt").read())
        FakeYDL.crash_on = set(); FakeYDL.calls = []; self.run_once()
        self.assertEqual(FakeYDL.calls, ["BBBBBBBBBB2"])
    def test_crash_recovery_and_missing_file(self):
        self.run_once()
        lib = sd.Library(self.root); m = lib.manifest["videos"]
        m["BBBBBBBBBB2"]["status"] = "downloading"             # simulate crash mid-download
        os.remove(os.path.join(self.root, "videos", m["AAAAAAAAAA1"]["file"]))  # user deleted file
        lib.save(); FakeYDL.calls = []; self.run_once()
        self.assertEqual(sorted(FakeYDL.calls), ["AAAAAAAAAA1", "BBBBBBBBBB2"])
    def test_renamed_file_still_deduped(self):
        self.run_once(); v = f"{self.root}/videos"
        f = [x for x in os.listdir(v) if "AAAAAAAAAA1" in x][0]
        os.rename(f"{v}/{f}", f"{v}/my_renamed_AAAAAAAAAA1.mp4")
        FakeYDL.calls = []; self.run_once(); self.assertEqual(FakeYDL.calls, [])
    def test_corrupt_manifest_rebuilt_from_files(self):
        self.run_once(); open(f"{self.root}/download_manifest.json", "w").write("{broken")
        FakeYDL.calls = []; self.run_once(); self.assertEqual(FakeYDL.calls, [])
    def test_part_files_kept_for_resume(self):
        sd.Library(self.root); open(f"{self.root}/staging/x.mp4.part", "w").write("partial")
        self.run_once(); self.assertTrue(os.path.exists(f"{self.root}/staging/x.mp4.part"))
    def setUp_staging(self): pass

if __name__ == "__main__":
    unittest.main(verbosity=2)
