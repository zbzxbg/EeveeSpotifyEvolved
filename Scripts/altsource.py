#!/usr/bin/env python3
r"""Write and update the AltStore / SideStore source JSON for this tweak.

An AltStore source is one static JSON file. AltStore (and SideStore, which is a
fork of it) compares the *first* entry of an app's ``versions`` array with the
version+build of the installed app; if either differs it offers an update. That
makes this file the only thing that can tell users a new build exists - which is
why it is generated from the IPA instead of being typed by hand.

What AltStore actually enforces when installing (``VerifyAppOperation.swift``):

  * ``apps[].bundleIdentifier`` must equal the IPA's ``CFBundleIdentifier``;
  * ``versions[].version`` must equal the IPA's ``CFBundleShortVersionString``;
  * ``versions[].buildVersion``, **when present**, must equal the IPA's
    ``CFBundleVersion`` - and because the update check compares version *and*
    build, leaving it out means "never an update" for a fixed Spotify base;
  * every entitlement of the app and of each embedded extension, and every
    ``*UsageDescription`` key of their ``Info.plist`` files, must be listed in
    ``apps[].appPermissions`` or the install is refused ("undeclared
    permissions");
  * ``versions[].sha256``, when present, is checked against the downloaded file.

So every field this script writes is either read out of the IPA or an error.
``inspect`` prints that reading, ``update`` merges it into a source file, and
``validate`` re-checks a source without needing the IPA.

Usage::

    python3 Scripts/altsource.py inspect EeveeSpotify-2.5.0-9.2.2-orion.ipa
    python3 Scripts/altsource.py update \
        --ipa EeveeSpotify-2.5.0-9.2.2-orion.ipa \
        --source ../EeveeSpotifyEvolved-AltSource/apps.json \
        --marketing-version 2.5.0 \
        --notes-file /tmp/notes.txt \
        --download-url https://files.catbox.moe/abc123.ipa

The source repository runs this from its own workflow; keeping it here means
the rules above are versioned with the tweak, not with the storage. That
repository (github.com/zbzxbg/EeveeSpotifyEvolved-AltSource) keeps a copy under
``scripts/altsource.py`` - refresh it when this file changes.
"""

from __future__ import annotations

import argparse
import datetime as _dt
import hashlib
import json
import plistlib
import re
import struct
import sys
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, Iterator, List, Optional

# ---------------------------------------------------------------------------
# Mach-O / code signature constants
# ---------------------------------------------------------------------------

LC_CODE_SIGNATURE = 0x1D
CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xFADE7171
CSSLOT_ENTITLEMENTS = 5

# AltStore drops these from the comparison *and* from the permission list; the
# app-store signature of any decrypted IPA carries them.
IGNORED_ENTITLEMENTS = {"application-identifier", "com.apple.developer.team-identifier"}

# Custom Info.plist key the IPA build writes before stamping CFBundleVersion.
# See the comment on ``restamped_build`` below.
ORIGINAL_BUILD_KEY = "EeveeSpotifySpotifyBuild"

USAGE_DESCRIPTION_SUFFIX = "UsageDescription"


class SourceError(RuntimeError):
    """Anything that should end the command with a message, not a traceback."""


# ---------------------------------------------------------------------------
# Mach-O entitlement extraction
# ---------------------------------------------------------------------------


