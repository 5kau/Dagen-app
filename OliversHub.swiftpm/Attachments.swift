import Foundation
import UIKit

/// Vedlegg i Gmail: listes i les_epost og leses av assistenten med les_vedlegg.
extension GoogleAPI {
    struct Attachment {
        let id, filename, mimeType: String
        let size: Int
    }

    /// Alle vedlegg i en melding (fra payload med format=full).
    static func attachments(in payload: [String: Any]) -> [Attachment] {
        var out: [Attachment] = []
        func walk(_ p: [String: Any]) {
            let name = p["filename"] as? String ?? ""
            let body = p["body"] as? [String: Any] ?? [:]
            if !name.isEmpty, let att = body["attachmentId"] as? String {
                out.append(.init(id: att, filename: name, mimeType: (p["mimeType"] as? String ?? "").lowercased(),
                                 size: body["size"] as? Int ?? 0))
            }
            (p["parts"] as? [[String: Any]] ?? []).forEach(walk)
        }
        walk(payload)
        return out
    }

    static func attachmentList(_ list: [Attachment]) -> String {
        guard !list.isEmpty else { return "" }
        let f = ByteCountFormatter()
        return "\n\nVedlegg (les med les_vedlegg):\n" + list.map { "- \($0.filename) (\($0.mimeType), \(f.string(fromByteCount: Int64($0.size))))" }
            .joined(separator: "\n")
    }

    /// Leser vedleggene som innholdsblokker Claude kan se: PDF som dokument, bilder som bilder, tekst som tekst.
    static func attachmentBlocks(messageId: String, filename: String?) async throws -> [[String: Any]] {
        let d = try await get("\(mailBase)/\(messageId)?format=full")
        var list = attachments(in: d["payload"] as? [String: Any] ?? [:])
        if let filename, !filename.isEmpty {
            list = list.filter { $0.filename.localizedCaseInsensitiveContains(filename) }
        }
        guard !list.isEmpty else { return [["type": "text", "text": "Fant ingen vedlegg med det navnet i denne e-posten."]] }

        var blocks: [[String: Any]] = []
        var total = 0, skipped: [String] = []
        for a in list.prefix(3) {
            if a.size > 15_000_000 || total + a.size > 25_000_000 { skipped.append("\(a.filename) (for stor)"); continue }
            let raw = try await get("\(mailBase)/\(messageId)/attachments/\(a.id)")
            guard let s = raw["data"] as? String, var data = Data(base64URL: s) else { skipped.append(a.filename); continue }
            total += data.count
            let type = a.mimeType.isEmpty ? guessType(a.filename) : a.mimeType
            if type == "application/pdf" {
                blocks.append(["type": "text", "text": "Vedlegg: \(a.filename)"])
                blocks.append(["type": "document", "title": a.filename,
                               "source": ["type": "base64", "media_type": "application/pdf", "data": data.base64EncodedString()]])
            } else if type.hasPrefix("image/") {
                var media = type
                if !["image/jpeg", "image/png", "image/gif", "image/webp"].contains(type) || data.count > 3_500_000 {
                    guard let img = UIImage(data: data), let small = img.downscaled(maxSide: 1568).jpegData(compressionQuality: 0.8)
                    else { skipped.append("\(a.filename) (ukjent bildeformat)"); continue }
                    data = small; media = "image/jpeg"
                }
                blocks.append(["type": "text", "text": "Vedlegg: \(a.filename)"])
                blocks.append(["type": "image", "source": ["type": "base64", "media_type": media, "data": data.base64EncodedString()]])
            } else if type.hasPrefix("text/") || type.contains("json") || type.contains("csv") || type.contains("calendar") {
                blocks.append(["type": "text", "text": "Vedlegg: \(a.filename)\n\n" + String(decoding: data.prefix(60_000), as: UTF8.self)])
            } else {
                skipped.append("\(a.filename) (\(type) kan ikke leses)")
            }
        }
        if list.count > 3 { skipped.append(contentsOf: list.dropFirst(3).map(\.filename)) }
        if !skipped.isEmpty { blocks.append(["type": "text", "text": "Ikke lest: " + skipped.joined(separator: ", ")]) }
        if blocks.isEmpty { blocks = [["type": "text", "text": "Ingen av vedleggene kunne leses."]] }
        return blocks
    }

    static func guessType(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": "application/pdf"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "heic": "image/heic"
        case "txt": "text/plain"
        case "csv": "text/csv"
        default: "application/octet-stream"
        }
    }
}

extension UIImage {
    /// Krymper bildet så lengste side er høyst maxSide (Claude ser ikke mer enn ca. 1568 px uansett).
    func downscaled(maxSide: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let scale = maxSide / longest
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}
