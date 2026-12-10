"""Installer tests: the pages and the window layout of the Mac disk image, then one real image built from a tiny app."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import plistlib
import shutil
import struct
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

REPO = Path(__file__).resolve().parents[2]
VERSION = "0.3.1"
WINDOW = (240, 160, 780, 608)  # where the release script opens the Finder window
# The digest of layout() for the arguments above. It is what ds_store 1.3.1 (github.com/al45tair/ds_store) writes for the same
# records, byte for byte; Finder 27 draws that window as intended. A change here means the file format changed.
LAYOUT_SHA256 = "2ae5efdba4dcce2f6bd5e4b82bf3c413ad40848342e0f0f41ba805320a5a0a4a"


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
            self.assertIn("不要点「移到废纸篓」", page)
        self.assertIn("Apple 无法验证", self.guide)
        # the image itself can be stopped before anyone reads the guide in it
        self.assertIn("双击 DMG 时就被拦下", self.guide)
        self.assertIn('xattr -dr com.apple.quarantine ~/Downloads/meddra-browser-mac.dmg', self.guide)

    def test_each_terminal_way_targets_its_own_file_and_asks_for_the_checksum_first(self) -> None:
        commands = (f'xattr -dr com.apple.quarantine "/Applications/{self.build.APP_NAME}.app"',  # the installed app
                    "xattr -dr com.apple.quarantine ~/Downloads/meddra-browser-mac.dmg")  # the image a Mac stopped before its window
        for command in commands:  # the warning comes before the one for the image and after the one for the app
            start = self.guide.index(command)
            self.assertIn("核对", self.guide[start - 500:start + 400])
        start = self.guide.index(commands[0])
        self.assertIn("SHA-256", self.guide[start:start + 400])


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
                build.run("codesign", "--verify", "--deep", "--strict", disc / f"{build.APP_NAME}.app")


if __name__ == "__main__":
    unittest.main()
