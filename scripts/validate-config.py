#!/usr/bin/env python3
"""Validate the app's startup declarations and minimum permissions (macOS)."""
from pathlib import Path
import plistlib
import subprocess
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
info = plistlib.loads((root / "LinkVideo/Resources/Info.plist").read_bytes())
assert info.get("CFBundleDisplayName") == "DouCun", "App display name must be DouCun."
manifest = info.get("UIApplicationSceneManifest")
assert isinstance(manifest, dict), "SwiftUI App requires an explicit scene manifest."
assert manifest.get("UIApplicationSupportsMultipleScenes") is False
assert isinstance(manifest.get("UISceneConfigurations"), dict)
assert "NSPhotoLibraryAddUsageDescription" in info
assert "NSPhotoLibraryUsageDescription" not in info, "App needs only add-only Photos access."
assert "NSAppTransportSecurity" not in info, "Do not introduce broad ATS exemptions."
project = plistlib.loads(subprocess.check_output([
    "/usr/bin/plutil", "-convert", "xml1", "-o", "-",
    str(root / "LinkVideo.xcodeproj/project.pbxproj"),
]))
objects = project["objects"]
files = []

def visit(identifier, base):
    obj = objects[identifier]
    if obj["isa"] == "PBXGroup":
        folder = base / obj.get("path", "")
        for child in obj.get("children", []):
            visit(child, folder)
    elif obj["isa"] == "PBXFileReference" and obj.get("sourceTree") == "<group>":
        path = base / obj["path"]
        assert path.is_file() or (path.suffix == '.xcassets' and path.is_dir()), f"Missing project resource: {path}"
        files.append(path)

visit(objects[project["rootObject"]]["mainGroup"], root)
scheme = ET.parse(root / "LinkVideo.xcodeproj/xcshareddata/xcschemes/LinkVideo.xcscheme")
for reference in scheme.iter("BuildableReference"):
    assert reference.attrib["BlueprintIdentifier"] in objects
assert any(path.name == "VideoProbe.js" for path in files)
print(f"PASS: SwiftUI scene manifest, minimum permissions, {len(files)} project references, shared scheme.")
print("Configuration checks do not replace simulator or real-device testing.")
