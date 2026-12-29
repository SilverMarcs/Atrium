import AppKit
import WebKit

// Unrelated host types referenced by the tool registry and chat observer.
struct ClientDevice {}
enum AgentAccess { case readOnly }
enum HostStorage { static let media = URL.temporaryDirectory.appending(path: "Media") }
struct IntegrationSettings {}
struct AgentThread {
    struct Status { let isWorking: Bool }
    let id: String
    let status: Status
}

@main
struct BrowserChecks {
    static func main() async {
        _ = NSApplication.shared
        do {
            try await run()
            print("Browser checks passed")
        } catch {
            print("Browser checks failed:", error)
            exit(1)
        }
    }

    static func run() async throws {
        let browsers = AgentBrowsers()
        defer { browsers.close("test") }
        let tools = BrowserTools(browsers: browsers).tools
        @discardableResult
        func call(_ name: String, _ args: [String: Any]) async throws -> ToolServer.Reply {
            let tool = tools.first { $0.name == "browser_" + name }!
            return try await tool.reply(.init(arguments: args, credential: .localAgent, caller: "test"))
        }
        func check(_ holds: Bool, _ message: String) throws {
            if !holds { throw ToolServer.Failure(message) }
        }
        func expect(_ expression: String) async throws {
            let result = try await call("evaluate", ["script": "return Boolean(\(expression))"])
            try check(result.text == "true", expression)
        }
        func rejected(_ action: [String: Any]) async throws {
            do { try await call("act", action) } catch is ToolServer.Failure { return }
            throw ToolServer.Failure("Accepted \(action)")
        }
        // A pretend sign-in, in a popup that hands its result back and closes.
        func checkPopups() async throws {
            func page(_ name: String, _ html: String) throws -> String {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                try ("<!doctype html>" + html).write(to: file, atomically: true, encoding: .utf8)
                return file.path
            }
            _ = try page("popup.html", """
                <title>Pretend sign-in</title><input id=name>
                <button id=done onclick="opener.postMessage(document.getElementById('name').value,'*');window.close()">Continue</button>
                <button id=later onclick="setTimeout(()=>{opener.postMessage('later','*');window.close()},700)">Later</button>
                """)
            let opener = try page("opener.html", """
                <button id=signin onclick="window.open('popup.html','signin','width=480,height=600')">Sign in</button><p id=who></p>
                <script>onmessage=e=>{who.textContent='Hello '+e.data;if(e.data==='alerts')alert('Welcome')}</script>
                """)
            try await call("open", ["url": opener])
            let page = browsers.agentBrowser(for: "test")!
            let tabs = browsers.tabs(for: "test")!
            let count = tabs.tabs.count
            let signIn: [String: Any] = ["action": "click", "selector": "#signin"]

            let opened = try await call("act", signIn)
            try check(opened.text.contains("Pretend sign-in") && opened.text.contains("Popup opened by"), "popup snapshot: \(opened.text)")
            let popup = tabs.agentTab!
            try check(popup !== page && popup.opener === page && tabs.tabs.count == count + 1, "popup is a tab")
            try check(popup.isAgentUsing && page.isAgentUsing, "agent uses popup and page")
            try check(popup.cssSize == CGSize(width: 480, height: 600), "popup size \(popup.cssSize)")
            try check(popup.state.opener == page.id, "popup names its page")
            let back = try await call("act", ["steps": [
                ["action": "type", "selector": "#name", "text": "Ada"], ["action": "click", "selector": "#done"],
                ["action": "hover", "selector": "#who"],
            ]])
            try check(back.text.contains("Hello Ada") && back.text.contains("The popup closed"), "popup result: \(back.text)")
            try check(tabs.agentTab === page && tabs.tabs.count == count, "back on the page")

            // Waiting goes on across the popup closing itself.
            try await call("act", signIn)
            try await call("act", ["action": "click", "selector": "#later", "snapshot": "none"])
            let waited = try await call("wait_for", ["text": "Hello later", "timeout_seconds": 5])
            try check(waited.text.contains("Hello later"), "wait across popup")

            // A dialog the page shows for its popup is answered for the agent.
            try await call("act", signIn)
            try await call("act", ["action": "type", "selector": "#name", "text": "alerts"])
            let alerted = try await call("act", ["action": "click", "selector": "#done"])
            try check(alerted.text.contains("“Welcome” was accepted"), "dialog across popup: \(alerted.text)")

            // The agent closes one it doesn't want, and only a popup.
            try await call("act", signIn)
            try await call("act", ["action": "close"])
            try check(tabs.agentTab === page && tabs.tabs.count == count, "close popup")
            try await rejected(["action": "close"])

            // Opening a page leaves the popup for the chat's own tab.
            try await call("act", signIn)
            try await call("open", ["url": opener])
            try check(tabs.agentTab === page && !tabs.tabs.last!.isAgentUsing, "open returns to the page")
            tabs.close(tabs.tabs.last!)

            // The user keeps control in a popup, and both marks end with the turn.
            try await call("act", signIn)
            try check(tabs.agentTab !== page, "popup reopened")
            browsers.observe(.init(id: "test", status: .init(isWorking: false)))
            try check(!tabs.agentTab!.asksBeforeUserInput && !page.asksBeforeUserInput, "turn end reaches both")
            tabs.close(tabs.agentTab!)
            try await call("snapshot", [:])
            page.takeControl()
            _ = try? await page.webView.evaluateJavaScript("document.getElementById('signin').click()")
            try await Task.sleep(for: .milliseconds(500))
            try check(tabs.agentTab !== page && tabs.agentTab!.userTookControl, "control carries over")
            try await rejected(signIn)
            tabs.close(tabs.agentTab!)
            browsers.observe(.init(id: "test", status: .init(isWorking: false)))
            try await call("open", ["url": url.path])
            print("Popup checks passed")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("index.html")
        try """
            <!doctype html><style>
            body{margin:0}#a:hover{color:rgb(1,2,3)}#wrap{display:contents}#hidden{visibility:hidden}
            #pane{height:90px;width:200px;overflow:auto}#last{background:lime;width:150px;height:60px;border:0}
            #stack{display:inline-grid}#stack button{grid-area:1/1}
            </style>
            <div id=wrap><button>Nested</button></div><button id=hidden>Hidden</button>
            <input id=a value=old><input id=b>
            <select id=locked disabled><option>One</option><option>Two</option></select>
            <span id=stack><button id=covered>Covered</button><button id=overlay>Overlay</button></span>
            <div id=pane><div style="height:250px">Pane</div><button>Clipped</button></div>
            <div style="height:1100px"></div><button id=last>Bottom</button>
            <script>var clicks=0;document.onclick=()=>clicks++</script>
            """.write(to: url, atomically: true, encoding: .utf8)
        let open = try await call("open", ["url": url.path])
        try check(open.text.contains("Nested") && !open.text.contains("Hidden"), "outline visibility")
        let shared = browsers.agentBrowser(for: "test")!
        try await call("evaluate", ["script": "localStorage.setItem('test','signed in')"])
        try await call("open", ["url": url.path, "isolated": true])
        try check(!shared.isAgentUsing, "release previous tab")
        try await expect("localStorage.getItem('test') === null")
        try await call("open", ["url": url.path])
        try check(browsers.agentBrowser(for: "test") === shared, "restore shared tab")
        try await expect("localStorage.getItem('test') === 'signed in'")
        try await call("viewport", ["width": 700, "height": 400])
        try await call("record", ["action": "start"])
        let movie = browsers.recordings["test"]!.file
        defer { try? FileManager.default.removeItem(at: movie) }
        try await Task.sleep(for: .seconds(1))
        try await call("record", ["action": "stop"])
        try check(try Data(contentsOf: movie).count > 0, "browser recording")
        let viewport = try await call("wait_for", ["selector_gone": "#hidden", "timeout_seconds": 1])
        try check(!viewport.text.contains("Clipped"), "nested clipping")
        let request = "fetch('data:text/plain,check')"
        try await call("network", ["action": "respond", "status": 503, "url_contains": "check", "body": "{}"])
        try await call("evaluate", ["script": "console.error('test error')"])
        try await expect("(await \(request)).status === 503")
        try check(try await call("logs", [:]).text.contains("test error"), "console")
        try check(try await call("logs", ["kind": "network"]).text.contains("503"), "independent network cursor")
        try await call("network", ["action": "fail", "url_contains": "check", "method": "POST"])
        try await expect("(await \(request)).ok")
        try await call("network", ["action": "fail", "url_contains": "check"])
        try await expect("await \(request).then(()=>false,e=>e instanceof TypeError)")
        try await call("network", ["action": "delay", "url_contains": "check", "delay_ms": 150])
        try await expect("await (async()=>{const t=performance.now();await \(request);return performance.now()-t >= 140})()")
        try await call("network", ["action": "clear"])
        try await expect("await (await \(request)).text() === 'check'")
        try await call("network", ["action": "fail", "url_contains": "check"])
        browsers.observe(.init(id: "test", status: .init(isWorking: false)))
        try await expect("(await \(request)).ok")
        try check(shared.fetchSimulation == nil, "clear rules on turn end")
        print("Visibility, session isolation, network checks passed")

        let bottom = try await call("act", ["action": "click", "selector": "#last"])
        guard let line = bottom.text.components(separatedBy: "\n").first(where: { $0.contains("Bottom") }) else {
            throw ToolServer.Failure("Missing bottom button in \(bottom.text)")
        }
        let ref = line.components(separatedBy: "ref=").last!.prefix(while: { $0 != "]" })
        for area in ["element", "page"] {
            let image = try await call("snapshot", ["screenshot": area, "ref": String(ref)])
            let png = NSBitmapImageRep(data: image.png!)!
            let pixel = png.colorAt(x: 12, y: png.pixelsHigh - 18)!.usingColorSpace(.deviceRGB)!
            try check(pixel.greenComponent > 0.8 && pixel.redComponent < 0.3, "\(area) missing bottom marker")
        }
        try await expect("scrollY > 0")
        print("Screenshot checks passed")
        try await call("evaluate", ["script": "scrollTo(0,0); clicks=0"])
        try await rejected(["action": "select", "selector": "#locked", "values": ["Two"]])
        try await rejected(["steps": [["action": "click", "selector": "#covered"], ["action": "click", "selector": "#a"]]])
        try await expect("locked.value==='One' && clicks===0")
        try await call("act", ["action": "type", "selector": "#a", "text": "Hello বাংলা!🚀", "clear": true])
        try await expect("a.value==='Hello বাংলা!🚀'")
        try await call("act", ["action": "type", "selector": "#a", "text": "", "clear": true])
        try await expect("a.value===''")
        let box = try await shared.locate(ref: nil, selector: "#b")
        try await call("evaluate", ["script": "a.value='preserve'; b.onmousedown=e=>e.preventDefault()"])
        for clear in [false, true] {
            try await rejected(["action": "type", "x": box.center.x, "y": box.center.y, "text": "wrong", "clear": clear])
        }
        try await expect("a.value==='preserve' && b.value===''")
        try await call("evaluate", ["script": "b.onmousedown=null; a.value=''"])
        try await call("act", ["action": "type", "x": box.center.x, "y": box.center.y, "text": "target"])
        try await expect("b.value==='target' && a.value===''")
        try await call("act", ["action": "hover", "selector": "#a"])
        try await expect("getComputedStyle(a).color === 'rgb(1, 2, 3)'")
        try await call("act", ["action": "scroll", "selector": "#pane", "delta_y": 80])
        try await expect("pane.scrollTop > 0")
        try await checkPopups()
        try await call("network", ["action": "fail", "url_contains": "check"])
        try await call("act", ["action": "reload"])
        try await expect("(await \(request)).ok")
        try check(shared.fetchSimulation == nil, "clear rules on navigation")

        // Take over when the call to WebKit first suspends.
        let takeover = Task { @MainActor in shared.takeControl() }
        try await shared.setFetchRule(["action": "fail", "match": "check"], summary: "Pending")
        await takeover.value
        try check(shared.fetchSimulation == nil, "takeover during rule installation")
        try check(try await shared.evaluate("return (await \(request)).ok") == "true", "remove rule from WebKit")
    }
}
