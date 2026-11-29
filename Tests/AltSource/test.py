#!/usr/bin/env python3
"""Tests for Scripts/altsource.py.

The fixtures build a tiny Mach-O with a real embedded code signature, so the
entitlement reader is exercised against the same structure a decrypted IPA has
instead of a mock of it.
"""

from __future__ import annotations

import json
import plistlib
import struct
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "Scripts"))

import altsource  # noqa: E402


def make_signed_macho(entitlements: dict) -> bytes:
    """A 64-bit Mach-O with one LC_CODE_SIGNATURE holding ``entitlements``."""
    payload = plistlib.dumps(entitlements, fmt=plistlib.FMT_XML)
    # CSMAGIC_EMBEDDED_ENTITLEMENTS is an 8-byte header (magic + length) in
    # front of the plist itself.
    blob = struct.pack(">II", altsource.CSMAGIC_EMBEDDED_ENTITLEMENTS, 8 + len(payload)) + payload
    superblob = (
        struct.pack(">III", altsource.CSMAGIC_EMBEDDED_SIGNATURE, 20 + len(blob), 1)
        + struct.pack(">II", altsource.CSSLOT_ENTITLEMENTS, 20)
        + blob
    )
    dataoff = 4096
    header = struct.pack(
        "<IiiIIII", 0xFEEDFACF, 0x0100000C, 0, 2, 1, 16, 0
    ) + struct.pack("<I", 0)
    command = struct.pack("<IIII", altsource.LC_CODE_SIGNATURE, 16, dataoff, len(superblob))
    body = header + command
    return body + b"\x00" * (dataoff - len(body)) + superblob


def make_ipa(
    path: Path, *, bundle_id: str = "com.spotify.client", original_build: str = ""
) -> None:
    app_plist = {
        "CFBundleIdentifier": bundle_id,
        "CFBundleShortVersionString": "9.2.2",
        "CFBundleVersion": "920202587",
        "CFBundleExecutable": "Spotify",
        "MinimumOSVersion": "17.4",
        "NSCameraUsageDescription": "Scan a code.",
    }
    if original_build:
        app_plist[altsource.ORIGINAL_BUILD_KEY] = original_build
    extension_plist = {
        "CFBundleIdentifier": bundle_id + ".share",
        "CFBundleShortVersionString": "9.2.2",
        "CFBundleVersion": "920202587",
        "CFBundleExecutable": "Share",
        "NSMicrophoneUsageDescription": "Record a voice note.",
    }
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/Spotify.app/Info.plist", plistlib.dumps(app_plist, fmt=plistlib.FMT_BINARY))
        archive.writestr(
            "Payload/Spotify.app/Spotify",
            make_signed_macho(
                {
                    "application-identifier": "TEAM.com.spotify.client",
                    "com.apple.developer.team-identifier": "TEAM",
                    "get-task-allow": False,
                    "aps-environment": "production",
                    "keychain-access-groups": ["TEAM.com.spotify.client"],
                }
            ),
        )
        archive.writestr(
            "Payload/Spotify.app/PlugIns/Share.appex/Info.plist",
            plistlib.dumps(extension_plist, fmt=plistlib.FMT_BINARY),
        )
        archive.writestr(
            "Payload/Spotify.app/PlugIns/Share.appex/Share",
            make_signed_macho({"com.apple.security.application-groups": ["group.x"]}),
        )


def base_source() -> dict:
    return {
        "name": "Test Source",
        "identifier": "com.example.test",
        "apps": [
            {
                "name": "Spotify",
                "bundleIdentifier": "com.spotify.client",
                "developerName": "Someone",
                "subtitle": "A subtitle",
                "localizedDescription": "A description",
                "category": "entertainment",
                "versions": [],
            }
        ],
    }


class InspectTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.ipa = self.root / "test.ipa"
        make_ipa(self.ipa)

    def test_reads_identity_from_the_main_bundle(self) -> None:
        info = altsource.inspect_ipa(self.ipa)
        self.assertEqual(info.bundle_id, "com.spotify.client")
        self.assertEqual(info.short_version, "9.2.2")
        self.assertEqual(info.build_version, "920202587")
        self.assertEqual(info.minimum_os, "17.4")
        self.assertIsNone(info.original_build)
        self.assertEqual(info.size, self.ipa.stat().st_size)
        self.assertEqual(len(info.sha256), 64)

    def test_reads_the_recorded_original_build(self) -> None:
        stamped = self.root / "stamped.ipa"
        make_ipa(stamped, original_build="920202587")
        self.assertEqual(altsource.inspect_ipa(stamped).original_build, "920202587")

    def test_unions_entitlements_over_the_app_and_its_extensions(self) -> None:
        info = altsource.inspect_ipa(self.ipa)
        self.assertEqual(
            info.entitlements, ["aps-environment", "com.apple.security.application-groups", "keychain-access-groups"]
        )

    def test_skips_the_entitlements_altstore_ignores(self) -> None:
        info = altsource.inspect_ipa(self.ipa)
        self.assertNotIn("application-identifier", info.entitlements)
        self.assertNotIn("com.apple.developer.team-identifier", info.entitlements)
        self.assertNotIn("get-task-allow", info.entitlements)

    def test_collects_usage_descriptions_from_every_bundle(self) -> None:
        info = altsource.inspect_ipa(self.ipa)
        self.assertEqual(
            sorted(info.privacy),
            ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"],
        )

    def test_rejects_a_zip_that_is_not_an_app(self) -> None:
        broken = self.root / "broken.ipa"
        with zipfile.ZipFile(broken, "w") as archive:
            archive.writestr("readme.txt", "hello")
        with self.assertRaises(altsource.SourceError):
            altsource.inspect_ipa(broken)

    def test_a_binary_without_a_signature_contributes_nothing(self) -> None:
        self.assertEqual(altsource.read_entitlements(b"\xcf\xfa\xed\xfe" + b"\x00" * 60), {})


class UpdateTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.ipa = self.root / "test.ipa"
        self.notes = self.root / "notes.txt"
        make_ipa(self.ipa)
        self.notes.write_text("New features\n- Something", encoding="utf-8")
        self.source_path = self.root / "apps.json"
        altsource.write_source(self.source_path, base_source())

    def update(self, **overrides) -> int:
        argv = [
            "update",
            "--ipa",
            str(self.ipa),
            "--source",
            str(self.source_path),
            "--marketing-version",
            str(overrides.get("marketing_version", "2.5.0")),
            "--notes-file",
            str(overrides.get("notes_file", self.notes)),
            "--download-url",
            str(overrides.get("download_url", "https://files.catbox.moe/abc.ipa")),
            "--date",
            str(overrides.get("date", "2026-12-01T00:00:00Z")),
        ]
        if overrides.get("dry_run"):
            argv.append("--dry-run")
        if overrides.get("template"):
            argv += ["--template", str(overrides["template"])]
        return altsource.main(argv)

    def test_writes_the_entry_from_the_ipa(self) -> None:
        self.assertEqual(self.update(), 0)
        source = json.loads(self.source_path.read_text(encoding="utf-8"))
        entry = source["apps"][0]["versions"][0]
        self.assertEqual(entry["version"], "9.2.2")
        self.assertEqual(entry["buildVersion"], "920202587")
        self.assertEqual(entry["marketingVersion"], "2.5.0")
        self.assertEqual(entry["downloadURL"], "https://files.catbox.moe/abc.ipa")
        self.assertEqual(entry["date"], "2026-12-01T00:00:00Z")
        self.assertEqual(entry["minOSVersion"], "17.4")
        self.assertEqual(entry["localizedDescription"], "New features\n- Something")
        self.assertEqual(entry["size"], self.ipa.stat().st_size)
        self.assertEqual(len(entry["sha256"]), 64)

    def test_records_the_permissions_altstore_checks(self) -> None:
        self.assertEqual(self.update(), 0)
        source = json.loads(self.source_path.read_text(encoding="utf-8"))
        permissions = source["apps"][0]["appPermissions"]
        self.assertIn("aps-environment", permissions["entitlements"])
        self.assertIn("NSCameraUsageDescription", permissions["privacy"])

    def test_newest_entry_goes_first(self) -> None:
        self.update(date="2026-12-01T00:00:00Z")
        self.update(marketing_version="2.6.0", date="2027-01-01T00:00:00Z")
        source = json.loads(self.source_path.read_text(encoding="utf-8"))
        versions = source["apps"][0]["versions"]
        self.assertEqual(len(versions), 1, "same version+build replaces in place")
        self.assertEqual(versions[0]["marketingVersion"], "2.6.0")

    def test_a_different_build_becomes_a_second_entry(self) -> None:
        self.update()
        # A rebuilt IPA for the same tweak release: the build number moved.
        make_ipa(self.ipa)
        with zipfile.ZipFile(self.ipa, "r") as archive:
            entries = {name: archive.read(name) for name in archive.namelist()}
        plist = plistlib.loads(entries["Payload/Spotify.app/Info.plist"])
        plist["CFBundleVersion"] = "920202688"
        entries["Payload/Spotify.app/Info.plist"] = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)
        with zipfile.ZipFile(self.ipa, "w") as archive:
            for name, data in entries.items():
                archive.writestr(name, data)
        self.update(marketing_version="2.5.1")
        source = json.loads(self.source_path.read_text(encoding="utf-8"))
        versions = source["apps"][0]["versions"]
        self.assertEqual([v["buildVersion"] for v in versions], ["920202688", "920202587"])

    def test_rejects_an_ipa_the_source_does_not_list(self) -> None:
        make_ipa(self.ipa, bundle_id="com.example.other")
        self.assertEqual(self.update(), 1)

    def test_rejects_missing_notes(self) -> None:
        self.notes.write_text("   ", encoding="utf-8")
        self.assertEqual(self.update(), 1)

    def test_dry_run_leaves_the_file_alone(self) -> None:
        before = self.source_path.read_text(encoding="utf-8")
        self.assertEqual(self.update(dry_run=True), 0)
        self.assertEqual(self.source_path.read_text(encoding="utf-8"), before)

    def test_updates_survive_validate(self) -> None:
        self.update()
        source = json.loads(self.source_path.read_text(encoding="utf-8"))
        self.assertEqual(altsource.validate_source(source), [])

    def test_seeds_the_app_from_a_template_when_the_source_is_empty(self) -> None:
        altsource.write_source(
            self.source_path, {"name": "Test Source", "identifier": "com.example.test", "apps": []}
        )
        template = self.root / "template.json"
        template.write_text(json.dumps(base_source()["apps"][0]), encoding="utf-8")
        self.assertEqual(self.update(template=template), 0)
        source = json.loads(self.source_path.read_text(encoding="utf-8"))
        self.assertEqual(len(source["apps"]), 1)
        self.assertEqual(source["apps"][0]["bundleIdentifier"], "com.spotify.client")
        self.assertEqual(len(source["apps"][0]["versions"]), 1)
        self.assertEqual(altsource.validate_source(source), [])

    def test_refuses_to_seed_without_a_template(self) -> None:
        altsource.write_source(
            self.source_path, {"name": "Test Source", "identifier": "com.example.test", "apps": []}
        )
        self.assertEqual(self.update(), 1)


class StampTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.ipa = self.root / "test.ipa"
        make_ipa(self.ipa)

    def test_encodes_the_release_on_top_of_the_spotify_build(self) -> None:
        output = self.root / "stamped.ipa"
        self.assertEqual(altsource.stamp_build(self.ipa, output, "2.5.0"), "920223087")
        info = altsource.inspect_ipa(output)
        self.assertEqual(info.build_version, "920223087")
        self.assertEqual(info.original_build, "920202587")

    def test_second_run_does_not_stack_another_offset(self) -> None:
        first = self.root / "first.ipa"
        altsource.stamp_build(self.ipa, first, "2.5.0")
        second = self.root / "second.ipa"
        self.assertEqual(altsource.stamp_build(first, second, "2.5.0"), "920223087")
        self.assertEqual(altsource.inspect_ipa(second).original_build, "920202587")

    def test_copies_the_bundle_through_untouched(self) -> None:
        output = self.root / "stamped.ipa"
        altsource.stamp_build(self.ipa, output, "2.5.0")
        with zipfile.ZipFile(self.ipa) as before, zipfile.ZipFile(output) as after:
            self.assertEqual(sorted(before.namelist()), sorted(after.namelist()))
            self.assertEqual(
                before.read("Payload/Spotify.app/Spotify"),
                after.read("Payload/Spotify.app/Spotify"),
            )

    def test_release_numbers(self) -> None:
        self.assertEqual(altsource.release_number("2.5.0"), 20500)
        self.assertEqual(altsource.release_number("v2.5.0"), 20500)
        self.assertEqual(altsource.release_number("2.5.0-beta.1"), 20500)
        with self.assertRaises(altsource.SourceError):
            altsource.release_number("2.5")


class ValidateTests(unittest.TestCase):
    def test_accepts_a_source_with_no_apps_yet(self) -> None:
        source = {"name": "Test Source", "identifier": "com.example.test", "apps": []}
        self.assertEqual(altsource.validate_source(source), [])

    def test_flags_duplicate_bundle_identifiers(self) -> None:
        source = base_source()
        source["apps"].append(dict(source["apps"][0]))
        problems = altsource.validate_source(source)
        self.assertTrue(any("rejects duplicates" in problem for problem in problems))

    def test_flags_a_missing_permission_block(self) -> None:
        problems = altsource.validate_source(base_source())
        self.assertTrue(any("appPermissions" in problem for problem in problems))

    def test_flags_an_invalid_category(self) -> None:
        source = base_source()
        source["apps"][0]["category"] = "music"
        problems = altsource.validate_source(source)
        self.assertTrue(any("category" in problem for problem in problems))


if __name__ == "__main__":
    unittest.main()
