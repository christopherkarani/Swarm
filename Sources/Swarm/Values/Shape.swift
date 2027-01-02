import Foundation

/// What a value looks like, as data: the part of a Swift type that a model and a saved run need.
public indirect enum Shape: Codable, Sendable, Hashable {
    case nothing, text, integer, number, bool, date, link, image
    case choice(String, [String])
    case list(Shape)
    case optional(Shape)
    case record(String, about: String, [Field])

    public struct Field: Codable, Sendable, Hashable {
        public let name: String
        public let about: String
        public let shape: Shape
        public init(_ name: String, _ about: String, _ shape: Shape) {
            self.name = name
            self.about = about
            self.shape = shape
        }
    }

    /// The Swift type this came from.
    public var name: String {
        switch self {
        case .nothing: "Nothing"
        case .text: "String"
        case .integer: "Int"
        case .number: "Double"
        case .bool: "Bool"
        case .date: "Date"
        case .link: "URL"
        case .image: "Image"
        case .choice(let name, _), .record(let name, _, _): name
        case .list(let item): "[\(item.name)]"
        case .optional(let item): "\(item.name)?"
        }
    }

    public var isOptional: Bool { if case .optional = self { true } else { false } }
    var unwrapped: Shape { if case .optional(let inner) = self { inner } else { self } }

    /// A value that fits and says nothing, for an agent that only pretends to work.
    package var blank: Value {
        switch self {
        case .nothing, .optional: .null
        case .text: "Test"
        case .integer, .number: 0
        case .bool: false
        case .date: "2027-01-31T09:00:00Z"
        case .link: "https://example.com"
        case .image: (try? Value(encoding: Image(Data()))) ?? .null
        case .choice(_, let names): .string(names.first ?? "")
        case .list: []
        case .record(_, _, let fields): .record(Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.shape.blank) }))
        }
    }

    /// The first thing wrong with a value, or nil if it fits.
    public func mismatch(_ value: Value, at path: String = "") -> String? {
        let place = path.isEmpty ? "the value" : "`\(path)`"
        switch (self, value) {
        case (.nothing, _), (.optional, .null): return nil
        case (.optional(let inner), _): return inner.mismatch(value, at: path)
        case (.text, .string), (.bool, .bool), (.integer, .int), (.number, .int), (.number, .number): return nil
        case (.date, .string(let text)):
            return (try? Date(text, strategy: .iso8601)) == nil ? "\(place) should be a date such as 2027-01-31T09:00:00Z, not \"\(text)\"" : nil
        case (.link, .string(let text)): return URL(string: text) == nil ? "\(place) should be a link" : nil
        case (.image, .record): return value["imageType"] == nil ? "\(place) should be an image" : nil
        case (.choice(_, let names), .string(let text)):
            return names.contains(text) ? nil : "\(place) should be one of \(names.joined(separator: ", ")), not \"\(text)\""
        case (.list(let item), .list(let items)):
            for (index, value) in items.enumerated() {
                if let problem = item.mismatch(value, at: "\(path)[\(index)]") { return problem }
            }
            return nil
        case (.record(_, _, let fields), .record(let values)):
            for field in fields {
                let inner = path.isEmpty ? field.name : "\(path).\(field.name)"
                if values[field.name] == nil, !field.shape.isOptional { return "`\(inner)` is missing" }
                if let problem = field.shape.mismatch(values[field.name] ?? .null, at: inner) { return problem }
            }
            return nil
        default: return "\(place) should be \(name), not \(value.json.prefix(60))"
        }
    }

    /// The shape as strict JSON Schema, as Claude and OpenAI-compatible services accept it.
    public var schema: Value {
        switch self {
        case .nothing: ["type": "null"]
        case .text: ["type": "string"]
        case .integer: ["type": "integer"]
        case .number: ["type": "number"]
        case .bool: ["type": "boolean"]
        case .date: ["type": "string", "format": "date-time"]
        case .link: ["type": "string", "format": "uri"]
        case .image: ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
        case .choice(_, let names): ["type": "string", "enum": .list(names.map(Value.string))]
        case .list(let item): ["type": "array", "items": item.schema]
        case .optional(let inner): ["anyOf": [inner.schema, ["type": "null"]]]
        case .record(_, let about, let fields):
            .record([
                "type": "object",
                "properties": .record(Dictionary(uniqueKeysWithValues: fields.map { ($0.name, Shape.describe($0.shape.schema, $0.about)) })),
                "required": .list(fields.map { .string($0.name) }),
                "additionalProperties": false,
            ].merging(about.isEmpty ? [:] : ["description": .string(about)]) { $1 })
        }
    }

    private static func describe(_ schema: Value, _ about: String) -> Value {
        guard !about.isEmpty, case .record(var fields) = schema else { return schema }
        fields["description"] = .string(about)
        return .record(fields)
    }
}
