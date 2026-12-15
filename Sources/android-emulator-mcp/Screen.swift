import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Screenshots

func pngSize(_ png: Data) -> (width: Int, height: Int)? {
    guard png.count >= 24 else { return nil }
    let bytes = [UInt8](png.prefix(24))
    func be(_ offset: Int) -> Int { bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) } }
    return (be(16), be(20))
}

/// Downscale so the long edge is at most `maxSize`. Returns the original if already small enough.
func downscale(_ png: Data, maxSize: Int) -> Data {
    guard let size = pngSize(png), max(size.width, size.height) > maxSize,
          let source = CGImageSourceCreateWithData(png as CFData, nil)
    else { return png }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSize,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return png }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { return png }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? output as Data : png
}

// MARK: - UI hierarchy

private func quoted(_ s: String) -> String {
    let escaped = s
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
    return "\"\(escaped)\""
}

/// Turns a uiautomator XML dump into one compact line per meaningful node.
private final class UITreeBuilder: NSObject, XMLParserDelegate {
    var lines: [String] = []
    private var depth = 0

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes a: [String: String]
    ) {
        guard elementName == "node" else { return }
        let myDepth = depth
        depth += 1

        var flags = ["clickable", "long-clickable", "scrollable", "checked", "selected", "focused"]
            .filter { a[$0] == "true" }
        if a["enabled"] == "false" { flags.append("disabled") }
        if a["password"] == "true" { flags.append("password") }

        let text = a["text"] ?? ""
        let desc = a["content-desc"] ?? ""
        var id = a["resource-id"] ?? ""
        if let range = id.range(of: ":id/") { id = String(id[range.upperBound...]) }
        if text.isEmpty && desc.isEmpty && id.isEmpty && flags.isEmpty { return }

        var parts = [String((a["class"] ?? "node").split(separator: ".").last ?? "node")]
        if !text.isEmpty { parts.append(quoted(text)) }
        if !desc.isEmpty { parts.append("desc=\(quoted(desc))") }
        if !id.isEmpty { parts.append("id=\(id)") }
        // bounds="[x1,y1][x2,y2]"
        let n = (a["bounds"] ?? "")
            .split(whereSeparator: { "[],".contains($0) })
            .compactMap { Int($0) }
        if n.count == 4 {
            parts.append("bounds=[\(n[0]),\(n[1])][\(n[2]),\(n[3])]")
            parts.append("center=(\((n[0] + n[2]) / 2),\((n[1] + n[3]) / 2))")
        }
        if !flags.isEmpty { parts.append("{\(flags.joined(separator: ","))}") }
        lines.append(String(repeating: " ", count: myDepth) + parts.joined(separator: " "))
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if elementName == "node" { depth -= 1 }
    }
}

func compactUITree(_ xml: Data) throws -> String {
    let builder = UITreeBuilder()
    let parser = XMLParser(data: xml)
    parser.delegate = builder
    guard parser.parse() else {
        throw ToolError("Could not parse the UI dump: \(parser.parserError?.localizedDescription ?? "unknown error")")
    }
    return builder.lines.joined(separator: "\n")
}
