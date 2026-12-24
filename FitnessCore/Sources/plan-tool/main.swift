import FitnessCore
import Foundation

// usage: plan-tool out.json <page.html> <source-url> [<page.html> <source-url> ...]
let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 3, args.count % 2 == 1 else { fatalError("usage: plan-tool out.json page.html url ...") }
var plans: [PlanDraft] = []
for i in stride(from: 1, to: args.count, by: 2) {
    let html = try String(contentsOfFile: args[i], encoding: .utf8)
    guard let plan = JefitPage.parse(html: html, source: args[i + 1]) else { fatalError("could not parse \(args[i])") }
    plans.append(plan)
    print(plan.name, plan.days.map { "\($0.name): \($0.items.count)" })
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
try encoder.encode(plans).write(to: URL(fileURLWithPath: args[0]))
