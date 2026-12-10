"""Installer tests: the pages and the window layout of the Mac disk image, then one real image built from a tiny app."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import plistlib
import shutil
import struct
import sys
import zlib
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

REPO = Path(__file__).resolve().parents[2]
VERSION = "0.3.3"
WINDOW = (240, 160, 752, 608)  # where the release script opens the Finder window
# The digest of layout() for the arguments above. It is what ds_store 1.3.1 (github.com/al45tair/ds_store) writes for the same
# records, byte for byte; Finder 27 draws that window as intended. A change here means the file format changed, or VERSION did:
# the volume's name is inside the picture's alias, so every release gets its own digest.
LAYOUT_SHA256 = "7ccfc9c7a0212c955d648d7967461026bea3ff8be82801913ee3e88845b2780f"


def release_build():
    """The release script as a module, read the same way the launcher tests read it."""
    spec = importlib.util.spec_from_file_location("meddra_release_installer", REPO / "scripts" / "build_release.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class InstallerPageTests(unittest.TestCase):
    """What the disk image tells a user, before and after the system stops the first launch."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.build = release_build()
        cls.window = cls.build.background_page(VERSION)
        # any PNG does here: only its place in the page matters
        cls.guide = cls.build.guide_page(REPO / "frontend/public/brand/app-icon-1024.png")
        cls.app = f"{cls.build.APP_NAME}.app"

    def test_no_page_keeps_an_unfilled_placeholder(self) -> None:
        for page in (self.window, self.guide):
            self.assertNotRegex(page, r"\{\{", "a placeholder was left in a page")

    def test_the_window_picture_follows_the_icon_positions_and_shows_the_version(self) -> None:
        positions = self.build.DMG_ICONS
        for name, variable in ((self.app, "app"), ("Applications", "apps"), (self.build.GUIDE, "guide")):
            self.assertIn(f"--{variable}-x:{positions[name][0]}px;", self.window)
        self.assertIn(f"--app-y:{positions[self.app][1]}px;", self.window)
        self.assertIn(f"--width:{self.build.DMG_WINDOW[0]}px;--height:{self.build.DMG_WINDOW[1]}px;", self.window)
        self.assertIn(VERSION, self.window)
        paper = " ".join(str(value) for value in self.build.DMG_PAPER)
        self.assertIn(f"--paper:{paper};}}", self.window)  # a colour takes no unit: with px the browser drops the rule that uses it

    def test_the_window_layout_is_what_the_reference_library_writes(self) -> None:
        data = self.build.layout(f"MedDRA Browser {VERSION}", self.build.DMG_PICTURE, self.build.DMG_ICONS, WINDOW)
        self.assertEqual(hashlib.sha256(data).hexdigest(), LAYOUT_SHA256)

    def test_the_layout_places_exactly_what_the_image_holds(self) -> None:
        build = self.build
        self.assertEqual(set(build.DMG_ICONS), {self.app, "Applications", build.GUIDE, build.UNBLOCK})
        data = build.layout(f"MedDRA Browser {VERSION}", build.DMG_PICTURE, build.DMG_ICONS, WINDOW)
        for name, point in build.DMG_ICONS.items():
            self.assertIn(name.encode("utf-16be"), data)
            self.assertIn(struct.pack(">IIII", *point, 0xFFFFFFFF, 0xFFFF0000), data)
        self.assertIn(f"/Volumes/MedDRA Browser {VERSION}".encode(), data)
        self.assertNotIn(str(Path.home()).encode(), data)
        # Finder 27 keeps icon positions from a record without these and drops the rest of it, the picture included
        for channel in ("Red", "Green", "Blue"):
            self.assertIn(f"backgroundColor{channel}".encode(), data)
        self.assertIn("rgb(var(--paper))", self.window)  # the page and Finder paint the same paper past the picture
        for name, point in build.DMG_TUCKED.items():  # out of the window, where a Mac that shows hidden files cannot park it over the title
            self.assertGreater(point[0], build.DMG_WINDOW[0])
            self.assertIn(name.encode("utf-16be"), data)
            self.assertIn(struct.pack(">IIII", *point, 0xFFFFFFFF, 0xFFFF0000), data)

    def test_corner_reads_the_first_pixel_whatever_filters_the_rows_use(self) -> None:
        def png(colours: int, *rows: tuple[int, bytes]) -> bytes:
            def chunk(kind: bytes, data: bytes) -> bytes:
                return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
            return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, colours, 0, 0, 0))
                    + chunk(b"IDAT", zlib.compress(b"".join(bytes([kind]) + row for kind, row in rows))) + chunk(b"IEND", b""))

        for colours, tail in ((2, b""), (6, b"\xff")):
            first = bytes(self.build.DMG_PAPER) + tail
            # none, Sub and Paeth: each leaves the first pixel of the first row as it was written
            data = png(colours, (0, first + bytes(4)), (1, bytes(8)), (4, bytes(8)))
            self.assertEqual(self.build.corner(data), self.build.DMG_PAPER + ((255,) if colours == 6 else ()))

    def test_the_shortcut_opens_the_security_section(self) -> None:
        self.assertEqual(plistlib.loads(self.build.shortcut()), {"URL": self.build.SECURITY_PANE})
        self.assertTrue(self.build.SECURITY_PANE.startswith("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"))

    def test_both_pages_name_what_the_user_has_to_click(self) -> None:
        for text in ("MedDRA Browser", "应用程序", "安装与配置指引", "放行入口", "仍要打开"):
            for page in (self.window, self.guide):
                self.assertIn(text, page)

    def test_the_guide_finishes_the_warning_and_never_sends_the_app_to_the_trash(self) -> None:
        for page in (self.window, self.guide):
            self.assertIn("「完成」", page)
            self.assertIn("不要点", page)
            self.assertIn("「移到废纸篓」", page)
        self.assertIn("Apple 无法验证", self.guide)
        # macOS 27 makes 「移到废纸篓」 the blue default button, so Enter picks it
        self.assertIn("不要直接按回车", self.guide)
        self.assertIn('class="default">移到废纸篓', self.guide)

    def test_the_terminal_way_targets_the_installed_app_and_asks_for_the_checksum_first(self) -> None:
        command = f'xattr -dr com.apple.quarantine "/Applications/{self.build.APP_NAME}.app"'
        start = self.guide.index(command)
        self.assertIn("SHA-256", self.guide[start:start + 400])

    def test_the_second_prompt_is_confirmed_with_the_same_button_in_heading_and_text(self) -> None:
        # measured on macOS 27.0.1: the row in 「安全性」 and the prompt after it are both confirmed with 「仍要打开」
        for page in (self.guide, (REPO / "README.md").read_text(encoding="utf-8")):
            self.assertNotIn("再点「打开」", page)
        self.assertRegex(self.guide, r"<h3>3\. 两次都点「仍要打开」</h3>")


