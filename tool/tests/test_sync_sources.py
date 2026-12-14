import importlib.util
import json
import subprocess
from io import BytesIO
from PIL import Image
from pathlib import Path
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("sync_sources", Path(__file__).parents[1] / "sync_sources.py")
sync = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sync)


class SourceSyncTests(unittest.TestCase):
    def test_publisher_arrays_are_resolved_without_eval(self):
        js = """var subdomains=['thu', // comment
        'pku']; var urls=['new-example.cc/'];
        newestUrls.push('https://' + getRandomSubdomain(availableSubdomains) + '.' + urls[0]);"""
        self.assertIn("https://thu.new-example.cc", sync.extract_sources(js))
        self.assertIn("https://pku.new-example.cc", sync.extract_sources(js))
        self.assertEqual(sync.extract_sources(js), sync.extract_sources(js))

    def test_json_and_escaped_links(self):
        self.assertIn("https://a.example.cc", sync.extract_sources(r'{"url":"https:\/\/a.example.cc\/"}'))

    def test_publication_ads_and_private_urls_never_enter_without_probe(self):
        for value in ['http://a.example.cc', 'https://127.0.0.1', 'https://10.0.0.1', 'https://user:pass@example.cc', 'https://huang-guo.pages.dev', 'https://a.local']:
            self.assertIsNone(sync.normalize(value), value)
        with patch.object(sync, 'fetch', return_value='{"status":1,"data":{"url":"https://ad.example"}}'):
            self.assertFalse(sync.probe('https://ad.example'))
        with patch.object(sync, 'fetch', return_value='<html>OK</html>'):
            self.assertFalse(sync.probe('https://a.example'))
        with patch.object(sync, 'fetch', return_value='{"status":1,"data":{"banners":[],"latest":[]}}'):
            self.assertTrue(sync.probe('https://a.example'))

    def test_probe_uses_the_current_direct_content_route(self):
        requested = []

        def fake_fetch(url, **_kwargs):
            requested.append(url)
            return '{"status":1,"data":{"banners":[],"latest":[]}}'

        with patch.object(sync, 'fetch', side_effect=fake_fetch):
            self.assertTrue(sync.probe('https://current.example.cc'))

        self.assertEqual(requested, ['https://current.example.cc/api/home'])

    def test_no_change_and_failures_preserve_bytes_and_version(self):
        old = {'version': 2, 'sources': ['https://a.example.cc']}
        self.assertIs(sync.merge_manifest(old, [], 'today'), old)
        self.assertIs(sync.merge_manifest(old, old['sources'], 'tomorrow'), old)

    def test_new_verified_source_preserves_old_sources(self):
        old = {'version': 2, 'sources': ['https://a.example.cc']}
        updated = sync.merge_manifest(old, ['https://b.example.cc'], 'today')
        self.assertEqual(updated['sources'], ['https://b.example.cc', 'https://a.example.cc'])
        self.assertEqual(updated['version'], 3)
        self.assertEqual(updated['updated_at'], 'today')


class CoverSyncTests(unittest.TestCase):
    primary = "https://pic.example.org"
    backup = "https://new2.example.org"
    page = """
    <a href="https://ad.example.org/upload/a.jpg"></a>
    <script>window.__cloudfrontCompat={"imageOrigin":"https://pic.example.org"};</script>
    <script type="application/json" id="crypto-image-config">
    {"cdn":{"webp":{"enabled":true,"base":"https://new2.example.org","hosts":["unverified.example.org"]}}}
    </script>"""
    home = {"status": 1, "data": {
        "featured": [{"cover": "/upload_01/upload/1.jpg"}],
        "latest": [{"cover": "/upload_01/upload/2.jpeg"}],
        "banners": [{"image": "https://example.org/ad.gif"}],
    }}

    def test_only_reads_explicit_https_config(self):
        self.assertEqual(sync.image_config(self.page), (self.primary, self.backup))
        self.assertEqual(sync.image_config("<img src='https://ad.example.org/1.jpg'>"), ())
        self.assertEqual(sync.image_config(self.page.replace('"enabled":true', '"enabled":false')), (self.primary,))
        for value in ("http://a.example.org", "https://127.0.0.1", "https://user@a.example.org",
                      "https://foo.local", "https://foo.example.org/path", "https://foo.example.org?x=1"):
            self.assertEqual(sync.image_config(self.page.replace(self.primary, value)), ())
        self.assertEqual(sync.cover_samples(self.home), ["/upload_01/upload/1.jpg", "/upload_01/upload/2.jpeg"])

    def test_two_sites_and_successful_decode_are_required(self):
        sources = ["https://a.example.org", "https://b.example.org"]
        def fetch(url):
            return json.dumps(self.home) if url.endswith("/api/home") else self.page

        with patch.object(sync, "fetch", side_effect=fetch), patch.object(sync, "verify_images", return_value=True) as probe:
            self.assertEqual(sync.discover_images(sources[:1] * 2), [])
            probe.assert_not_called()
            self.assertEqual(sync.discover_images(sources), [self.primary, self.backup])
            probe.side_effect = lambda origin, *_: origin == self.primary
            self.assertEqual(sync.discover_images(sources), [self.primary])
            probe.side_effect = lambda origin, *_: origin == self.backup
            self.assertEqual(sync.discover_images(sources), [])

    def test_image_verification_rejects_placeholders_and_html(self):
        def make_image(color):
            stream = BytesIO()
            Image.new("RGB", (90, 120), color).save(stream, format="JPEG")
            return stream.getvalue()
        first, second = make_image("red"), make_image("blue")
        encrypted = subprocess.run(
            ["openssl", "enc", "-aes-128-cbc", "-K", b"f5d965df75336270".hex(),
             "-iv", b"97b60394abc2fbe1".hex()], input=second, capture_output=True, check=True).stdout
        for payload, valid in [(b"<html>bad gateway</html>", False), (first, False),
                               (second[:60], False), (encrypted, True)]:
            with patch.object(sync.urllib.request, "build_opener") as opener:
                opener.return_value.open.side_effect = [BytesIO(first), BytesIO(payload)]
                self.assertEqual(sync.verify_images(self.primary, sync.cover_samples(self.home),
                                                    "https://a.example.org"), valid)

    def test_image_only_change_is_versioned_and_failure_preserves_state(self):
        old = {"version": 4, "sources": ["https://a.example.org"], "image_origins": ["https://old.example.org"]}
        updated = sync.merge_manifest(old, [], "now", [self.primary, self.backup])
        self.assertEqual(updated["version"], 5)
        self.assertEqual(updated["sources"], old["sources"])
        self.assertEqual(updated["image_origins"], [self.primary, self.backup, "https://old.example.org"])
        self.assertIs(sync.merge_manifest(updated, [], "later", []), updated)
        self.assertIs(sync.merge_manifest(updated, [], "later", [self.primary, self.backup]), updated)


if __name__ == '__main__':
    unittest.main()
