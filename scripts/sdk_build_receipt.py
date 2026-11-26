"""Attribute reader builds and validate staged bytes against the local SDK source."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import shutil
import tempfile
import tomllib

TARGET = "wasm32-unknown-unknown"
LOCAL_SOURCE = "monorepo:forks/c2pa-rs/sdk"


def sdk_identity(manifest: Path) -> dict:
    """Fingerprint the same versioned source inputs as provenance's build.rs."""
    root = manifest.resolve().parent.parent
    package = tomllib.loads(manifest.read_text())["package"]
    version = package["version"]
    if isinstance(version, dict) and version.get("workspace"):
        version = tomllib.loads((root / "Cargo.toml").read_text())["workspace"]["package"]["version"]
    files = [root / name for name in ("Cargo.toml", "sdk/Cargo.toml", "macros/Cargo.toml")]
    files += [p for name in ("sdk/src", "macros/src")
              for p in (root / name).rglob("*") if p.is_file()]
    digest = hashlib.sha256(b"inreality-sdk-source-v1\0")
    for path in sorted(files):
        name, data = path.relative_to(root).as_posix().encode(), path.read_bytes()
        digest.update(len(name).to_bytes(8, "big") + name + len(data).to_bytes(8, "big") + data)
    return {"sdk_version": version, "sdk_source_sha256": digest.hexdigest()}


def artifact_digests(directory: Path) -> dict:
    """Bind the generated JavaScript and WASM as one staged reader pair."""
    return {name: hashlib.sha256((directory / name).read_bytes()).hexdigest()
            for name in ("c2pa_view.js", "c2pa_view_bg.wasm")}


def make_receipt(metadata: dict, directory: Path, expected_sdk: Path) -> dict:
    """Record Cargo's actual source/features, distinguishing every path override."""
    sdk, = [p for p in metadata["packages"] if p["name"] == "c2pa"]
    node, = [n for n in metadata["resolve"]["nodes"] if n["id"] == sdk["id"]]
    manifest = Path(sdk["manifest_path"]).resolve()
    source = sdk["source"] or (
        LOCAL_SOURCE if manifest == expected_sdk.resolve() else f"path:{manifest}")
    identity = sdk_identity(manifest)
    if sdk["version"] != identity["sdk_version"]:
        raise ValueError("resolved SDK version differs from its source manifest")
    return {
        "schema_version": 1, "target": TARGET, "sdk_source": source, **identity,
        "sdk_features": sorted(node["features"]),
        "viewer_features": sorted(next(n["features"] for n in metadata["resolve"]["nodes"]
                                       if n["id"] == metadata["resolve"]["root"])),
        "artifacts": artifact_digests(directory),
    }


def expected_local_receipt(directory: Path, expected_sdk: Path, viewer_manifest: Path) -> dict:
    """Resolve the intended local build in scratch, preserving the shipped lock.

    Cargo owns feature expansion. The scratch lock may lose only the C2PA Git
    source line; any other dependency change requires an explicit lock repair.
    """
    original = viewer_manifest.with_name("Cargo.lock").read_bytes()
    sdk, = [p for p in tomllib.loads(original.decode())["package"] if p["name"] == "c2pa"]
    normalized = original
    if sdk.get("source") is not None:
        source_line = f'source = "{sdk["source"]}"\n'.encode()
        if original.count(source_line) != 1:
            raise ValueError("unexpected C2PA lock source count")
        normalized = original.replace(source_line, b"", 1)
    with tempfile.TemporaryDirectory(prefix="reader-sdk-") as temp:
        scratch = Path(temp)
        shutil.copyfile(viewer_manifest, scratch / "Cargo.toml")
        (scratch / "Cargo.lock").write_bytes(original)
        (scratch / "src").mkdir()
        (scratch / "src/lib.rs").write_text("")
        patch = 'patch."https://github.com/in-reality/c2pa-rs".c2pa.path=' + json.dumps(str(expected_sdk.resolve().parent))
        metadata = json.loads(subprocess.check_output([
            "cargo", "metadata", "--offline", "--format-version", "1", "--filter-platform", TARGET,
            "--manifest-path", str(scratch / "Cargo.toml"), "--config", patch,
            "--features", "claim-resource-binding",
        ], cwd=viewer_manifest.parent))
        if (scratch / "Cargo.lock").read_bytes() != normalized:
            raise ValueError("unexpected viewer dependency drift during receipt validation")
        expected = make_receipt(metadata, directory, expected_sdk)
        if expected["sdk_source"] != LOCAL_SOURCE:
            raise ValueError("intended local SDK did not resolve")
        return expected


def validate_local_receipt(receipt: dict, directory: Path, expected_sdk: Path,
                           viewer_manifest: Path) -> None:
    """Require exact source, features and bytes from the intended local build.

    This checks build provenance fields, not a signed attestation. Runtime trust
    and permission to use any credential remain separate per-read decisions.
    """
    if receipt != expected_local_receipt(directory, expected_sdk, viewer_manifest):
        raise ValueError("reader attribution differs from the intended local SDK build")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("expected_sdk", type=Path)
    parser.add_argument("--features")
    args = parser.parse_args()
    command = ["cargo", "metadata", "--locked", "--format-version", "1",
               "--filter-platform", TARGET]
    if args.features:
        command.extend(["--features", args.features])
    receipt = make_receipt(json.loads(subprocess.check_output(command)),
                           args.directory, args.expected_sdk)
    (args.directory / "sdk-build.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps(receipt))


if __name__ == "__main__":
    main()
