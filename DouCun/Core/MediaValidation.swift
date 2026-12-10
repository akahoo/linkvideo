import Foundation

public enum MediaValidation {
    public static let maximumBytes: Int64 = 500 * 1024 * 1024
    public static let maximumImageBytes: Int64 = 30 * 1024 * 1024
    public static let maximumAudioBytes: Int64 = 80 * 1024 * 1024

    public static func audioFileExtension(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(64))
        if bytes.starts(with: [0x49, 0x44, 0x33]) { return "mp3" }
        if bytes.count >= 2, bytes[0] == 0xff, bytes[1] & 0xf6 == 0xf0 { return "aac" }
        if bytes.count >= 4, bytes[0] == 0xff, bytes[1] & 0xe0 == 0xe0 { return "mp3" }
        if bytes.count >= 12, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
           String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" { return "wav" }
        if hasVideoContainerHeader(data) { return "m4a" }
        if bytes.count >= 16, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp",
           ["M4A ", "M4B ", "M4P "].contains(String(bytes: bytes[8..<12], encoding: .ascii) ?? "") { return "m4a" }
        return nil
    }

    /// Container identification only. The caller must also decode/validate the complete image.
    public static func imageFileExtension(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(4096))
        if bytes.starts(with: [0xff, 0xd8, 0xff]) { return "jpg" }
        if bytes.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) { return "png" }
        if bytes.count >= 6, ["GIF87a", "GIF89a"].contains(String(bytes: bytes.prefix(6), encoding: .ascii) ?? "") { return "gif" }
        if bytes.count >= 16,
           String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
           String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP",
           ["VP8 ", "VP8L", "VP8X"].contains(String(bytes: bytes[12..<16], encoding: .ascii) ?? "") {
            let size = UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 24
            return size >= 12 ? "webp" : nil
        }
        guard bytes.count >= 16, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" else { return nil }
        let size = Int(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        guard size >= 16, size <= 4096, size % 4 == 0 else { return nil }
        let major = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
        let heic: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs"]
        var compatible = Set<String>()
        for offset in stride(from: 16, to: min(size, bytes.count) - 3, by: 4) {
            compatible.insert(String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii) ?? "")
        }
        guard !["avif", "avis"].contains(major), compatible.isDisjoint(with: ["avif", "avis"]) else { return nil }
        if heic.contains(major) || (["mif1", "msf1"].contains(major) && !compatible.isDisjoint(with: heic)) { return "heic" }
        return nil
    }

    public static func hasVideoContainerHeader(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(64))
        guard bytes.count >= 16, String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" else { return false }
        let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
        let valid: Set<String> = ["isom", "iso2", "iso3", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "M4V ", "qt  ", "MSNV", "dash"]
        return valid.contains(brand)
    }

    public static func validateResponse(status: Int, mimeType: String?, expectedBytes: Int64) throws {
        guard status == 200 else { throw DouCunError.http(status) }
        if expectedBytes > maximumBytes { throw DouCunError.tooLarge }
        if let mimeType = mimeType?.lowercased(),
           mimeType.contains("html") || mimeType.contains("json") || mimeType.contains("mpegurl") || mimeType.contains("dash+xml") {
            throw DouCunError.invalidDownload
        }
    }
}
