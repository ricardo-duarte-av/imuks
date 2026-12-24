/// A gomuks payload that can be read from JSON. Lenient, as gomuks evolves: unknown fields are ignored,
/// and an optional field that is null or of the wrong type reads as its default. Only a missing
/// identifier is an error.
public protocol JSONDecodable {
    init(json: JSONValue) throws
}

public struct MissingFieldError: Error, Equatable {
    public let type: String
    public let field: String
}

extension JSONValue {
    func required<T>(_ key: String, in type: Any.Type, _ read: (JSONValue) -> T?) throws -> T {
        guard let value = self[key].flatMap(read) else {
            throw MissingFieldError(type: "\(type)", field: key)
        }
        return value
    }

    func string(_ key: String) -> String? { self[key]?.string }
    func int(_ key: String) -> Int { self[key]?.int ?? 0 }
    func int64(_ key: String) -> Int64 { self[key]?.int64 ?? 0 }
    func bool(_ key: String) -> Bool { self[key]?.bool ?? false }
    func object(_ key: String) -> JSONObject? { self[key]?.object }
    func strings(_ key: String) -> [String]? { self[key]?.array?.compactMap(\.string) }

    func value<T: JSONDecodable>(_ key: String) throws -> T? {
        guard let value = self[key], !value.isNull else { return nil }
        return try T(json: value)
    }

    func list<T: JSONDecodable>(_ key: String) throws -> [T] {
        try (self[key]?.array ?? []).map(T.init(json:))
    }

    func map<T: JSONDecodable>(_ key: String) throws -> [String: T] {
        try (self[key]?.object ?? [:]).mapValues(T.init(json:))
    }

    func listMap<T: JSONDecodable>(_ key: String) throws -> [String: [T]] {
        try (self[key]?.object ?? [:]).mapValues { try ($0.array ?? []).map(T.init(json:)) }
    }
}
