import Testing

@testable import GomuksProtocol

struct JSONValueTests {
    @Test func parsesEveryKind() throws {
        let json = try JSONValue(parsing: #" {"a":[1,-2.5,1e3,true,false,null,"x"],"b":{}} "#)
        #expect(json == ["a": [1, -2.5, 1000.0, true, false, nil, "x"], "b": [:]])
    }

    @Test func largeIntegersStayExact() throws {
        #expect(try JSONValue(parsing: "9007199254740993") == .int(9_007_199_254_740_993))
        #expect(try JSONValue(parsing: "-9223372036854775808").int64 == .min)
    }

    @Test func escapesAndSurrogates() throws {
        #expect(try JSONValue(parsing: #""a\n\"\\\/\u00e9\ud83d\udc4d""#) == "a\n\"\\/é👍")
        #expect(try JSONValue(parsing: #""\ud83dx""#) == "\u{FFFD}x")
        #expect(try JSONValue(parsing: #""\ud83d\u0041""#) == "\u{FFFD}A")
        // Escaped combining and joining scalars must survive being appended one at a time.
        #expect(try JSONValue(parsing: #""e\u0301 \ud83d\udc68\u200d\ud83d\udcbb""#) == "e\u{301} 👨‍💻")
    }

    @Test(arguments: ["", "{", "[1,]", "{\"a\"}", "01", "1.", "-", "tru", "\"a", "\"\\x\"", "1 2", "\"a\nb\"", "nan"])
    func rejectsMalformed(_ text: String) {
        #expect(throws: JSONParseError.self) { try JSONValue(parsing: text) }
    }

    @Test func rejectsHostileNesting() {
        #expect(throws: JSONParseError.self) {
            try JSONValue(parsing: String(repeating: "[", count: 100_000))
        }
    }

    @Test func roundTrips() throws {
        let value: JSONValue = ["z": 1, "a": ["\u{1}\"\\\n é👍", 1.5, nil], "m": ["k": true]]
        #expect(value.serialized.hasPrefix(#"{"a":["\u0001\"\\\n é👍",1.5,null]"#))
        #expect(try JSONValue(parsing: value.serialized) == value)
    }
}
