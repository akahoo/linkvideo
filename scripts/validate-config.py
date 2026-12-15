#!/usr/bin/env python3
"""Validate the app's startup declarations and minimum permissions (macOS)."""
from pathlib import Path
import plistlib
import subprocess
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
info = plistlib.loads((root / "DouCun/Resources/Info.plist").read_bytes())
assert info.get("CFBundleDisplayName") == "DouCun", "App display name must be DouCun."
manifest = info.get("UIApplicationSceneManifest")
assert isinstance(manifest, dict), "SwiftUI App requires an explicit scene manifest."
assert manifest.get("UIApplicationSupportsMultipleScenes") is False
assert isinstance(manifest.get("UISceneConfigurations"), dict)
assert "NSPhotoLibraryAddUsageDescription" in info
assert "分享" in info["NSPhotoLibraryUsageDescription"]
assert "NSAppTransportSecurity" not in info, "Do not introduce broad ATS exemptions."
assert info.get("UIBackgroundModes") == ["processing", "fetch"]
assert info.get("BGTaskSchedulerPermittedIdentifiers") == ["com.personal.LinkVideo.process", "com.personal.LinkVideo.refresh"]
assert info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] == ["doucun"]
project = plistlib.loads(subprocess.check_output([
    "/usr/bin/plutil", "-convert", "xml1", "-o", "-",
    str(root / "DouCun.xcodeproj/project.pbxproj"),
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
scheme = ET.parse(root / "DouCun.xcodeproj/xcshareddata/xcschemes/DouCun.xcscheme")
for reference in scheme.iter("BuildableReference"):
    assert reference.attrib["BlueprintIdentifier"] in objects
assert any(path.name == "VideoProbe.js" for path in files)
targets = {obj["name"]: obj for obj in objects.values() if obj.get("isa") == "PBXNativeTarget"}
assert set(targets) == {"DouCun", "DouCunShare", "DouCunLive"}
extension = plistlib.loads((root / "ShareExtension/Info.plist").read_bytes())
assert extension["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.share-services"
assert extension["NSExtension"]["NSExtensionAttributes"]["NSExtensionActivationRule"]["NSExtensionActivationSupportsWebURLWithMaxCount"] == 1
assert extension["DouCunAppGroupIdentifier"] == info["DouCunAppGroupIdentifier"]
assert "NSPhotoLibraryUsageDescription" not in extension
for name in ["DouCun/Resources/DouCun.entitlements", "ShareExtension/Share.entitlements"]:
    entitlements = plistlib.loads((root / name).read_bytes())
    assert entitlements["com.apple.security.application-groups"] == [info["DouCunAppGroupIdentifier"]]
for name, expected in [("DouCun", 23), ("DouCunShare", 3), ("DouCunLive", 2)]:
    phases = [objects[key] for key in targets[name]["buildPhases"] if objects[key]["isa"] == "PBXSourcesBuildPhase"]
    assert sum(len(phase["files"]) for phase in phases) == expected
copy_phases = [objects[key] for key in targets["DouCun"]["buildPhases"] if objects[key]["isa"] == "PBXCopyFilesBuildPhase"]
assert any(int(phase["dstSubfolderSpec"]) == 13 and phase["files"] for phase in copy_phases)
print(f"PASS: SwiftUI scene manifest, minimum permissions, {len(files)} project references, shared scheme.")
print("PASS: host + extension targets, App Group declarations, share activation, processing task identifier and URL entry.")
print("Configuration checks do not replace simulator or real-device testing.")
