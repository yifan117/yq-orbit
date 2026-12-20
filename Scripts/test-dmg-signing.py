"""Run locally on a Mac with python3 Scripts/test-dmg-signing.py. No signing key required."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import dmg_signing as signing


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.env = patch.dict(os.environ, {"ORBIT_TEAM_ID": signing.TEAM})
        self.env.start()
        self.addCleanup(self.env.stop)
        os.environ.pop("SIGN_IDENTITY", None)
        self.key = "A" * 40
        self.name = f"Developer ID Application: Local Test ({signing.TEAM})"
        self.listing = f'  1) {self.key} "{self.name}"\n'

    def test_only_expected_team_and_certificate_class(self):
        for listing in ("", self.listing.replace(signing.TEAM, "XXXXXXXXXX"),
                        self.listing.replace("Application", "Installer"),
                        self.listing + self.listing.replace(self.key, "B" * 40)):
            with patch("subprocess.check_output", return_value=listing):
                with self.assertRaises(ValueError):
                    signing.signing_identity()

    def test_identity_selection(self):
        with patch("subprocess.check_output", return_value=self.listing):
            self.assertEqual(signing.signing_identity(), self.key)
            for configured in (self.key.lower(), self.name):
                os.environ["SIGN_IDENTITY"] = configured
                self.assertEqual(signing.signing_identity(), self.key)
            for configured in ("", "-", "Apple Development", "B" * 40):
                os.environ["SIGN_IDENTITY"] = configured
                with self.assertRaises(ValueError):
                    signing.signing_identity()

    def test_product_identifiers(self):
        self.assertEqual(len(set(signing.PRODUCTS.values())), 4)
        for name, expected in signing.PRODUCTS.items():
            self.assertEqual(signing.product(Path(name)), expected)
        with self.assertRaises(ValueError):
            signing.product(Path("Unknown.app"))
        os.environ["ORBIT_TEAM_ID"] = "XXXXXXXXXX"
        with self.assertRaises(ValueError):
            signing.product(Path("Orbit.app"))

    def test_image_requires_timestamp_and_expected_identifier(self):
        with tempfile.TemporaryDirectory() as folder:
            image = Path(folder) / "Orbit.dmg"
            image.touch()
            with patch("subprocess.run") as run, patch("subprocess.check_output", return_value=""):
                with self.assertRaises(ValueError):
                    signing.sign_image(image, "com.yifan117.Orbit.Installer", self.key)
                sign, verify = [call.args[0] for call in run.call_args_list]
                self.assertIn("--timestamp", sign)
                self.assertIn("--strict", verify)
                self.assertIn(signing.TEAM, verify[-2])
                self.assertIn("com.yifan117.Orbit.Installer", verify[-2])
                self.assertIn("1.2.840.113635.100.6.1.13", verify[-2])
            linked = image.with_name("link.dmg")
            linked.symlink_to(image)
            with self.assertRaises(ValueError):
                signing.verify(linked, "com.yifan117.Orbit.Installer")

    def test_no_fallback_after_signing_error(self):
        with patch("subprocess.run", side_effect=subprocess.CalledProcessError(1, "codesign")) as run:
            with self.assertRaises(subprocess.CalledProcessError):
                signing.sign_image(Path("test.dmg"), "com.yifan117.Orbit.Installer", self.key)
            run.assert_called_once()


if __name__ == "__main__":
    unittest.main()
