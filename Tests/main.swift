import Foundation

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let table = try PropertyListDecoder().decode([String: [String]].self, from: Data(contentsOf: url))
precondition(table.count > 500 && table["a"]?.contains("日") == true)
precondition(table.values.allSatisfy { Set($0).count == $0.count })
let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
defer { try? FileManager.default.removeItem(atPath: path) }
let associations = try PropertyListDecoder().decode([String: [String]].self, from: Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent("Associations.plist")))
var engine = Simplex(table: table, associations: associations, memory: FrequencyStore(path: path))
engine.type("a"); engine.type("a"); engine.type("b")
precondition(engine.code == "aa" && engine.candidates == table["aa"])
let choice = engine.candidates.last!
engine.choose(choice)
let reopened = Simplex(table: table, associations: associations, memory: FrequencyStore(path: path))
engine = reopened
engine.type("a"); engine.type("a")
precondition(engine.candidates.first == choice)
precondition(engine.erase() && engine.code == "a")
precondition(engine.erase() && !engine.erase())
for (start, next) in [("氹", "仔"), ("港", "鐵")] {
    engine.reset()
    let code = table.first { $0.value.contains(start) }!.key
    for key in code { engine.type(key) }
    precondition(engine.candidates.contains(start))
    engine.choose(start)
    precondition(engine.candidates.first == next)
}
engine.choose("鐵")
precondition(engine.candidates.first == "站")
engine.reset()
precondition(engine.candidates.isEmpty)
engine.choose("我")
precondition(engine.candidates.starts(with: ["們", "的", "國", "覺"]))
engine.choose("覺")
precondition(engine.candidates.first == "得" && Set(engine.candidates).count == engine.candidates.count)
for (traditional, simplified) in [("學", "学"), ("港鐵站", "港铁站"), ("著作", "著作"), ("QuickType 123", "QuickType 123")] {
    precondition(Simplex.simplified(traditional) == simplified)
}
print("Passed exact lookup, buffer, persistence, backspace, associations and simplified output across", table.count, "codes")
