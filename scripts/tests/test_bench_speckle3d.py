"""Frozen artifact checks for the 3D replay runner."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts import bench_speckle3d as bench
from scripts.bench_common import sha256_file


class FrozenArtifactTests(unittest.TestCase):
    def test_rejects_tampered_artifacts(self):
        for pattern, legacy in (('disk3d', False), ('perlin3d', False), ('perlin3d', True)):
            with self.subTest(pattern=pattern, legacy=legacy), tempfile.TemporaryDirectory() as temp, \
                    patch.object(bench, 'ROOT', Path(temp)), patch.object(bench, 'commit', return_value='original'):
                artifact = bench.campaign(pattern) / 'artifacts' / 'frozen'
                source = artifact / 'source'
                kernel = source / bench.DISK_KERNEL
                kernel.parent.mkdir(parents=True)
                kernel.write_bytes(b'kernel')
                driver = source / 'src' / f'bench_{pattern}.zig'
                driver.write_bytes(b'driver')
                options = source / 'options.zig'
                options.write_text(bench.options_text('f64', 'on', True if pattern == 'perlin3d' else None),
                                   encoding='utf-8', newline='\n')
                exe = artifact / pattern
                exe.write_bytes(b'binary')
                sources = bench.source_hashes(source)
                if legacy:
                    del sources['options.zig'], sources[driver.relative_to(source).as_posix()]
                manifest = artifact / 'sources.json'
                manifest.write_text(json.dumps(sources), encoding='utf-8')
                identity = dict(config=dict(scope=bench.SCOPES[pattern], driver_sha256=sha256_file(driver),
                                            precision='f64', simd='on'), ref='original',
                                binary_sha256=sha256_file(exe), sources_manifest_sha256=sha256_file(manifest))
                (artifact / 'identity.json').write_text(json.dumps(identity), encoding='utf-8')
                self.assertEqual(bench.load_artifact(pattern, 'frozen'), (exe, identity))
                for changed in (exe, manifest, kernel, driver, options):
                    with self.subTest(changed=changed.name):
                        content = changed.read_bytes()
                        changed.write_bytes(content + b'\n')
                        with self.assertRaisesRegex(ValueError, 'changed'):
                            bench.load_artifact(pattern, 'frozen')
                        changed.write_bytes(content)
