"""Identity selection must never silently change a local app's privacy identity."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("sign_app", Path(__file__).resolve().parents[1] / "scripts/sign_app.py")
signing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signing)


class SigningTests(unittest.TestCase):
    def test_pinned_identity_survives_new_certificates(self):
        available = {"A": "Apple Development: Original", "B": "Developer ID Application: New"}
        self.assertEqual(signing.select_identity(available, None, {"identity": "A"}), "A")

    def test_unavailable_pin_fails_instead_of_switching(self):
        with self.assertRaisesRegex(ValueError, "Refusing to change"):
            signing.select_identity({"B": "Apple Development: New"}, None, {"identity": "A"})

    def test_explicit_change(self):
        available = {"A": "Apple Development: Original", "B": "Developer ID Application: New"}
        self.assertEqual(signing.select_identity(available, available["B"], {"identity": "A"}), "B")
        self.assertEqual(signing.select_identity(available, "A", None), "A")

    def test_default_needs_no_certificate_and_does_not_select_one(self):
        for available in ({}, {"A": "Apple Development: Original"}, {"A": "one", "B": "two"}):
            self.assertEqual(signing.select_identity(available, None, None), "-")

    def test_missing_ambiguous_or_adhoc_explicit_identity_fails(self):
        for available, requested in [({}, "missing"), ({"A": "one"}, "-"), ({"A": "same", "B": "same"}, "same")]:
            with self.subTest(available=available, requested=requested), self.assertRaises(ValueError):
                signing.select_identity(available, requested, None)


if __name__ == "__main__":
    unittest.main()
