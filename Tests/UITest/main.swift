import AppKit

setvbuf(stdout, nil, _IONBF, 0)

let fakeGirlfriend = "+14255550199"
let fakeTestNumber = "+14255550100"

let configWithTestContact = """
{
  "girlfriendContact": "\(fakeGirlfriend)",
  "testContact": "\(fakeTestNumber)",
  "healthDbPath": "/nonexistent/health.db"
}
"""

let configWithoutTestContact = """
{
  "girlfriendContact": "\(fakeGirlfriend)",
  "healthDbPath": "/nonexistent/health.db"
}
"""

struct TestCase {
    let name: String
    let arguments: [String]
    let configJSON: String
    let initialText: String
    let run: (Driver) throws -> Void
}

let tests: [TestCase] = [
    TestCase(
        name: "preview opens and escape closes",
        arguments: ["--preview-curfew"],
        configJSON: configWithoutTestContact,
        initialText: "Locked until",
        run: { d in
            try d.see("Sleep", role: kAXButtonRole)
            try d.press("escape")
            try d.waitTerminated()
        }
    ),
    TestCase(
        name: "ask for more time form and keyboard navigation",
        arguments: ["--preview-curfew"],
        configJSON: configWithoutTestContact,
        initialText: "Locked until",
        run: { d in
            try d.click("Ask for more time")
            try d.see("What do you need to finish?")
            // Empty form must stay on the form when Return is pressed.
            try d.press("return")
            Driver.pause(0.3)
            try d.see("What do you need to finish?")
            // Tab through fields to the duration chips and pick 15 min with key "3".
            try d.type("Finish API deploy")
            try d.press("tab")
            try d.type("Blocks morning release")
            try d.press("tab")
            try d.press("3")
            try d.wait("15 min segment to be selected") {
                d.find("15 min", role: kAXRadioButtonRole)?.intValue == 1 ? true : nil
            }
            // Escape from a sub-screen returns home without closing the window.
            try d.press("escape")
            try d.see("Locked until")
        }
    ),
    TestCase(
        name: "emergency test mode picks test contact",
        arguments: ["--preview-curfew"],
        configJSON: configWithTestContact,
        initialText: "Locked until",
        run: { d in
            try d.click("Emergency unlock")
            try d.see("Test: this text goes only to \(fakeTestNumber)")
            try d.see("Send test text", role: kAXButtonRole)
            if d.find(fakeGirlfriend) != nil {
                throw Failure(description: "real contact appeared in test mode")
            }
            if d.find("Send and unlock", role: kAXButtonRole) != nil {
                throw Failure(description: "production unlock button appeared in test mode")
            }
            // Return home without sending anything.
            try d.press("escape")
            try d.see("Locked until")
        }
    ),
    TestCase(
        name: "emergency live preview without test contact",
        arguments: ["--preview-curfew"],
        configJSON: configWithoutTestContact,
        initialText: "Locked until",
        run: { d in
            try d.click("Emergency unlock")
            try d.see("Test: this text won't be sent")
            if d.find("Send test text", role: kAXButtonRole) != nil || d.find("Send and unlock", role: kAXButtonRole) != nil {
                throw Failure(description: "send button appeared when testContact is unset")
            }
            try d.type("Checking live text preview")
            try d.see("Jake's screen time limiter", role: kAXStaticTextRole)
            try d.see("He told me: \"Checking live text preview.\"", role: kAXStaticTextRole)
            // Escape returns home without closing or unlocking.
            try d.press("escape")
            try d.see("Locked until")
        }
    ),
    TestCase(
        name: "website limit modal validates and closes",
        arguments: ["--preview-website", "$DIR"],
        configJSON: configWithoutTestContact,
        initialText: "example.com is paused",
        run: { d in
            try d.see("What do you need to do there?")
            try d.type("too short")
            try d.click("Ask")
            try d.see("Say a little more about what you'll do.")
            try d.press("escape")
            try d.waitTerminated()
        }
    ),
]

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--list") {
    print(tests.map(\.name).joined(separator: "\n"))
    exit(0)
}

let bundle = URL(fileURLWithPath: arguments[0])
let chosen = arguments.count > 1 ? tests.filter { arguments.dropFirst().contains($0.name) } : tests
var failed = 0

for tc in chosen {
    var driver: Driver?
    do {
        let d = try Driver(bundle, arguments: tc.arguments, configJSON: tc.configJSON)
        driver = d
        try d.start(expecting: tc.initialText)
        try tc.run(d)
        print("ok    \(tc.name)")
    } catch {
        failed += 1
        print("FAIL  \(tc.name): \(error)")
        if let seen = driver?.record(tc.name) {
            print("      saved: \(seen).png and .txt")
        }
    }
    driver?.quit()
}

exit(failed == 0 && !chosen.isEmpty ? 0 : 1)
