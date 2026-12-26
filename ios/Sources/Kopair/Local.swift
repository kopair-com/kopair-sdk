import Foundation

// Murmur3 x86_32, seed zero. Keys, visitor IDs and allocation salts are ASCII.
private func hash32(_ input: String) -> UInt32 {
    let bytes = Array(input.utf8)
    var h: UInt32 = 0
    for offset in stride(from: 0, to: bytes.count, by: 4) {
        let length = min(4, bytes.count - offset)
        var k: UInt32 = 0
        for i in 0..<length { k |= UInt32(bytes[offset + i]) << (8 * i) }
        k &*= 0xcc9e2d51
        h ^= ((k << 15) | (k >> 17)) &* 0x1b873593
        if length == 4 { h = ((h << 13) | (h >> 19)) &* 5 &+ 0xe6546b64 }
    }
    h ^= UInt32(bytes.count)
    h = (h ^ (h >> 16)) &* 0x85ebca6b
    h = (h ^ (h >> 13)) &* 0xc2b2ae35
    return h ^ (h >> 16)
}

func unit(_ client: String, _ visitor: String) -> String {
    if visitor.count == 36, UUID(uuidString: visitor) != nil { return visitor.lowercased() }
    let hex = (0..<4).map { String(format: "%08x", hash32("kp:unit:\($0)|\(client)|visitor|\(visitor)")) }.joined()
    var result = ""
    for (i, c) in hex.enumerated() {
        if [8,12,16,20].contains(i) { result.append("-") }
        result.append(c)
    }
    return result
}

private struct Rule: Decodable, Sendable {
    let op: String?
    let conditions: [Rule]?
    let field: String?
    let values: [String]?

    func matches(_ context: [String:String]) -> Bool {
        if let children = conditions {
            if op == "all" { return children.allSatisfy { $0.matches(context) } }
            return op == "any" && children.contains { $0.matches(context) }
        }
        guard let field, let value = context[field] else { return false }
        return values?.contains(value) == true
    }
}

private struct LocalExperiment: Decodable, Sendable {
    struct Variant: Decodable, Sendable {
        let label: String
        let until: Int
    }
    let id, salt, grant: String
    let ttl: Int
    let paths: [String]
    let rules: [Rule]
    let variants: [Variant]
    let external: Bool
}

struct Snapshot: Decodable, Sendable {
    let version: Int
    let client_id: String
    let issued_at: Int64
    private let experiments: [String:LocalExperiment]

    var valid: Bool {
        version == 1 && !client_id.isEmpty && issued_at > 0 && experiments.values.allSatisfy {
            (1...900).contains($0.ttl) && !$0.id.isEmpty && !$0.salt.isEmpty && !$0.grant.isEmpty &&
            !$0.paths.isEmpty && (2...8).contains($0.variants.count)
        }
    }

    func decide(_ key: String, visitor: String, age: TimeInterval, path: String, variant: String?,
                context: [String:String]) throws -> (String, String)? {
        guard let x = experiments[key], age >= 0, age < Double(x.ttl),
              x.paths.contains(where: { path.utf8.starts(with: $0.utf8) }) else { return nil }
        guard x.external == (variant != nil), path.utf8.count <= 500, !path.hasPrefix("//"),
              path.range(of: #"[\s\\*{}:?#%\x00-\x1f]"#, options: .regularExpression) == nil else {
            throw KopairError.invalidInput
        }
        let fields = ["language","country","viewport","referrer","utm_source","utm_medium","utm_campaign"]
        let c = context.filter { fields.contains($0.key) }
        guard x.rules.allSatisfy({ $0.matches(c) }) else { return nil }
        let uid = unit(client_id, visitor)
        let bucket = Int(hash32("kp:v2|\(uid)|\(x.salt)") % 10000)
        guard let v = x.variants.first(where: { x.external ? $0.label == variant : bucket < $0.until }) else { return nil }
        let display: [String:Any] = ["e":x.id,"u":uid,"v":v.label,"p":path,"n":UUID().uuidString.lowercased(),
                                    "g":x.grant,"t":issued_at,"age":Int(age),"c":c]
        let data = try JSONSerialization.data(withJSONObject: display, options: [.withoutEscapingSlashes])
        return (v.label, "l1." + String(decoding: data, as: UTF8.self))
    }
}