def _macho_slices(data: bytes) -> Iterator[bytes]:
    """Yield each thin Mach-O image; a fat binary is split first."""
    magic = data[:4]
    if magic in (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"):
        is_64 = magic == b"\xca\xfe\xba\xbf"
        entry = 32 if is_64 else 20
        count = struct.unpack(">I", data[4:8])[0]
        offset = 8
        for _ in range(count):
            if offset + entry > len(data):
                return
            if is_64:
                _cpu, _sub, file_offset, size, _align, _res = struct.unpack(
                    ">IIQQII", data[offset : offset + entry]
                )
            else:
                _cpu, _sub, file_offset, size, _align = struct.unpack(
                    ">IIIII", data[offset : offset + entry]
                )
            yield data[file_offset : file_offset + size]
            offset += entry
        return
    yield data


def _header(data: bytes) -> Optional[tuple]:
    """Return ``(endian, is_64, ncmds, sizeofcmds)`` for a thin Mach-O."""
    if len(data) < 28:
        return None
    for endian, magic, is_64 in (
        (">", 0xFEEDFACE, False),
        ("<", 0xFEEDFACE, False),
        (">", 0xFEEDFACF, True),
        ("<", 0xFEEDFACF, True),
    ):
        if struct.unpack(endian + "I", data[:4])[0] == magic:
            header_size = 32 if is_64 else 28
            ncmds, sizeofcmds = struct.unpack(endian + "II", data[16:24])
            if 0 < ncmds < 10000 and header_size + sizeofcmds <= len(data):
                return endian, is_64, ncmds, sizeofcmds
    return None


def _code_signature(data: bytes) -> Optional[tuple]:
    """Return ``(dataoff, datasize)`` from LC_CODE_SIGNATURE."""
    for image in _macho_slices(data):
        parsed = _header(image)
        if parsed is None:
            continue
        endian, is_64, ncmds, sizeofcmds = parsed
        offset = 32 if is_64 else 28
        end = offset + sizeofcmds
        for _ in range(ncmds):
            if offset + 8 > end:
                break
            cmd, cmdsize = struct.unpack(endian + "II", image[offset : offset + 8])
            if cmdsize < 8 or offset + cmdsize > len(image):
                break
            if cmd == LC_CODE_SIGNATURE:
                dataoff, datasize = struct.unpack(
                    endian + "II", image[offset + 8 : offset + 16]
                )
                return dataoff, datasize
            offset += cmdsize
    return None


def read_entitlements(binary: bytes) -> Dict[str, Any]:
    """Every entitlement in the binary's embedded signature, as a dict.

    Returns ``{}`` for a binary without a signature (an unsigned rebuild, or a
    dylib: AltStore only looks at the app and its extensions anyway).
    """
    signature = _code_signature(binary)
    if signature is None:
        return {}
    dataoff, datasize = signature
    blob = binary[dataoff : dataoff + datasize]
    if len(blob) < 12:
        return {}
    magic, _length, count = struct.unpack(">III", blob[:12])
    if magic != CSMAGIC_EMBEDDED_SIGNATURE:
        return {}
    for index in range(count):
        entry = 12 + index * 8
        if entry + 8 > len(blob):
            break
        slot_type, slot_offset = struct.unpack(">II", blob[entry : entry + 8])
        if slot_type != CSSLOT_ENTITLEMENTS:
            continue
        if slot_offset + 8 > len(blob):
            continue
        payload_magic, payload_length = struct.unpack(
            ">II", blob[slot_offset : slot_offset + 8]
        )
        if payload_magic != CSMAGIC_EMBEDDED_ENTITLEMENTS:
            continue
        payload = blob[slot_offset + 8 : slot_offset + payload_length]
        try:
            parsed = plistlib.loads(payload)
        except Exception as error:  # plistlib raises several types
            raise SourceError(f"cannot parse the entitlements blob: {error}") from error
        return parsed if isinstance(parsed, dict) else {}
    return {}


# ---------------------------------------------------------------------------
# IPA inspection
# ---------------------------------------------------------------------------


@dataclass
class IpaInfo:
    path: Path
    size: int
    sha256: str
    bundle_id: str
    short_version: str
    build_version: str
    original_build: Optional[str]
    minimum_os: Optional[str]
    entitlements: List[str] = field(default_factory=list)
    privacy: Dict[str, str] = field(default_factory=dict)

    def as_dict(self) -> Dict[str, Any]:
        return {
            "path": str(self.path),
            "size": self.size,
            "sha256": self.sha256,
            "bundleIdentifier": self.bundle_id,
            "version": self.short_version,
            "buildVersion": self.build_version,
            "originalBuildVersion": self.original_build,
            "minimumOSVersion": self.minimum_os,
            "entitlements": self.entitlements,
            "privacy": self.privacy,
        }


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _app_bundles(archive: zipfile.ZipFile) -> List[str]:
    """Directory names of the main .app, every .appex and every nested .app.

    Only bundles that carry an ``Info.plist`` count: a decrypted IPA can hold
    empty leftovers, and AltStore looks at the app plus its extensions.
    """
    names = set(archive.namelist())
    bundles = set()
    for name in names:
        if not name.startswith("Payload/"):
            continue
        for suffix in (".app", ".appex"):
            marker = name.find(suffix + "/")
            if marker < 0:
                continue
            bundle = name[: marker + len(suffix)]
            if bundle + "/Info.plist" in names:
                bundles.add(bundle)
    return sorted(bundles)


def _plist(archive: zipfile.ZipFile, name: str) -> Dict[str, Any]:
    try:
        with archive.open(name) as handle:
            parsed = plistlib.load(handle)
    except KeyError as error:
        raise SourceError(f"the IPA has no {name}") from error
    except Exception as error:
        raise SourceError(f"cannot parse {name}: {error}") from error
    return parsed if isinstance(parsed, dict) else {}


def inspect_ipa(path: Path) -> IpaInfo:
    """Read everything the source file needs from an IPA."""
    if not path.is_file():
        raise SourceError(f"no such IPA: {path}")
    with zipfile.ZipFile(path) as archive:
        bundles = _app_bundles(archive)
        main = next((b for b in bundles if b.endswith(".app") and b.count("/") == 1), None)
        if main is None:
            raise SourceError(
                "the IPA has no Payload/*.app - it is not an iOS application bundle"
            )
        info = _plist(archive, main + "/Info.plist")
        bundle_id = info.get("CFBundleIdentifier")
        if not isinstance(bundle_id, str) or not bundle_id:
            raise SourceError(f"{main}/Info.plist has no CFBundleIdentifier")
        short_version = info.get("CFBundleShortVersionString")
        build_version = info.get("CFBundleVersion")
        if not isinstance(short_version, str) or not short_version:
            raise SourceError(f"{main}/Info.plist has no CFBundleShortVersionString")
        if not isinstance(build_version, str) or not build_version:
            raise SourceError(f"{main}/Info.plist has no CFBundleVersion")

        entitlements: set = set()
        privacy: Dict[str, str] = {}
        for bundle in bundles:
            plist = _plist(archive, bundle + "/Info.plist")
            for key, value in plist.items():
                if key.endswith(USAGE_DESCRIPTION_SUFFIX) and isinstance(value, str):
                    privacy.setdefault(key, value)
            executable = plist.get("CFBundleExecutable")
            if not isinstance(executable, str) or not executable:
                continue
            binary_name = f"{bundle}/{executable}"
            if binary_name not in archive.namelist():
                continue
            with archive.open(binary_name) as handle:
                binary = handle.read()
            for key, value in read_entitlements(binary).items():
                # ``get-task-allow`` is dropped by AltStore when false, and a
                # true value there means a debug build - keep the key only when
                # it is meaningful.
                if key in IGNORED_ENTITLEMENTS:
                    continue
                if key == "get-task-allow" and value is False:
                    continue
                entitlements.add(key)

    return IpaInfo(
        path=path,
        size=path.stat().st_size,
        sha256=_sha256(path),
        bundle_id=bundle_id,
        short_version=short_version,
        build_version=build_version,
        original_build=info.get(ORIGINAL_BUILD_KEY)
        if isinstance(info.get(ORIGINAL_BUILD_KEY), str)
        else None,
        minimum_os=info.get("MinimumOSVersion")
        if isinstance(info.get("MinimumOSVersion"), str)
        else None,
        entitlements=sorted(entitlements),
        privacy=dict(sorted(privacy.items())),
    )


# ---------------------------------------------------------------------------
# Source file editing
# ---------------------------------------------------------------------------


def load_source(path: Path) -> Dict[str, Any]:
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as error:
        raise SourceError(f"cannot read {path}: {error}") from error
    try:
        source = json.loads(text)
    except json.JSONDecodeError as error:
        raise SourceError(f"{path} is not valid JSON: {error}") from error
    if not isinstance(source, dict):
        raise SourceError(f"{path} must be a JSON object")
    return source


def write_source(path: Path, source: Dict[str, Any]) -> None:
    text = json.dumps(source, indent=2, ensure_ascii=False) + "\n"
    path.write_text(text, encoding="utf-8", newline="\n")


def find_app(source: Dict[str, Any], bundle_id: str) -> Dict[str, Any]:
    apps = source.get("apps")
    if not isinstance(apps, list):
        raise SourceError("the source has no `apps` array")
    matches = [a for a in apps if isinstance(a, dict) and a.get("bundleIdentifier") == bundle_id]
    if not matches:
        raise SourceError(
            f"the source has no app with bundleIdentifier {bundle_id!r} "
            f"(it lists {[a.get('bundleIdentifier') for a in apps if isinstance(a, dict)]})"
        )
    if len(matches) > 1:
        raise SourceError(
            f"the source lists {bundle_id!r} twice - AltStore refuses a source with "
            "duplicate bundle identifiers"
        )
    return matches[0]


def add_app_from_template(
    source: Dict[str, Any], template_path: Path, bundle_id: str
) -> Dict[str, Any]:
    """Seed an app entry from a template, for the first publish of a source.

    AltStore refuses to decode an app whose ``versions`` array is empty, so a
    brand-new source cannot ship a half-filled app entry: it starts with
    ``apps: []`` and the first ``update --template`` run adds the entry.
    The template is either a whole source file or a single app object.
    """
    template = load_source(template_path)
    candidates = template.get("apps")
    if isinstance(candidates, list):
        matches = [a for a in candidates if isinstance(a, dict) and a.get("bundleIdentifier") == bundle_id]
        if not matches:
            raise SourceError(f"{template_path} has no app with bundleIdentifier {bundle_id!r}")
        app = dict(matches[0])
    elif template.get("bundleIdentifier") == bundle_id:
        app = dict(template)
    else:
        raise SourceError(
            f"{template_path} is neither a source file nor an app object for {bundle_id!r}"
        )
    app["versions"] = []
    apps = source.setdefault("apps", [])
    if not isinstance(apps, list):
        raise SourceError("the source has no `apps` array")
    apps.append(app)
    return app


def build_version_entry(
    info: IpaInfo,
    *,
    marketing_version: str,
    description: str,
    download_url: str,
    date: str,
) -> Dict[str, Any]:
    entry: Dict[str, Any] = {
        "version": info.short_version,
        "buildVersion": info.build_version,
        "marketingVersion": marketing_version,
        "date": date,
        "localizedDescription": description,
        "downloadURL": download_url,
        "size": info.size,
        "sha256": info.sha256,
    }
    if info.minimum_os:
        entry["minOSVersion"] = info.minimum_os
    return entry


def upsert_version(app: Dict[str, Any], entry: Dict[str, Any]) -> str:
    """Insert the entry newest-first; return ``"add"`` or ``"replace"``."""
    versions = app.setdefault("versions", [])
    if not isinstance(versions, list):
        raise SourceError("`apps[].versions` must be an array")
    key = (entry["version"], entry["buildVersion"])
    for index, existing in enumerate(versions):
        if not isinstance(existing, dict):
            continue
        if (existing.get("version"), existing.get("buildVersion")) == key:
            versions[index] = entry
            return "replace"
    versions.insert(0, entry)
    return "add"


def apply_permissions(app: Dict[str, Any], info: IpaInfo) -> None:
    app["appPermissions"] = {
        "entitlements": list(info.entitlements),
        "privacy": dict(info.privacy),
    }


def validate_source(source: Dict[str, Any]) -> List[str]:
    """Return the problems AltStore would reject this source for."""
    problems: List[str] = []
    for key in ("name", "identifier"):
        if not source.get(key):
            problems.append(f"missing source key `{key}`")
    apps = source.get("apps")
    # An empty array is a valid (if empty) source: AltStore only refuses an app
    # entry whose `versions` is empty, not a source without apps.
    if not isinstance(apps, list):
        return problems + ["`apps` is missing or is not an array"]
    seen = set()
    for app in apps:
        if not isinstance(app, dict):
            problems.append("an entry of `apps` is not an object")
            continue
        bundle_id = app.get("bundleIdentifier")
        if not bundle_id:
            problems.append("an app has no `bundleIdentifier`")
            continue
        if bundle_id in seen:
            problems.append(f"{bundle_id}: listed twice (AltStore rejects duplicates)")
        seen.add(bundle_id)
        for key in ("name", "developerName", "localizedDescription"):
            if not app.get(key):
                problems.append(f"{bundle_id}: missing `{key}`")
        category = app.get("category")
        if category and category not in {
            "developer",
            "entertainment",
            "games",
            "lifestyle",
            "other",
            "photo-video",
            "social",
            "utilities",
        }:
            problems.append(f"{bundle_id}: `category` {category!r} is not one AltStore accepts")
        permissions = app.get("appPermissions") or {}
        if not permissions.get("entitlements") and not permissions.get("privacy"):
            problems.append(
                f"{bundle_id}: no appPermissions - AltStore refuses to install when the "
                "IPA declares a permission the source does not (regenerate with `update`)"
            )
        versions = app.get("versions")
        if not isinstance(versions, list) or not versions:
            problems.append(f"{bundle_id}: no versions yet")
            continue
        seen_versions = set()
        for entry in versions:
            if not isinstance(entry, dict):
                problems.append(f"{bundle_id}: a version entry is not an object")
                continue
            for key in ("version", "downloadURL", "size", "date"):
                if entry.get(key) in (None, "", 0):
                    problems.append(f"{bundle_id}: version entry is missing `{key}`")
            key = (entry.get("version"), entry.get("buildVersion"))
            if key in seen_versions:
                problems.append(f"{bundle_id}: duplicate version/build {key[0]} ({key[1]})")
            seen_versions.add(key)
    return problems


# ---------------------------------------------------------------------------
# Command line
# ---------------------------------------------------------------------------


def _today() -> str:
    return _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def command_inspect(args: argparse.Namespace) -> int:
    info = inspect_ipa(Path(args.ipa))
    if args.json:
        print(json.dumps(info.as_dict(), indent=2, ensure_ascii=False))
        return 0
    print(f"ipa:        {info.path} ({info.size / 1048576:.1f} MiB)")
    print(f"sha256:     {info.sha256}")
    print(f"bundle:     {info.bundle_id}")
    print(f"version:    {info.short_version}")
    print(f"build:      {info.build_version}")
    if info.original_build:
        print(f"orig build: {info.original_build} (from {ORIGINAL_BUILD_KEY})")
    print(f"min iOS:    {info.minimum_os or '(not declared)'}")
    print(f"entitlements ({len(info.entitlements)}):")
    for key in info.entitlements:
        print(f"  - {key}")
    print(f"privacy descriptions ({len(info.privacy)}):")
    for key in info.privacy:
        print(f"  - {key}")
    return 0


def release_number(version: str) -> int:
    """``2.5.0`` -> ``20500``, ``2.5.0-beta.1`` -> ``20500`` (suffix ignored)."""
    match = re.match(r"^[vV]?(\d+)\.(\d+)\.(\d+)", version.strip())
    if not match:
        raise SourceError(f"cannot read a version out of {version!r} (expected X.Y.Z)")
    major, minor, patch = (int(part) for part in match.groups())
    if patch > 99 or minor > 99:
        raise SourceError(f"{version!r} does not fit the two-digit minor/patch scheme")
    return major * 10000 + minor * 100 + patch


def stamp_build(ipa: Path, output: Path, version: str) -> str:
    """Give the IPA a build number of its own, so AltStore can see updates.

    AltStore offers an update when the source's ``version`` or ``buildVersion``
    differs from the installed app's, and it *verifies* both against the IPA
    when installing. A tweak release keeps Spotify's ``9.2.2`` as its version,
    so the build number is the only field left to move: it becomes
    ``spotify build + release number`` (``920202587`` + ``20500`` =
    ``920222087``), which stays in the same numeric range Spotify itself uses.
    The original build goes into ``EeveeSpotifySpotifyBuild`` so the debug log
    and support replies can still name it.

    Idempotent: an IPA that already carries the original build is copied
    through unchanged, so re-running a publish does not keep adding offsets.
    """
    with zipfile.ZipFile(ipa) as archive:
        bundles = _app_bundles(archive)
        main = next((b for b in bundles if b.endswith(".app") and b.count("/") == 1), None)
        if main is None:
            raise SourceError(f"{ipa} has no Payload/*.app")
        plist_name = main + "/Info.plist"
        plist = _plist(archive, plist_name)
        if plist.get(ORIGINAL_BUILD_KEY):
            if output != ipa:
                output.write_bytes(ipa.read_bytes())
            return str(plist["CFBundleVersion"])

        build = plist.get("CFBundleVersion")
        if not isinstance(build, str) or not build.isdigit():
            raise SourceError(
                f"{plist_name} has CFBundleVersion {build!r}; a numeric one is needed "
                "to stamp a release on top of it"
            )
        stamped = str(int(build) + release_number(version))
        plist["CFBundleVersion"] = stamped
        plist[ORIGINAL_BUILD_KEY] = build
        payload = plistlib.dumps(plist, fmt=plistlib.FMT_BINARY)

        temporary = output.with_suffix(output.suffix + ".tmp")
        with zipfile.ZipFile(ipa) as archive, zipfile.ZipFile(temporary, "w") as target:
            for info in archive.infolist():
                if info.filename == plist_name:
                    target.writestr(info, payload)
                    continue
                with archive.open(info) as source, target.open(info, "w") as destination:
                    while True:
                        chunk = source.read(1024 * 1024)
                        if not chunk:
                            break
                        destination.write(chunk)
        temporary.replace(output)
    return stamped


def command_stamp(args: argparse.Namespace) -> int:
    source = Path(args.ipa)
    output = Path(args.output) if args.output else source
    build = stamp_build(source, output, args.release_version)
    info = inspect_ipa(output)
    print(f"stamped {output}: build {info.original_build or '?'} -> {info.build_version}")
    if info.original_build is None:
        print("  (already stamped - copied through)")
    print(f"sha256: {info.sha256}")
    return 0


def command_validate(args: argparse.Namespace) -> int:
    source = load_source(Path(args.source))
    problems = validate_source(source)
    if problems:
        for problem in problems:
            print(f"error: {problem}", file=sys.stderr)
        return 1
    apps = source["apps"]
    print(f"ok: {source['name']} - {len(apps)} app(s)")
    for app in apps:
        versions = app.get("versions") or []
        latest = versions[0] if versions else None
        if latest:
            print(
                f"  {app['bundleIdentifier']}: {len(versions)} version(s), latest "
                f"{latest.get('marketingVersion') or latest['version']} "
                f"({latest['size'] / 1048576:.1f} MiB)"
            )
        else:
            print(f"  {app['bundleIdentifier']}: no versions yet")
    return 0


def command_update(args: argparse.Namespace) -> int:
    ipa_path = Path(args.ipa)
    source_path = Path(args.source)
    info = inspect_ipa(ipa_path)
    source = load_source(source_path)
    try:
        app = find_app(source, info.bundle_id)
    except SourceError:
        if not args.template:
            raise
        app = add_app_from_template(source, Path(args.template), info.bundle_id)
        print(f"seeded {info.bundle_id} from {args.template}")

    notes = args.notes or ""
    if args.notes_file:
        notes = Path(args.notes_file).read_text(encoding="utf-8").strip()
    if not notes:
        raise SourceError("no release notes: pass --notes or --notes-file")

    date = args.date or _today()
    entry = build_version_entry(
        info,
        marketing_version=args.marketing_version,
        description=notes,
        download_url=args.download_url,
        date=date,
    )

    action = upsert_version(app, entry)
    apply_permissions(app, info)

    if args.dry_run:
        print(json.dumps(entry, indent=2, ensure_ascii=False))
        print(
            f"[dry-run] would {'replace' if action == 'replace' else 'add'} the entry for "
            f"{info.bundle_id}; source not written"
        )
        return 0

    write_source(source_path, source)
    where = "replaced the entry in place" if action == "replace" else "added at the top"
    print(f"{info.bundle_id}: {where} - {args.marketing_version} over {info.short_version}")
    print(f"wrote {source_path}")
    problem_count = len(validate_source(source))
    if problem_count:
        print(
            f"warning: `validate` still reports {problem_count} problem(s); run it for details",
            file=sys.stderr,
        )
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Read an IPA and update an AltStore / SideStore source JSON."
    )
    sub = parser.add_subparsers(dest="command", required=True)

    inspect_parser = sub.add_parser("inspect", help="print what the source would record")
    inspect_parser.add_argument("ipa")
    inspect_parser.add_argument("--json", action="store_true", help="machine-readable output")
    inspect_parser.set_defaults(func=command_inspect)

    update_parser = sub.add_parser("update", help="add or replace one version entry")
    update_parser.add_argument("--ipa", required=True)
    update_parser.add_argument("--source", required=True)
    update_parser.add_argument(
        "--marketing-version",
        required=True,
        help="the tweak version shown to users (e.g. 2.5.0); the Spotify version stays in `version`",
    )
    update_parser.add_argument("--notes", default="", help="release notes, one line per point")
    update_parser.add_argument("--notes-file", default="", help="file to read the notes from")
    update_parser.add_argument("--download-url", required=True, help="direct HTTPS link to the IPA")
    update_parser.add_argument("--date", default="", help="ISO 8601 release date (default: now, UTC)")
    update_parser.add_argument(
        "--template",
        default="",
        help="app entry (or whole source) to seed from when the source does not list the app yet",
    )
    update_parser.add_argument("--dry-run", action="store_true")
    update_parser.set_defaults(func=command_update)

    validate_parser = sub.add_parser("validate", help="check a source without an IPA")
    validate_parser.add_argument("source")
    validate_parser.set_defaults(func=command_validate)

    stamp_parser = sub.add_parser(
        "stamp", help="give an IPA a per-release CFBundleVersion so updates show up"
    )
    stamp_parser.add_argument("--ipa", required=True)
    stamp_parser.add_argument("--output", default="", help="write here instead of in place")
    stamp_parser.add_argument(
        "--release-version", required=True, help="tweak version, e.g. 2.5.0"
    )
    stamp_parser.set_defaults(func=command_stamp)

    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except SourceError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
