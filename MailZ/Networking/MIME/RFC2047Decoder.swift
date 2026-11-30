import Foundation

nonisolated enum RFC2047Decoder {
    static func decode(_ input: String) -> String {
        guard input.contains("=?") else { return input }

        let pattern = "=\\?([^?\\s]+)\\?([BbQq])\\?([^?]*)\\?="
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }

        let nsInput = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        guard !matches.isEmpty else { return input }

        var output = ""
        var cursor = 0

        for (idx, match) in matches.enumerated() {
            let matchRange = match.range
            if matchRange.location > cursor {
                let betweenRange = NSRange(location: cursor, length: matchRange.location - cursor)
                let between = nsInput.substring(with: betweenRange)
                let prevWasEncoded = idx > 0
                let isOnlyWhitespace = between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if !(prevWasEncoded && isOnlyWhitespace) {
                    output.append(between)
                }
            }

            let charset = nsInput.substring(with: match.range(at: 1))
            let encodingFlag = nsInput.substring(with: match.range(at: 2)).uppercased()
            let payload = nsInput.substring(with: match.range(at: 3))

            if let decodedPart = decodeWord(charset: charset, encodingFlag: encodingFlag, payload: payload) {
                output.append(decodedPart)
            } else {
                output.append(nsInput.substring(with: matchRange))
            }

            cursor = matchRange.location + matchRange.length
        }

        if cursor < nsInput.length {
            output.append(nsInput.substring(from: cursor))
        }

        return output
    }

    static func encodeUTF8Base64IfNeeded(_ value: String) -> String {
        guard !value.canBeConverted(to: .ascii) else { return value }
        let utf8Data = Data(value.utf8)
        let chunkSize = 42
        var chunks: [String] = []
        var offset = 0
        while offset < utf8Data.count {
            let end = min(offset + chunkSize, utf8Data.count)
            let slice = utf8Data[offset..<end]
            chunks.append("=?UTF-8?B?\(slice.base64EncodedString())?=")
            offset = end
        }
        return chunks.joined(separator: "\r\n ")
    }

    private static func decodeWord(charset: String, encodingFlag: String, payload: String) -> String? {
        let data: Data?
        if encodingFlag == "B" {
            data = Data(base64Encoded: payload, options: [.ignoreUnknownCharacters])
        } else if encodingFlag == "Q" {
            data = decodeQuotedPrintableWord(payload)
        } else {
            return nil
        }
        guard let data else { return nil }
        return decodeString(from: data, charset: charset)
    }

    private static func decodeQuotedPrintableWord(_ text: String) -> Data {
        var bytes: [UInt8] = []
        let chars = Array(text.utf8)
        var i = 0
        while i < chars.count {
            let b = chars[i]
            if b == 0x5F { // '_'
                bytes.append(0x20)
                i += 1
            } else if b == 0x3D, i + 2 < chars.count { // '='
                let hexString = String(bytes: [chars[i + 1], chars[i + 2]], encoding: .ascii) ?? ""
                if let val = UInt8(hexString, radix: 16) {
                    bytes.append(val)
                    i += 3
                    continue
                }
                bytes.append(b)
                i += 1
            } else {
                bytes.append(b)
                i += 1
            }
        }
        return Data(bytes)
    }

    static func decodeString(from data: Data, charset: String) -> String {
        let encoding = stringEncoding(for: charset)
        if let str = String(data: data, encoding: encoding) {
            return str
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func stringEncoding(for charset: String) -> String.Encoding {
        let normalized = charset.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "utf-8", "utf8": return .utf8
        case "us-ascii", "ascii": return .ascii
        case "iso-8859-1", "latin1": return .isoLatin1
        case "iso-8859-2", "latin2": return .isoLatin2
        case "windows-1250", "cp1250": return .windowsCP1250
        case "windows-1252", "cp1252": return .windowsCP1252
        default:
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let nsEncoding = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
                return String.Encoding(rawValue: nsEncoding)
            }
            return .utf8
        }
    }
}
