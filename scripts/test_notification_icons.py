"""Every Android notification shows the Ares status-bar mark, never a system icon."""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "android"
SMALL_ICON = re.compile(r"setSmallIcon\(\s*([^)]+?)\s*\)")
ALLOWED = {"R.drawable.ic_stat_mobile_push", "R.drawable.ic_stat_ares_runtime"}


def kotlin_sources():
    for path in ANDROID.rglob("*.kt"):
        if "/build/" in path.as_posix() or "/src/test/" in path.as_posix():
            continue
        yield path


class NotificationIconTest(unittest.TestCase):
    def test_every_small_icon_is_the_ares_mark(self):
        seen = []
        for path in kotlin_sources():
            for match in SMALL_ICON.finditer(path.read_text(encoding="utf-8")):
                icon = match.group(1)
                seen.append(icon)
                self.assertIn(
                    icon,
                    ALLOWED,
                    f"{path.relative_to(ROOT)} uses {icon} as a notification "
                    "small icon; use the Ares status-bar mark",
                )
        self.assertGreaterEqual(len(seen), 5, "notification builders not found")

    def test_ares_marks_exist_at_every_density(self):
        for module, name in (
            ("app", "ic_stat_mobile_push"),
            ("local-runtime-android", "ic_stat_ares_runtime"),
        ):
            for density in ("mdpi", "hdpi", "xhdpi", "xxhdpi", "xxxhdpi"):
                icon = ANDROID / module / "src/main/res" / f"drawable-{density}" / f"{name}.png"
                self.assertTrue(icon.is_file(), icon)

    def test_flutter_notifications_use_the_same_mark(self):
        source = (ROOT / "lib/core/services/turn_notification_service.dart").read_text(
            encoding="utf-8"
        )
        self.assertIn("'ic_stat_mobile_push'", source)


if __name__ == "__main__":
    unittest.main()
