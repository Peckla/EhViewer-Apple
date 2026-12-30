import CryptoKit
import Foundation

/// BitTorrent hashes the original bencoded `info` dictionary, including its delimiters.
enum TorrentMagnet {
    private static let fullHashSuffix = #/(?:^|[^0-9a-fA-F])([0-9a-fA-F]{40})\.torrent$/#

    /// Android can build a magnet immediately when the tracker URL carries the full v1 hash.
    static func link(from url: URL, name: String, galleryID: Int64) -> String? {
        guard url.host?.lowercased() == "ehtracker.org",
              let match = url.lastPathComponent.firstMatch(of: fullHashSuffix) else { return nil }
        return link(topics: ["xt=urn:btih:\(match.1.lowercased())"], name: name, galleryID: galleryID)
    }

    static func link(for data: Data, name: String, galleryID: Int64) -> String? {
        var metainfo = BencodeCursor(data)
        guard let root = metainfo.dictionaryEntries(depth: 0), metainfo.isAtEnd,
              let infoRange = root["info"], metainfo.bytes[infoRange.lowerBound] == 100 else { return nil }
        let info = metainfo.bytes[infoRange]
        var metadata = BencodeCursor(info)
        guard let entries = metadata.dictionaryEntries(depth: 0), metadata.isAtEnd else { return nil }

        var topics: [String] = []
        if let metaVersion = entries["meta version"] {
            guard metadata.bytes[metaVersion].elementsEqual("i2e".utf8) else { return nil }
            let hash = SHA256.hash(data: Data(info))
            topics.append("xt=urn:btmh:1220\(hex(hash))")
        }
        // V1 and hybrid torrents have the v1 piece hashes. Pure v2 torrents do not.
        if entries["pieces"] != nil {
            let hash = Insecure.SHA1.hash(data: Data(info))
            topics.insert("xt=urn:btih:\(hex(hash))", at: 0)
        }
        guard !topics.isEmpty else { return nil }
        return link(topics: topics, name: name, galleryID: galleryID)
    }

    private static func link(topics: [String], name: String, galleryID: Int64) -> String {
        var parameters = topics
        if !name.isEmpty { parameters.append("dn=\(escape(name))") }
        if galleryID > 0 {
            // Use the gallery's public announce URL. Never copy a personalized tracker or URL.
            parameters.append("tr=\(escape("https://ehtracker.org/\(galleryID)/announce"))")
        }
        return "magnet:?" + parameters.joined(separator: "&")
    }

    private static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func escape(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

/// Walks bencode without re-encoding dictionaries or interpreting binary string values as text.
private struct BencodeCursor {
    let bytes: [UInt8]
    private var offset = 0
    var isAtEnd: Bool { offset == bytes.count }
    private var next: UInt8? { isAtEnd ? nil : bytes[offset] }

    init<S: Sequence>(_ bytes: S) where S.Element == UInt8 { self.bytes = Array(bytes) }

    mutating func dictionaryEntries(depth: Int) -> [String: Range<Int>]? {
        guard depth < 64, next == 100 else { return nil } // d
        offset += 1
        var entries: [String: Range<Int>] = [:]
        while next != 101 { // e
            guard let keyRange = stringRange() else { return nil }
            let start = offset
            guard skipValue(depth: depth + 1) else { return nil }
            if let key = String(bytes: bytes[keyRange], encoding: .utf8) {
                guard entries.updateValue(start..<offset, forKey: key) == nil else { return nil }
            }
        }
        offset += 1
        return entries
    }

    private mutating func skipValue(depth: Int) -> Bool {
        guard depth < 64 else { return false }
        switch next {
        case 100: // d
            return dictionaryEntries(depth: depth) != nil
        case 108: // l
            offset += 1
            while next != 101 {
                guard skipValue(depth: depth + 1) else { return false }
            }
            offset += 1
            return true
        case 105: // i
            offset += 1
            if next == 45 { offset += 1 }
            let start = offset
            while let digit = next, (48...57).contains(digit) { offset += 1 }
            guard offset > start, next == 101 else { return false }
            offset += 1
            return true
        default:
            return stringRange() != nil
        }
    }

    private mutating func stringRange() -> Range<Int>? {
        let start = offset
        while let digit = next, (48...57).contains(digit) { offset += 1 }
        guard offset > start, next == 58,
              let length = Int(String(decoding: bytes[start..<offset], as: UTF8.self)) else { return nil }
        offset += 1
        guard length <= bytes.count - offset else { return nil }
        let range = offset..<(offset + length)
        offset += length
        return range
    }
}
