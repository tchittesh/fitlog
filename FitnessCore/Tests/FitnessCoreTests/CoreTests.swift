import simd
import XCTest
@testable import FitnessCore

final class CoreTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_798_000_000)
    func session(_ daysAgo: Double, _ sets: [(Double, Int)]) -> ExerciseSession {
        .init(date: now.addingTimeInterval(-daysAgo * 86_400), sets: sets.map { SetRecord(weight: $0.0, reps: $0.1) })
    }
    func advise(_ h: [ExerciseSession], _ target: [Int], name: String = "Barbell Bench Press", kind: ExerciseKind = .weighted) -> Advice {
        ProgressionAdvisor.advise(name: name, kind: kind, history: h, target: target, now: now)
    }

    func testEpleyMatchesJefit() {
        XCTAssertEqual(OneRepMax.epley(weight: 65, reps: 8), 82.33, accuracy: 0.01)
        XCTAssertEqual(OneRepMax.epley(weight: 75, reps: 12), 105, accuracy: 0.01)
        XCTAssertEqual(OneRepMax.epley(weight: 85, reps: 10), 113.33, accuracy: 0.01)
        XCTAssertEqual(OneRepMax.epley(weight: 100, reps: 1), 100)
    }

    func testProgression() {
        XCTAssertEqual(advise([], [8, 8]).action, .firstTime)
        let up = advise([session(3, [(135, 8), (135, 8)])], [8, 8])
        XCTAssertEqual(up.action, .increase); XCTAssertEqual(up.sets.map(\.weight), [140, 140])
        XCTAssertEqual(advise([session(3, [(135, 8), (135, 8)])], [8, 8], name: "Barbell Squat").sets[0].weight, 145)
        let build = advise([session(3, [(135, 8), (135, 6)])], [8, 8])
        XCTAssertEqual(build.action, .build); XCTAssertEqual(build.sets.map(\.reps), [8, 7])
        // Fewer sets than planned is not a success.
        XCTAssertEqual(advise([session(3, [(135, 8)])], [8, 8]).action, .build)
        XCTAssertEqual(advise([session(3, [(135, 6)]), session(6, [(135, 6)])], [8]).action, .deload)
        XCTAssertEqual(advise([session(3, [(135, 7)]), session(6, [(135, 6)])], [8]).action, .build)
        let pyramid = advise([session(3, [(100, 12), (110, 10), (120, 8), (130, 6)])], [12, 10, 8, 6])
        XCTAssertEqual(pyramid.sets.map(\.weight), [105, 115, 125, 135])
    }

    func testLongBreakEasesBack() {
        let a = advise([session(1650, [(65, 8)])], [8])
        XCTAssertEqual(a.action, .easeBack); XCTAssertEqual(a.sets, [SetRecord(weight: 40, reps: 8)])
    }

    func testTimedAndBodyweight() {
        let plank = ExerciseSession(date: now, sets: [.init(seconds: 60), .init(seconds: 60)])
        let a = ProgressionAdvisor.advise(name: "Plank", kind: .timed, history: [plank], target: [1, 1], targetSeconds: 60, now: now)
        XCTAssertEqual(a.sets.map(\.seconds), [65, 65])
        XCTAssertEqual(advise([session(2, [(0, 10)])], [10], name: "Pull-Up", kind: .bodyweight).sets, [SetRecord(reps: 11)])
        XCTAssertEqual(ExerciseKind.guess("Side Plank"), .timed)
        XCTAssertEqual(ExerciseKind.guess("Weighted Hanging Knee Raise"), .weighted)
        XCTAssertEqual(ExerciseKind.guess("Hanging Leg Raise"), .bodyweight)
    }

    func testRoutinePage() throws {
        let html = """
        <h1>My &amp; Plan</h1><script>Mon</script><a>Edit Routine</a>
        <b>Mon</b><p>Chest</p><p>Est. <!-- -->47<!-- --> min</p><p>8 exercises</p>
        <p>Barbell Bench Press</p><p>4 Sets x 12,10,8,6 Reps</p><p>Running</p><p>1 Set</p>
        <b>Tue</b><p>Rest</p><p>Est. 0 min</p><p>This day is empty</p>
        <b>Any</b><p>Abs</p><p>Est. 5 min</p><p>Crunch</p><p>3 Sets x 30 Reps</p><p>Footer</p><p>Fake</p><p>3 Sets x 5 Reps</p>
        """
        let p = try XCTUnwrap(JefitPage.parse(html: html, source: "s"))
        XCTAssertEqual(p.name, "My & Plan")
        XCTAssertEqual(p.days.map(\.name), ["Chest", "Abs"])
        XCTAssertEqual(p.days.map(\.weekday), [2, nil])
        XCTAssertEqual(p.days[0].items.map(\.reps), [[12, 10, 8, 6], [1]])
        XCTAssertEqual(p.days[0].items[1].kind, .timed)
        XCTAssertEqual(p.days[1].items[0].reps, [30, 30, 30])
    }

    func testProgramPage() throws {
        let rows = ["Day-by-Day Exercise Schedule", "Day 1: Push", "Focus: x", "Exercise", "Sets", "Reps", "Rest",
                    "Barbell Bench Press", "4", "6-8", "150s", "cue", "Plank", "3", "30-45s", "60s", "cue", "Lunge", "3", "10/leg", "90s"]
        let html = "<h1>P</h1>" + rows.map { "<td>\($0)</td>" }.joined()
        let items = try XCTUnwrap(JefitPage.parse(html: html, source: "s")).days[0].items
        XCTAssertEqual(items.map(\.name), ["Barbell Bench Press", "Plank", "Lunge"])
        XCTAssertEqual(items[0].reps, [8, 8, 8, 8]); XCTAssertEqual(items[0].repsLow, 6); XCTAssertEqual(items[0].rest, 150)
        XCTAssertEqual(items[1].kind, .timed); XCTAssertEqual(items[1].seconds, 45)
        XCTAssertEqual(items[2].reps, [10, 10, 10])
        XCTAssertNil(JefitPage.parse(html: "<h1>Nope</h1>", source: "s"))
        XCTAssertTrue(JefitPage.canParse(URL(string: "https://www.jefit.com/routines/1/x")!))
        XCTAssertFalse(JefitPage.canParse(URL(string: "https://notjefit.com/routines/1/x")!))
    }

    func testJefitCSV() {
        let csv = "### ROUTINES ###\n_id,name\n1,Split\n### EXERCISE LOGS ###\n_id,mydate,ename,logs,note\n" +
            "1,2022-06-18,\"Bench, Flat\",\"65x8,65x8,0x0\",\"a\nb\"\r\n2,2022-06-07,Squat,\"82.5x5\",\n3,bad,Squat,\"1x1\",\n### X ###\n1,2022-01-01,No,\"5x5\",\n"
        let logs = JefitCSV.parse(csv)
        XCTAssertEqual(logs.map(\.exercise), ["Bench, Flat", "Squat"])
        XCTAssertEqual(logs[0].sets, [SetRecord(weight: 65, reps: 8), SetRecord(weight: 65, reps: 8)])
        XCTAssertEqual(logs[1].sets[0].weight, 82.5)
        XCTAssertEqual(Calendar.current.component(.day, from: logs[0].date), 18)
    }

    func testJefitNotesAndPlaceholderWeight() {
        let csv = "### EXERCISE LOGS ####\nmydate,ename,logs\n2026-03-02,Pull-Up,\"10x8,10x5\"\n2026-03-02,Dip,\"10x8,25x5\"\n2026-03-02,Barbell Curl,10x8\n\n### NOTES ###\nmynote,title,mydate\nHurts elbow,Barbell Curl,2026-03-02\nHurts elbow,Barbell Curl,2026-03-02\nOther,Dip,2026-03-03\n"
        let logs = JefitCSV.parse(csv)
        XCTAssertEqual(logs.map { $0.sets[0].weight }, [0, 10, 10])
        XCTAssertEqual(logs.map(\.note), ["", "", "Hurts elbow"])
    }

    func testAssistedAndRepRange() {
        let hit = [session(3, [(40, 10), (40, 10)])], miss = [session(3, [(40, 6)]), session(6, [(40, 6)])]
        XCTAssertEqual(advise(hit, [10, 10], name: "Machine Assisted Pull-Up").sets.map(\.weight), [35, 35])
        XCTAssertEqual(advise(miss, [10], name: "Machine Assisted Pull-Up").sets[0].weight, 45)
        XCTAssertGreaterThan(advise([session(60, [(40, 6)])], [10], name: "Machine Assisted Pull-Up").sets[0].weight, 40)
        let a = ProgressionAdvisor.advise(name: "Barbell Bench Press", kind: .weighted, history: [session(3, [(115, 10)])], target: [10], low: 8, now: now)
        XCTAssertEqual(a.sets, [SetRecord(weight: 120, reps: 8)])
        // 115 x 8 twice is fine when the range is 8 to 10, and a stall when it is 10 to 12.
        let same = [session(3, [(115, 8)]), session(6, [(115, 8)])]
        func ranged(_ low: Int, _ high: Int) -> Advice.Action { ProgressionAdvisor.advise(name: "Bench", kind: .weighted, history: same, target: [high], low: low, now: now).action }
        XCTAssertEqual(ranged(8, 10), .build); XCTAssertEqual(ranged(10, 12), .deload)
    }

    func testCatalogKeepsKnownNames() {
        let c = [CatalogExercise(name: "Bench Press, Barbell", muscle: "Chest", kind: .weighted), .init(name: "Goblet Squat", muscle: "Quads", kind: .weighted)]
        XCTAssertEqual(Catalog.adding(c, to: ["Barbell Bench Press"]).map(\.name), ["Goblet Squat"])
    }

    func testEnergy() {
        XCTAssertEqual(Energy.resting(pounds: 145, bodyFat: 20), 1506, accuracy: 2)
        XCTAssertEqual(Energy.steps(2000, pounds: 145), 0)
        XCTAssertEqual(Energy.steps(10_000, pounds: 145), 213, accuracy: 3)
        XCTAssertEqual(Energy.activity(type: "TrailRun", seconds: 1800, meters: 5000, effort: nil, pounds: 145), 312, accuracy: 3)
        XCTAssertEqual(Energy.activity(type: "Volleyball", seconds: 5400, meters: nil, effort: 6, pounds: 145), 335, accuracy: 3)
        XCTAssertEqual(Energy.lifting(sets: 20, elapsed: 0, pounds: 145), 164, accuracy: 2)
        // A workout left open overnight must not count as eight hours of lifting.
        XCTAssertEqual(Energy.lifting(sets: 20, elapsed: 30_000, pounds: 145), 263, accuracy: 2)
    }

    func testMeasuredMaintenance() {
        // Losing half a pound a week on 1,900 means maintenance is 2,150.
        let day = { (n: Int) in self.now.addingTimeInterval(Double(n) * 86_400) }
        let w = (0...21).map { (date: day($0), pounds: 145 - Double($0) / 14) }, food = (0...21).map { (date: day($0), kcal: 1900.0) }
        XCTAssertEqual(try XCTUnwrap(Energy.maintenance(weights: w, eaten: food).kcal), 2150, accuracy: 1)
        XCTAssertNil(Energy.maintenance(weights: Array(w.prefix(10)), eaten: food).kcal)
        XCTAssertNil(Energy.maintenance(weights: w, eaten: Array(food.prefix(9))).kcal)
        let early = Energy.maintenance(weights: Array(w.prefix(10)), eaten: food)
        XCTAssertEqual([early.weighIns, early.span, early.foodDays, early.foodDaysNeeded], [10, 9, 10, 10])
        XCTAssertEqual(Energy.maintenance(weights: w, eaten: food).foodDaysNeeded, 15)
        XCTAssertEqual(Energy.maintenance(weights: [], eaten: food), MaintenanceProgress())
        let g = Energy.goals(maintenance: 2212, change: -300, current: Macros(calories: 1900, protein: 145, carbs: 200, fat: 58))
        XCTAssertEqual(g, Macros(calories: 1910, protein: 145, carbs: 202, fat: 58)); XCTAssertNoThrow(try GoalCheck.check(g, resting: 1506))
        XCTAssertNil(Energy.slope([(now, 145), (now, 146)]))
    }

    func testMuscleGroups() {
        let want: [String: MuscleGroup] = ["Smith Machine Bench Press": .chest, "Cable Face Pull": .back, "Prone Y Raise": .back, "Machine Leg Curl (Prone)": .legs, "Dumbbell Reverse Wrist Curl": .arms,
            "Seated Tricep Dip": .arms, "Cable Pull-Through": .glutes, "Barbell Romanian Deadlift": .glutes, "Reverse Crunch": .core, "Hanging Leg Raise": .core, "Cable Seated Row": .back,
            "Cable Lateral Raise": .shoulders, "Barbell Hip Thrust": .glutes, "Abs": .core, "Machine Assisted Pull-Up": .back, "Barbell Standing Calf Raise": .legs, "Pallof Press": .core, "Farmer Carry": .arms]
        for (n, g) in want { XCTAssertEqual(MuscleGroup.guess(n), g, n) }
        XCTAssertNil(MuscleGroup.guess("Kneeling Hip Flexor Stretch"))
    }

    func testPlanChange() throws {
        let row = PlanDraft.Item(name: "Cable Seated Row", kind: .weighted, reps: [12, 12, 12], repsLow: 10)
        let plan = PlanDraft(name: "P", source: "", days: [.init(name: "Upper A", items: [row]), .init(name: "Lower A", items: [row])])
        let resolve: ResolveExercise = { ($0 == "face pulls" ? "Cable Face Pull" : $0, nil) }
        let new = try plan.changing([.init(day: "upper a", exercises: [.init(name: "face pulls", sets: 3, reps_low: 15, reps_high: 20)])], resolve: resolve)
        XCTAssertEqual(new.days[0].items.map(\.name), ["Cable Face Pull"]); XCTAssertEqual(new.days[1], plan.days[1])
        XCTAssertEqual(new.days[0].items[0].targetText, "3 × 15–20")
        XCTAssertEqual(try plan.changing([], removing: ["Lower A"], resolve: resolve).days.count, 1)
        XCTAssertThrowsError(try plan.changing([], removing: ["Lower A", "Upper A"], resolve: resolve))
        XCTAssertThrowsError(try plan.changing([], removing: ["Nope"], resolve: resolve))
        XCTAssertThrowsError(try plan.changing([.init(day: "Upper A", exercises: [])], resolve: resolve))
        XCTAssertThrowsError(try plan.changing([.init(day: "Upper A", exercises: [.init(name: "x", sets: 40, reps_low: 1, reps_high: 5)])], resolve: resolve))
    }

    func testWorkoutRevision() throws {
        func entry(_ n: String, done: Int, left: Int, note: String = "") -> WorkoutDraft.Entry {
            .init(item: .init(name: n, kind: .weighted, reps: Array(repeating: 12, count: done + left), repsLow: 10), note: note,
                  rows: (0..<(done + left)).map { .init(record: SetRecord(weight: 85, reps: 11), done: $0 < done) })
        }
        let w = WorkoutDraft(entries: [entry("Bench", done: 3, left: 0), entry("Pulldown", done: 1, left: 2), entry("Row", done: 0, left: 3), entry("Curl", done: 0, left: 3, note: "elbow")], notes: "")
        func p(_ n: String, _ sets: Int, _ lb: Double? = nil) -> ExercisePrescription { .init(name: n, sets: sets, reps_low: 10, reps_high: 12, weight_lb: lb) }
        let suggest: (PlanDraft.Item) -> [SetRecord] = { _ in [SetRecord(weight: 20, reps: 12)] }
        let out = try w.revised([p("row", 3), p("Face Pull", 2)], reason: "elbow hurts", resolve: { ($0, nil) }, suggest: suggest)
        XCTAssertEqual(out.entries.map(\.item.name), ["Bench", "Pulldown", "Row", "Face Pull"])
        XCTAssertEqual(out.entries[1].rows, [w.entries[1].rows[0]])  // the finished set stays, the rest go
        XCTAssertEqual(out.entries[2], w.entries[2])
        XCTAssertEqual(out.entries[3].rows.map(\.record.weight), [20, 20])
        let set = try w.revised([p("Face Pull", 2, 30)], reason: "x", resolve: { ($0, nil) }, suggest: suggest)
        XCTAssertEqual(set.entries.last?.rows.map(\.record), [SetRecord(weight: 30, reps: 10), SetRecord(weight: 30, reps: 10)])
        XCTAssertEqual(out.notes, "Adjusted: elbow hurts\nCurl: elbow")
        // Lighter weight and fewer sets on an exercise that is under way.
        let light = try w.revised([p("Pulldown", 1, 60), p("Row", 3), p("Curl", 3)], reason: "tired", resolve: { ($0, nil) }, suggest: suggest)
        XCTAssertEqual(light.entries[1].rows.map(\.record.weight), [85, 60]); XCTAssertEqual(light.entries[1].text, "1 done, then 1 × 11 at 60 lb")
        XCTAssertEqual(light.entries[3].note, "elbow")
        // Everything not finished can go, but not everything.
        XCTAssertEqual(try w.revised([], reason: "stop", resolve: { ($0, nil) }, suggest: suggest).entries.count, 2)
        XCTAssertThrowsError(try WorkoutDraft(entries: [entry("A", done: 0, left: 1)], notes: "").revised([], reason: "", resolve: { ($0, nil) }, suggest: suggest))
        XCTAssertThrowsError(try w.revised([p("Pulldown", 2), p("Row", 3), p("Curl", 3)], reason: "none", resolve: { ($0, nil) }, suggest: suggest))
        let moved = try w.revised([p("Row", 3), p("Pulldown", 2), p("Curl", 3)], reason: "busy", resolve: { ($0, nil) }, suggest: suggest)
        XCTAssertEqual(moved.entries[2], w.entries[1])
        XCTAssertTrue(DiffLine.reordered(w.entries.map(\.item.name), moved.entries.map(\.item.name)))
    }

    func testGuides() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../App/Resources/guides.json")
        let g = try JSONDecoder().decode(GuideLibrary.self, from: Data(contentsOf: file))
        for (name, target) in g.aliases { XCTAssertNotNil(g.guides[target], name) }
        for name in g.tips.keys { XCTAssertFalse(try XCTUnwrap(g.guide(name)).steps.isEmpty, name) }
        let rdl = try XCTUnwrap(g.guide("Barbell Romanian Deadlift"))
        XCTAssertEqual(rdl.shown, "Romanian Deadlift"); XCTAssertTrue(rdl.isStandIn); XCTAssertEqual(rdl.images.count, 2)
        XCTAssertEqual(g.guide("plank")?.isStandIn, false)
        XCTAssertNil(g.guide("Made Up Exercise"))
        XCTAssertTrue(try XCTUnwrap(g.photoURL("Plank/0.jpg")).absoluteString.hasSuffix("/exercises/Plank/0.jpg"))
        XCTAssertEqual(GuideLibrary.videoSearch("Face Pull").absoluteString, "https://www.youtube.com/results?search_query=how%20to%20Face%20Pull%20proper%20form")
    }

    func testGoalCheckAndDiff() {
        XCTAssertNoThrow(try GoalCheck.check(Macros(calories: 1900, protein: 145, carbs: 200, fat: 58), resting: 1506))
        XCTAssertThrowsError(try GoalCheck.check(Macros(calories: 1200, protein: 120, carbs: 90, fat: 40), resting: 1506))
        XCTAssertThrowsError(try GoalCheck.check(Macros(calories: 2400, protein: 145, carbs: 200, fat: 58), resting: 1506))
        let d = DiffLine.lines([("A", "3"), ("B", "3")], [("B", "4"), ("C", "2")])
        XCTAssertEqual(d.map(\.kind), [.removed, .changed, .added])
    }

    /// Renders a 10 x 10 x 4 cm box on a table and checks the volume comes back, straight down and tilted.
    func testVolumeFromDepth() throws {
        for tilt in [Float(0), 0.5] {
            let w = 256, h = 192, f: Float = 210
            // Looks straight down when tilt is 0.
            let rot = simd_float4x4(simd_quatf(angle: -.pi / 2 + tilt, axis: [1, 0, 0]))
            let forward = rot * SIMD4<Float>(0, 0, -1, 0)
            var cam = rot
            let origin = -SIMD3(forward.x, forward.y, forward.z) * 0.45
            cam.columns.3 = SIMD4(origin, 1)
            let lo = SIMD3<Float>(-0.05, 0, -0.05), hi = SIMD3<Float>(0.05, 0.04, 0.05)
            var depth = [Float](repeating: 0, count: w * h)
            for v in 0..<h { for u in 0..<w {
                let r4 = cam * SIMD4<Float>((Float(u) + 0.5 - 128) / f, -(Float(v) + 0.5 - 96) / f, -1, 0)
                let r = SIMD3(r4.x, r4.y, r4.z)
                var t = r.y < 0 ? -origin.y / r.y : Float.infinity
                let a = (lo - origin) / r, b = (hi - origin) / r
                let near = simd_reduce_max(simd_min(a, b)), far = simd_reduce_min(simd_max(a, b))
                if near <= far, near > 0 { t = min(t, near) }
                depth[v * w + u] = t
            } }
            let grid = DepthGrid(width: w, height: h, depth: depth, fx: f, fy: f, cx: 128, cy: 96)
            let m = try XCTUnwrap(grid.aboveTable(camera: cam, center: .zero))
            XCTAssertEqual(m.heightCm, 4, accuracy: 0.2)
            // Tilted views also see the box's side, which overcounts somewhat.
            XCTAssertEqual(m.volumeMl, 400, accuracy: tilt == 0 ? 30 : 160, "tilt \(tilt)")
        }
    }

    func testClaudeRequestAndReply() throws {
        let r = try ClaudeAPI.request(apiKey: "k", system: "s", messages: [ClaudeAPI.user("hi", jpegBase64: "AA/A")], schema: FoodEstimate.schema)
        let body = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(r.httpBody))
        XCTAssertEqual(body["model"]?.string, "claude-opus-5-6")
        XCTAssertEqual(body["output_config"]?["format"]?["type"]?.string, "json_schema")
        XCTAssertNil(body["thinking"]); XCTAssertNil(body["temperature"]); XCTAssertNil(body["tools"])

        let food = #"{\"title\":\"Rice\",\"questions\":[],\"items\":[{\"name\":\"Rice\",\"grams\":150,\"calories\":195,\"protein\":4,\"carbs\":42,\"fat\":0.5,\"confidence\":\"high\",\"evidence\":[{\"claim\":\"c\",\"basis\":\"seen\"}]}]}"#
        let ok = #"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":"","signature":"a/b+c="},{"type":"text","text":""# + food + #""}]}"#
        let reply = try ClaudeAPI.parse(data: Data(ok.utf8), status: 200)
        XCTAssertEqual(try reply.decode(FoodEstimate.self).total.calories, 195)
        // Thinking blocks survive the round trip untouched.
        XCTAssertEqual(reply.message["content"]?.array?.first, ["type": "thinking", "thinking": "", "signature": "a/b+c="])

        for (reason, error) in [("refusal", ClaudeError.refused), ("max_tokens", .cutOff), ("schema_enforcement_failed", .noUsableOutput)] {
            XCTAssertThrowsError(try ClaudeAPI.parse(data: Data(#"{"stop_reason":"\#(reason)","content":[]}"#.utf8), status: 200)) {
                XCTAssertEqual($0 as? ClaudeError, error)
            }
        }
        XCTAssertThrowsError(try ClaudeAPI.parse(data: Data(#"{"error":{"message":"m"}}"#.utf8), status: 400)) {
            XCTAssertEqual($0 as? ClaudeError, .api(status: 400, message: "m"))
        }
    }

    func testStrava() throws {
        let url = Strava.authorizeURL(clientID: "12", state: "xyz").absoluteString
        XCTAssertTrue(url.contains("scope=activity:read_all")); XCTAssertTrue(url.contains("state=xyz"))
        XCTAssertEqual(Strava.code(from: URL(string: "fitlog://localhost/strava?state=xyz&code=abc&scope=read")!, state: "xyz"), "abc")
        XCTAssertNil(Strava.code(from: URL(string: "fitlog://localhost/strava?state=no&code=abc")!, state: "xyz"))
        XCTAssertNil(Strava.code(from: URL(string: "fitlog://localhost/strava?state=xyz&error=access_denied")!, state: "xyz"))
        let json = #"[{"id":154504250376823,"name":"Run","sport_type":"Run","start_date":"2026-05-02T12:15:09Z","distance":5000.4,"moving_time":1500,"extra":{}}]"#
        let a = try JSONDecoder().decode([StravaActivity].self, from: Data(json.utf8))[0]
        XCTAssertNotNil(a.start); XCTAssertNil(a.average_heartrate)
    }
}
