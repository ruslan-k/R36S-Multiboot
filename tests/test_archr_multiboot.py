import importlib.util
import pathlib
import re
import subprocess
import unittest

BASE = pathlib.Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('render', BASE / 'archr/render-boot.py')
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
TEMPLATE = (BASE / 'archr/boot.archr.ini').read_text()
BOOT = '1234-abcd'
ROOT = '12345678-1234-1234-1234-123456789abc'
STORAGE = '87654321-4321-4321-4321-cba987654321'

class TestBoot(unittest.TestCase):
    def render(self, p=5, b=BOOT, r=ROOT, s=STORAGE, h='165'):
        return mod.render(TEMPLATE, p, b, r, s, h)

    def test_first_partition(self):
        self.assertEqual(self.render().count('mmc 1:5'), 3)

    def test_hex_partition(self):
        self.assertEqual(self.render(10).count('mmc 1:a'), 3)
        self.assertEqual(self.render(16).count('mmc 1:10'), 3)

    def test_unique_root_boot_storage(self):
        text = self.render()
        self.assertIn('boot=UUID=' + BOOT, text)
        self.assertIn('root=UUID=' + ROOT, text)
        self.assertIn('disk=UUID=' + STORAGE, text)
        self.assertNotIn('###', text)
        self.assertNotIn('/dev/mmcblk', text)

    def test_reject_wrong_partition(self):
        for p in (0, 1, 4, 256):
            with self.subTest(p=p), self.assertRaises(ValueError):
                self.render(p)

    def test_reject_uuid_collision(self):
        with self.assertRaises(ValueError):
            self.render(s=ROOT.upper())

    def test_reject_injection(self):
        for b in ('a', '1234-abcd; reset'):
            with self.assertRaises(ValueError): self.render(b=b)
        with self.assertRaises(ValueError): self.render(h='165; reset')
        with self.assertRaises(ValueError): self.render(r='LABEL=STORAGE')

    def test_overlay_and_booti(self):
        text = self.render()
        self.assertIn('dtbs/rk3326-gameconsole-r36s.dtb', text)
        self.assertIn('overlays/mipi-panel.dtbo', text)
        self.assertIn('if fdt apply ${dtbo_loadaddr}; then', text)
        self.assertIn('booti ${loadaddr} - ${dtb_loadaddr}', text)
        self.assertEqual(len(re.findall(r'\bif\b', text)), len(re.findall(r'\bfi\b', text)))

    def test_size_metadata(self):
        for name, value in [('bootsizereq', 256), ('sizereq', 6144), ('datasizereq', 8192)]:
            self.assertEqual(int((BASE / 'archr' / name).read_text()), value)
        self.assertEqual((BASE / 'archr/bootbutton').read_text().strip(), 'b6')

    def test_shell_syntax(self):
        for path in (BASE / 'archr').glob('*.sh'):
            subprocess.run(['bash', '-n', str(path)], check=True)
        builder = BASE / 'buildimg.sh'
        if builder.exists():
            subprocess.run(['bash', '-n', str(builder)], check=True)

if __name__ == '__main__':
    unittest.main(verbosity=2)
