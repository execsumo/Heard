import Foundation

public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var path: String
    public var headers: [String: String]
    public var body: Data
    
    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
    
    public init<T: Encodable>(status: Int, json: T) {
        self.status = status
        self.headers = ["Content-Type": "application/json"]
        self.body = (try? JSONCoding.encoder.encode(json)) ?? Data()
        self.headers["Content-Length"] = "\(self.body.count)"
    }
    
    public func serialize() -> Data {
        var data = Data()
        var statusText = "OK"
        switch status {
        case 200: statusText = "OK"
        case 201: statusText = "Created"
        case 204: statusText = "No Content"
        case 400: statusText = "Bad Request"
        case 403: statusText = "Forbidden"
        case 404: statusText = "Not Found"
        case 500: statusText = "Internal Server Error"
        default: statusText = "Unknown"
        }
        
        var headerLines = "HTTP/1.1 \(status) \(statusText)\r\n"
        var finalHeaders = headers
        if finalHeaders["Content-Length"] == nil && !body.isEmpty {
            finalHeaders["Content-Length"] = "\(body.count)"
        }
        finalHeaders["Connection"] = "close"
        
        for (key, value) in finalHeaders {
            headerLines += "\(key): \(value)\r\n"
        }
        headerLines += "\r\n"
        
        data.append(contentsOf: headerLines.utf8)
        data.append(body)
        return data
    }
}

public enum HTTPParserError: Error {
    case incomplete
    case invalidRequestLine
    case invalidHeader
}

public struct HTTPParser {
    /// Maximum header section accepted before the request line's body
    /// starts. A peer that never sends the header terminator gets a 400
    /// once this is exceeded instead of buffering without bound.
    static let maxHeaderSize = 64 * 1024
    /// Maximum request body (`Content-Length`) accepted. Every legitimate
    /// client of this socket sends small JSON bodies.
    static let maxBodySize = 1024 * 1024

    public var buffer = Data()
    
    public init() {}
    
    public mutating func append(_ data: Data) {
        buffer.append(data)
    }
    
    public mutating func parse() throws -> HTTPRequest? {
        guard let headerEndRange = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            guard buffer.count <= Self.maxHeaderSize else {
                throw HTTPParserError.invalidHeader
            }
            return nil
        }
        
        let headerSize = buffer.distance(from: buffer.startIndex, to: headerEndRange.lowerBound)
        guard headerSize <= Self.maxHeaderSize else {
            throw HTTPParserError.invalidHeader
        }
        
        let headerData = buffer.subdata(in: buffer.startIndex..<headerEndRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            throw HTTPParserError.invalidRequestLine
        }
        
        let lines = headerString.components(separatedBy: "\r\n")
        guard !lines.isEmpty else {
            throw HTTPParserError.invalidRequestLine
        }
        
        let requestLine = lines[0].components(separatedBy: " ")
        guard requestLine.count >= 2, !requestLine[0].isEmpty, !requestLine[1].isEmpty else {
            throw HTTPParserError.invalidRequestLine
        }
        
        let method = requestLine[0]
        let path = requestLine[1]
        
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard !line.isEmpty else { continue }
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2 else {
                throw HTTPParserError.invalidHeader
            }
            let key = String(parts[0]).trimmingCharacters(in: .whitespaces).lowercased()
            guard !key.isEmpty else {
                throw HTTPParserError.invalidHeader
            }
            // A second Content-Length is ambiguous framing: refuse it
            // rather than silently keeping whichever arrived last.
            guard !(key == "content-length" && headers[key] != nil) else {
                throw HTTPParserError.invalidHeader
            }
            headers[key] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        
        // Chunked bodies have no decoder here; treating one as an empty
        // body would misroute the request, so refuse the framing outright.
        guard headers["transfer-encoding"] == nil else {
            throw HTTPParserError.invalidHeader
        }
        
        var bodyLength = 0
        if let contentLengthStr = headers["content-length"] {
            bodyLength = try Self.parseContentLength(contentLengthStr)
        }
        
        let bodyStartIndex = headerEndRange.upperBound
        let bodyStartOffset = buffer.distance(from: buffer.startIndex, to: bodyStartIndex)
        if buffer.count - bodyStartOffset < bodyLength {
            return nil // Need more body data
        }
        
        let bodyEndIndex = buffer.index(bodyStartIndex, offsetBy: bodyLength)
        let body = buffer.subdata(in: bodyStartIndex..<bodyEndIndex)
        
        buffer.removeSubrange(buffer.startIndex..<bodyEndIndex)
        
        return HTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    /// Strict `Content-Length` parsing: ASCII digits only, capped at
    /// `maxBodySize`. Accumulation bails out before exceeding the cap, so
    /// arbitrarily long digit strings cannot overflow `Int`, and signs or
    /// other characters are rejected instead of being coerced or ignored.
    /// (A negative length previously formed an inverted range and trapped,
    /// killing the host process.)
    static func parseContentLength(_ value: String) throws -> Int {
        guard !value.isEmpty else {
            throw HTTPParserError.invalidHeader
        }
        var result = 0
        for byte in value.utf8 {
            guard byte >= 48, byte <= 57 else {
                throw HTTPParserError.invalidHeader
            }
            let digit = Int(byte - 48)
            guard result <= (maxBodySize - digit) / 10 else {
                throw HTTPParserError.invalidHeader
            }
            result = result * 10 + digit
        }
        return result
    }
}
