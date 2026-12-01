"""Release boundary: repository-only research is not a shipped dependency."""
import ast
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts' / 'ci'))
import build_release

RESEARCH = {
    'historical_expectations',
    'restore_adopt_before', 'restore_adopt_contract', 'restore_adopt_journal',
    'restore_adopt_quarantine', 'restore_adopt_stage', 'restore_adopt_stage_quarantine',
    'restore_adopt_verify',
    'wol_fs_acceptance', 'wol_fs_identity', 'wol_inspect', 'wol_plan',
    'wol_preflight', 'wol_publication',
}
SHIPPING = {'persistent_wol', 'wol_ownership', 'historical_snapshot',
            'retained_state_eligibility', 'credential_continuity'}


class ExperimentalBoundaryTests(unittest.TestCase):
    def test_research_names_absent_from_production_and_source_archive(self):
        names = {path.stem for path in (ROOT / 'scripts').glob('*.py')}
        bundle = {path.stem for path in
                  (ROOT / 'linux-installer/bundle/scripts').glob('*.py')}
        self.assertFalse(RESEARCH & names)
        self.assertFalse(RESEARCH & bundle)
        self.assertTrue(SHIPPING <= names)
        self.assertTrue(SHIPPING <= bundle)
        source = {rel.as_posix() for rel, _ in build_release.source_files()}
        self.assertFalse(any(name.startswith('experimental/') for name in source))
        self.assertFalse(any(Path(name).stem in RESEARCH for name in source))
        self.assertTrue(all(f'scripts/{name}.py' in source for name in SHIPPING))
        # Source ZIP tests must remain runnable without the repository-only
        # directory; the presence of that directory is not required.
        research = ROOT / 'experimental/scripts'
        if research.is_dir():
            self.assertTrue(RESEARCH <= {p.stem for p in research.glob('*.py')})

    def test_production_python_does_not_import_research(self):
        for folder in ('agent', 'scripts', 'linux-installer/bundle', 'tests'):
            for path in (ROOT / folder).rglob('*.py'):
                tree = ast.parse(path.read_bytes(), filename=str(path))
                for node in ast.walk(tree):
                    if isinstance(node, ast.Import):
                        imports = [a.name for a in node.names]
                    elif isinstance(node, ast.ImportFrom):
                        imports = [node.module or '']
                    else:
                        continue
                    for name in imports:
                        with self.subTest(path=path.relative_to(ROOT), module=name):
                            self.assertFalse(set(name.split('.')) & (RESEARCH | {'experimental'}))

    def test_actual_zip_and_manifest_exclude_research(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory) / 'source'
            for rel in ('scripts/persistent_wol.py', 'experimental/scripts/wol_plan.py',
                        'experimental/tests/test_wol_plan.py', 'experimental/README.md'):
                path = base / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('fixture\n')
            archive = Path(directory) / 'source.zip'
            with mock.patch.object(build_release, 'BASE', base):
                build_release.write_archive(archive, 'fixture',
                    list(build_release.source_files()), include_manifest=True)
            with zipfile.ZipFile(archive) as z:
                self.assertEqual(set(z.namelist()),
                    {'fixture/scripts/persistent_wol.py', 'fixture/FILES.sha256'})
                manifest = z.read('fixture/FILES.sha256').decode()
                self.assertIn('scripts/persistent_wol.py', manifest)
                self.assertNotIn('experimental', manifest)


if __name__ == '__main__':
    unittest.main()
