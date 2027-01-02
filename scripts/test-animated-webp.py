#!/usr/bin/env python3
"""Run the production ImageIO conversion on synthetic red/blue WebP fixtures."""
import tempfile
from pathlib import Path
import subprocess
s=(Path(__file__).resolve().parents[1]/'DouCun/App/VideoStore.swift').read_text()
s=s[s.index('struct TemporaryMedia'):s.index('struct AlbumResavePrompt')]+s[s.index('enum ImageSupport'):s.index('@MainActor\nfinal class VideoStore')]
h='''import Foundation
import ImageIO
import UniformTypeIdentifiers
enum MediaKind {case image, video}
struct MediaOperationError:Error {let message:String}
enum DouCunError:Error {case invalidImage}
enum TransferFiles {
static func newURL(extension suffix:String)throws->URL {URL(fileURLWithPath:"out."+suffix)}
static func remove(_ u:URL){try? FileManager.default.removeItem(at:u)}
}
'''
t='''
for name in ["test","still"] {
    let url = URL(fileURLWithPath: name + ".webp")
    let original = try Data(contentsOf: url)
    let out = try ImageSupport.photosResource(TemporaryMedia(url: url, kind: .image, bytes: 0))
    let result = CGImageSourceCreateWithURL(out as CFURL, nil)!
    if name == "still" {
        precondition(out.pathExtension == "jpg" && CGImageSourceGetCount(result) == 1)
    } else {
        precondition(out == url && CGImageSourceGetCount(result) == 2)
        let saved = try Data(contentsOf: out)
        precondition(saved == original)
    }
    print("PASS", name, out.pathExtension, CGImageSourceGetCount(result))
}
'''
import base64
with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    (root/"test.webp").write_bytes(base64.b64decode("UklGRoQAAABXRUJQVlA4WAoAAAACAAAADwAADwAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAAAAAAAAAA8AAA8AAHgAAAJWUDhMDwAAAC8PwAMABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAA8AAA8AABgBAAJWUDhMDwAAAC8PwAMABxDR//4HIqL/AQA="))
    (root/"still.webp").write_bytes(base64.b64decode("UklGRhwAAABXRUJQVlA4TA8AAAAvD8ADAAcQ/Y/+ByKi/wEA"))
    (root/"test.swift").write_text(h+s+t)
    subprocess.run(["xcrun", "swift", "test.swift"], cwd=root, check=True)
