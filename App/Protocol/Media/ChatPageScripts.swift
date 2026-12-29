import Foundation

/// What every page an agent shows runs before its own content: the theme and
/// classes show_page describes to agents, what makes its tabs and
/// tooltips work.
enum ChatPageScripts {
    /// Diffs’ green leads; the other series hues sit beside it without competing.
    private static let variables = """
        :root{color-scheme:light dark;accent-color:var(--primary);--radius:10px;
        --font-sans:-apple-system,BlinkMacSystemFont,system-ui,sans-serif;
        --font-mono:ui-monospace,"SF Mono",Menlo,monospace;
        --background:#ffffff;--foreground:#1d1d1f;--muted-foreground:#6e6e73;--popover:#ffffff;
        --primary:#4bb451;--primary-foreground:#ffffff;--accent-foreground:#2f8a35;
        --success:#34c759;--warning:#ff9500;--destructive:#ff3b30;
        --viz-series-2:#ef8a3e;--viz-series-3:#1aa39a;--viz-series-4:#e0679f;--viz-series-5:#8b6fe0;--viz-series-6:#3b8fe0}
        @media (prefers-color-scheme:dark){:root{
        --background:#1c1c1e;--foreground:#f5f5f7;--muted-foreground:#98989d;--popover:#2c2c2e;
        --primary:#5cc762;--accent-foreground:#8fdc93;
        --success:#30d158;--warning:#ff9f0a;--destructive:#ff453a;
        --viz-series-2:#f5a05a;--viz-series-3:#3cc6bc;--viz-series-4:#ee8dbb;--viz-series-5:#a993f0;--viz-series-6:#64a8ef}}
        :root{--card:color-mix(in srgb,var(--foreground) 5%,transparent);--card-foreground:var(--foreground);
        --muted:color-mix(in srgb,var(--foreground) 8%,transparent);
        --border:color-mix(in srgb,var(--foreground) 12%,transparent);
        --accent:color-mix(in srgb,var(--primary) 14%,transparent);
        --popover-foreground:var(--foreground);--viz-series-1:var(--primary);
        --secondary:var(--muted);--secondary-foreground:var(--foreground);--ring:var(--primary);
        --info:var(--viz-series-6);--info-foreground:var(--foreground);--success-foreground:var(--foreground);
        --destructive-foreground:var(--foreground);--warning-foreground:var(--foreground);
        --code-background:var(--muted);--code-foreground:var(--foreground);--accent-surface:var(--accent);
        --destructive-surface:color-mix(in srgb,var(--destructive) 14%,transparent);
        --warning-surface:color-mix(in srgb,var(--warning) 14%,transparent);
        --chart-1:var(--viz-series-1);--chart-2:var(--viz-series-2);--chart-3:var(--viz-series-3);
        --chart-4:var(--viz-series-4);--chart-5:var(--viz-series-5);--chart-6:var(--viz-series-6)}
        """

    /// Goes in first, so the page's own styles win over it, except its
    /// background: the page sits on the window's own, whatever it paints.
    private static let components = """
        html{box-sizing:border-box;padding:8px;font-size:14px;line-height:1.5;-webkit-font-smoothing:antialiased;font-family:var(--font-sans);color:var(--foreground);
        -webkit-text-size-adjust:100%}
        :where(:focus-visible){outline:2px solid var(--ring);outline-offset:-2px}
        html,body{background:transparent!important}body{margin:0}code,kbd,pre,samp{font-family:var(--font-mono)}
        h1,h2,h3{font-weight:500;line-height:1.3;margin:0 0 .5em}h1{font-size:1.4em}h2{font-size:1.2em}h3{font-size:1.05em}
        p{margin:0 0 .75em}a{color:var(--accent-foreground)}b,strong,th{font-weight:500}
        .card{background:var(--card);color:var(--card-foreground);border-radius:var(--radius);padding:16px}
        .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(160px,100%),1fr));gap:12px}
        .row{display:flex;flex-wrap:wrap;align-items:center;gap:8px}
        .stat-label,.muted{color:var(--muted-foreground)}.stat-label{font-size:.85em}
        .stat-value{font-size:1.6em;font-weight:500;line-height:1.2;margin-top:2px}
        .small{font-size:.85em}.num{text-align:right;font-variant-numeric:tabular-nums}
        table{width:100%;border-collapse:collapse}
        th,td{text-align:left;padding:8px 10px;border-bottom:1px solid var(--border)}
        th{color:var(--muted-foreground);font-size:.85em}tbody tr:last-child td{border-bottom:0}
        .btn{font:inherit;color:var(--foreground);background:var(--muted);border:0;border-radius:999px;padding:5px 14px}
        .btn-primary,.btn[aria-pressed=true]{background:var(--primary);color:var(--primary-foreground)}
        .tabs{display:inline-flex;flex-wrap:wrap;gap:2px;padding:2px;margin-bottom:12px;background:var(--muted);border-radius:999px}
        .tabs [role=tab]{font:inherit;font-size:.9em;color:var(--muted-foreground);background:none;border:0;border-radius:999px;padding:4px 14px}
        .tabs [role=tab][aria-selected=true]{color:var(--foreground);background:var(--popover);box-shadow:0 1px 2px rgb(0 0 0/.12)}
        [role=tabpanel][hidden]{display:none}
        [data-symbol]{display:inline-block;width:1em;height:1em;vertical-align:-.125em;background:currentColor;
        -webkit-mask:var(--diffs-symbol) center/contain no-repeat;mask:var(--diffs-symbol) center/contain no-repeat}
        .diffs-tooltip{position:fixed;z-index:100;pointer-events:none;max-width:240px;padding:4px 8px;
        font-size:.85em;color:var(--popover-foreground);background:var(--popover);border-radius:6px;
        box-shadow:0 2px 8px rgb(0 0 0/.18)}
        """

