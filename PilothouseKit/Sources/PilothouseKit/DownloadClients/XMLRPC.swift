import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Minimal XML-RPC values, encoder and parser (enough for rTorrent).
public enum XMLRPCValue: Sendable, Hashable {
    case int(Int64)
    case bool(Bool)
    case string(String)
    case double(Double)
    case base64(Data)
    case array([XMLRPCValue])
    case `struct`([String: XMLRPCValue])
    case dateTime(String)
    case nil_

    public var stringValue: String? {
        switch self {
        case .string(let s), .dateTime(let s): s
        case .int(let i): String(i)
        case .double(let d): String(d)
        case .bool(let b): b ? "1" : "0"
        default: nil
        }
    }
    public var int64Value: Int64? {
        switch self {
        case .int(let i): i
        case .bool(let b): b ? 1 : 0
        case .double(let d): Int64(d)
        case .string(let s): Int64(s)
        default: nil
        }
    }
    public var intValue: Int? { int64Value.map { Int(truncatingIfNeeded: $0) } }
    public var arrayValue: [XMLRPCValue]? { if case .array(let a) = self { return a }; return nil }
    public subscript(index: Int) -> XMLRPCValue? { arrayValue.flatMap { $0.indices.contains(index) ? $0[index] : nil } }
}

extension XMLRPCValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(Int64(value)) }
    public init(arrayLiteral elements: XMLRPCValue...) { self = .array(elements) }
}

public struct XMLRPCFault: Error, LocalizedError, Sendable {
    public var code: Int
    public var message: String
    public var errorDescription: String? { "XML-RPC fault \(code): \(message)" }
}

enum XMLRPC {
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default: out.append(c)
            }
        }
        return out
    }

    static func encode(_ v: XMLRPCValue) -> String {
        switch v {
        case .int(let i): return "<value><i8>\(i)</i8></value>"
        case .bool(let b): return "<value><boolean>\(b ? 1 : 0)</boolean></value>"
        case .string(let s): return "<value><string>\(escape(s))</string></value>"
        case .double(let d): return "<value><double>\(d)</double></value>"
        case .base64(let d): return "<value><base64>\(d.base64EncodedString())</base64></value>"
        case .dateTime(let s): return "<value><dateTime.iso8601>\(escape(s))</dateTime.iso8601></value>"
        case .nil_: return "<value><string></string></value>"
        case .array(let a): return "<value><array><data>" + a.map(encode).joined() + "</data></array></value>"
        case .struct(let m):
            // Sorted: deterministic, and puts `methodName` before `params` (rTorrent's multicall requires it).
            return "<value><struct>" + m.sorted(by: { $0.key < $1.key }).map { "<member><name>\(escape($0.key))</name>\(encode($0.value))</member>" }.joined()
                + "</struct></value>"
        }
    }

    static func request(_ method: String, _ params: [XMLRPCValue]) -> Data {
        // rTorrent ≥ 0.9 wants i8 for 64-bit values but accepts i4/i8 alike; i8 keeps sizes exact.
        let body = "<?xml version=\"1.0\"?><methodCall><methodName>\(escape(method))</methodName><params>"
            + params.map { "<param>\(encode($0))</param>" }.joined() + "</params></methodCall>"
        return Data(body.utf8)
    }

    /// Parses a `methodResponse`, throwing `XMLRPCFault` for faults.
    static func parseResponse(_ data: Data) throws -> XMLRPCValue {
        let parser = Parser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse(), let root = parser.result else {
            let snippet = String(decoding: data.prefix(160), as: UTF8.self)
            throw APIError.decoding("XML-RPC: \(xml.parserError?.localizedDescription ?? "invalid response") — \(snippet)")
        }
        if parser.isFault {
            var code = 0, message = "fault"
            if case .struct(let m) = root {
                code = m["faultCode"]?.intValue ?? 0
                message = m["faultString"]?.stringValue ?? message
            }
            throw XMLRPCFault(code: code, message: message)
        }
        return root
    }

    /// Stack-based SAX parser for XML-RPC values.
    final class Parser: NSObject, XMLParserDelegate {
        private enum Frame {
            case value(type: String?, text: String, container: XMLRPCValue?)
            case array([XMLRPCValue])
            case structure([String: XMLRPCValue], name: String?)
        }
        private var stack: [Frame] = []
        private var text = ""
        var isFault = false
        var result: XMLRPCValue?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            text = ""
            switch element {
            case "fault": isFault = true
            case "value": stack.append(.value(type: nil, text: "", container: nil))
            case "array": stack.append(.array([]))
            case "struct": stack.append(.structure([:], name: nil))
            case "i4", "i8", "int", "boolean", "string", "double", "base64", "dateTime.iso8601", "nil", "ex:i8", "ex:nil":
                if case .value = stack.last { stack[stack.count - 1] = .value(type: element, text: "", container: nil) }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
            if case .value(let type, let t, let c) = stack.last { stack[stack.count - 1] = .value(type: type, text: t + string, container: c) }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            switch element {
            case "name":
                if case .structure(let m, _) = stack.last { stack[stack.count - 1] = .structure(m, name: text) }
            case "value":
                guard case .value(let type, let t, let container)? = stack.popLast() else { return }
                attach(container ?? Self.scalar(type, t))
            case "array":
                guard case .array(let a)? = stack.popLast() else { return }
                setContainer(.array(a))
            case "struct":
                guard case .structure(let m, _)? = stack.popLast() else { return }
                setContainer(.struct(m))
            default: break
            }
        }

        static func scalar(_ type: String?, _ t: String) -> XMLRPCValue {
            let trimmed = t.trimmingCharacters(in: .whitespacesAndNewlines)
            switch type {
            case "i4", "i8", "int", "ex:i8": return .int(Int64(trimmed) ?? 0)
            case "boolean": return .bool(trimmed == "1")
            case "double": return .double(Double(trimmed) ?? 0)
            case "base64": return .base64(Data(base64Encoded: t.filter { !$0.isWhitespace }) ?? Data())
            case "dateTime.iso8601": return .dateTime(trimmed)
            case "nil", "ex:nil": return .nil_
            default: return .string(t)           // <string> or untyped
            }
        }

        /// A finished array/struct becomes the content of its enclosing `<value>`.
        private func setContainer(_ v: XMLRPCValue) {
            if case .value(let type, let t, _) = stack.last {
                stack[stack.count - 1] = .value(type: type, text: t, container: v)
            } else {
                attach(v)
            }
        }

        private func attach(_ v: XMLRPCValue) {
            switch stack.last {
            case .array(var a)?:
                a.append(v); stack[stack.count - 1] = .array(a)
            case .structure(var m, let name)?:
                m[name ?? ""] = v; stack[stack.count - 1] = .structure(m, name: nil)
            default:
                if result == nil { result = v }
            }
        }
    }
}