class ReleaseVersionTests(unittest.TestCase):
    def test_the_interface_names_the_version_that_is_built(self) -> None:
        package = json.loads((REPO / "frontend/package.json").read_text(encoding="utf-8"))["version"]
        service = (REPO / "backend/meddra_browser/service.py").read_text(encoding="utf-8")
        self.assertEqual(service.split('VERSION = "', 1)[1].split('"', 1)[0], package)


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("hdiutil") and shutil.which("codesign"), "the disk image needs macOS")
class InstallerImageTests(unittest.TestCase):
    """One real disk image built from a tiny signed app: what a user gets after a download."""

    def test_the_image_holds_the_guide_the_shortcut_and_a_sealed_app(self) -> None:
        build = release_build()
        try:
            build.chrome()
        except SystemExit as error:
            self.skipTest(str(error))
        with TemporaryDirectory(prefix="meddra-installer-") as tmp:
            root = Path(tmp)
            contents = root / f"{build.APP_NAME}.app/Contents"
            (contents / "MacOS").mkdir(parents=True)
            shutil.copy("/usr/bin/true", contents / "MacOS/launcher")  # any small program: a signature seals a bundle, it never runs it
            (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "launcher", "CFBundlePackageType": "APPL"}))
            build.run("codesign", "--force", "--sign", "-", contents.parent)
            image = root / "test.dmg"
            build.mac_dmg(contents.parent, image, VERSION)
            build.hygiene(image)  # no dictionary, cache or build-machine path may leave in it either
            with build.mounted(image) as disc:
                self.assertEqual(sorted(item.name for item in disc.iterdir()), sorted([*build.DMG_ICONS, ".DS_Store", ".background"]))
                self.assertEqual((disc / "Applications").readlink(), Path("/Applications"))
                self.assertEqual(plistlib.loads((disc / build.UNBLOCK).read_bytes()), {"URL": build.SECURITY_PANE})
                self.assertTrue((disc / build.GUIDE).read_bytes().startswith(b"%PDF"))
                self.assertEqual((disc / ".DS_Store").read_bytes(), build.layout(f"MedDRA Browser {VERSION}", build.DMG_PICTURE, build.DMG_ICONS, WINDOW))
                picture = build.run("sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "dpiWidth", disc / build.DMG_PICTURE)
                for line in (f"pixelWidth: {build.DMG_WINDOW[0] * 2}", f"pixelHeight: {build.DMG_WINDOW[1] * 2}", "dpiWidth: 144"):
                    self.assertIn(line, picture)
                self.assertEqual(build.corner((disc / build.DMG_PICTURE).read_bytes())[:3], build.DMG_PAPER)  # the page's colour reached the picture
                build.run("codesign", "--verify", "--deep", "--strict", disc / f"{build.APP_NAME}.app")


if __name__ == "__main__":
    unittest.main()