    /// `data-symbol` draws its SF Symbol, asked for in Diffs’ own scheme.
    private static let symbolBehavior = """
        function symbols(){document.querySelectorAll("[data-symbol]").forEach(function(el){
        el.style.setProperty("--diffs-symbol",'url("diffs-symbol:'+encodeURIComponent(el.dataset.symbol)+'")');});}
        document.addEventListener("DOMContentLoaded",symbols);
        new MutationObserver(symbols).observe(document.documentElement,{childList:true,subtree:true,attributes:true,attributeFilter:["data-symbol"]});
        """

    /// Tabs switch their panels and `data-tooltip` shows on hover or tap, so
    /// pages need no script of their own.
    private static let behaviors = """
        document.addEventListener("click",function(e){
        var tab=e.target.closest&&e.target.closest("[role=tab]"),list=tab&&tab.closest("[role=tablist]");if(!list)return;
        list.querySelectorAll("[role=tab]").forEach(function(t){var on=t===tab,p=document.getElementById(t.getAttribute("aria-controls"));
        t.setAttribute("aria-selected",on);if(p)p.hidden=!on;});});
        var tip;function hide(){if(tip)tip.remove();tip=null;}
        function show(e){var el=e.target.closest&&e.target.closest("[data-tooltip]");if(!el){hide();return;}
        if(!tip){tip=document.createElement("div");tip.className="diffs-tooltip";tip.setAttribute("role","tooltip");document.body.append(tip);}
        tip.textContent=el.getAttribute("data-tooltip");var w=tip.offsetWidth,h=tip.offsetHeight;
        tip.style.left=Math.max(4,Math.min(innerWidth-w-4,e.clientX-w/2))+"px";
        tip.style.top=(e.clientY-h-10<4?e.clientY+16:e.clientY-h-10)+"px";}
        document.addEventListener("pointermove",show);document.addEventListener("pointerdown",show);
        document.documentElement.addEventListener("pointerleave",hide);
        """

    static let theme = """
        (function(){\
        var v=document.createElement("meta");v.name="viewport";v.content="width=device-width,initial-scale=1";\
        var s=document.createElement("style");s.textContent=\(String(reflecting: variables + components));\
        document.documentElement.append(v,s);\(symbolBehavior)\(behaviors)})();
        """

    #if os(macOS)
    /// What a page saved to open on its own, as in a browser, starts with in
    /// place of the scripts above: the theme on its own background, the
    /// behaviors, and each SF Symbol it names drawn in, since a browser has
    /// no scheme to ask for them.
    static func standaloneHead(title: String, symbols: [String: Data]) -> String {
        let title = title.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
        let symbolStyles = symbols.map { name, png in
            "[data-symbol=\"\(name)\"]{--diffs-symbol:url(\"data:image/png;base64,\(png.base64EncodedString())\")}"
        }.joined()
        return """
            <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">\
            <title>\(title)</title>\
            <style>\(variables)\(components)html{background:var(--background)!important}\(symbolStyles)</style>\
            <script>(function(){\(behaviors)})();</script>

            """
    }
    #endif

    /// Name of the message a page shown at its own height posts its height in.
    static let heightMessage = "diffsHeight"

    /// For a page shown at its own height in the chat: it never scrolls,
    /// and it reports its height whenever its content changes size.
    static let fitContent = """
        (function(){\
        var s=document.createElement("style");s.textContent="html,body{overflow:hidden!important}";\
        document.documentElement.append(s);\
        function post(){window.webkit.messageHandlers.\(heightMessage).postMessage(\(contentHeight));}\
        new ResizeObserver(post).observe(document.documentElement);post();})();
        """

    /// Measure the root box including its gutter, independent of the current viewport height.
    static let contentHeight = """
        Math.ceil(Math.max(document.documentElement.getBoundingClientRect().height,
            document.body.getBoundingClientRect().top + document.body.scrollHeight +
            parseFloat(getComputedStyle(document.documentElement).paddingBottom)))
        """

    /// A page without a doctype would lay out in quirks mode, which the
    /// styles Diffs gives it aren't written for. `head` goes right after
    /// the doctype, before anything of the page's own.
    nonisolated static func standardsMode(_ html: String, head: String = "") -> String {
        var content = html.trimmingPrefix(while: \.isWhitespace)
        if content.prefix(9).lowercased() == "<!doctype", let end = content.firstIndex(of: ">") {
            content = content[content.index(after: end)...]
        }
        return "<!doctype html>\n" + head + content
    }
}
