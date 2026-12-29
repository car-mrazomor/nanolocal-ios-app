import SwiftUI
import WebKit

/// A widget's or an app's page. A server's comes from its signed link (with nanocode's own helper in it); the
/// phone's is its HTML with the same helper put in first. Either way `nanocode.ask` and `nanocode.storage` post to
/// the page's parent, which here is the page itself: a listener hands them to the app, and the answer goes back
/// the way the page expects it. Pages get no cookies or storage of their own and can't reach the app's files.
struct WebPane: UIViewRepresentable {
    enum Source: Equatable { case url(URL), html(String) }
    let source: Source
    /// The page's height, as it reports it (widgets size themselves to it).
    var height: Binding<CGFloat>? = nil
    var ask: (String) -> Void = { _ in }
    /// nanocode.storage: (op, key, value) → the value, or an error's message.
    var storage: ((String, String?, Any?) async throws -> Any?)? = nil
    var scrolls = true

    /// Hands the page's messages to the app (nanocode's helpers post them to the parent, which is the page here).
    static let forwarder = """
    addEventListener("message",function(e){var d=e.data;if(d&&(d.nanocodeApp||d.nanocodeWidget))webkit.messageHandlers.nc.postMessage(d);});
    """

    static let viewport = """
    if(!document.querySelector('meta[name=viewport]')){var m=document.createElement('meta');m.name='viewport';m.content='width=device-width,initial-scale=1';(document.head||document.documentElement).appendChild(m);}
    """

    /// nanocode's widget and app helpers in one, for the phone's own pages.
    static let helper = """
    (function(){var n=0,wait={},last=0;function call(op,key,value){return new Promise(function(ok,no){var id=++n;wait[id]=[ok,no];
    window.postMessage({nanocodeApp:op,key:key,value:value,id:id},"*");});}
    addEventListener("message",function(e){var d=e.data;if(!d||!d.nanocodeAppReply||!wait[d.id])return;var w=wait[d.id];delete wait[d.id];d.error?w[1](new Error(d.error)):w[0](d.value);});
    function h(){var m=Math.ceil(Math.max(document.documentElement.scrollHeight,document.body?document.body.scrollHeight:0));if(m!==last){last=m;window.postMessage({nanocodeWidget:"height",height:m},"*");}}
    addEventListener("load",function(){h();new ResizeObserver(h).observe(document.documentElement);});setInterval(h,1000);
    window.nanocode={storage:{get:function(k){return call("get",String(k));},set:function(k,v){return call("set",String(k),v);},
    remove:function(k){return call("remove",String(k));},all:function(){return call("all");}},
    ask:function(t){window.postMessage({nanocodeApp:"ask",value:String(t).slice(0,20000)},"*");}};})();
    """

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let users = WKUserContentController()
        users.add(context.coordinator, name: "nc")
        users.addUserScript(WKUserScript(source: Self.forwarder, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // a page made without a phone in mind: laid out at the phone's width, not a desktop's 980
        users.addUserScript(WKUserScript(source: Self.viewport, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if case .html = source {
            users.addUserScript(WKUserScript(source: Self.helper, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        config.userContentController = users
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = scrolls
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        load(web)
        context.coordinator.loaded = source
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loaded != source {
            context.coordinator.loaded = source
            load(web)
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "nc")
    }

    private func load(_ web: WKWebView) {
        switch source {
        case .url(let u): web.load(URLRequest(url: u))
        case .html(let h): web.loadHTMLString(h, baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: WebPane
        weak var web: WKWebView?
        var loaded: Source?
        init(_ p: WebPane) { parent = p }

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let d = message.body as? [String: Any] else { return }
            if let w = d["nanocodeWidget"] as? String {
                if w == "height", let h = Studio.number(d["height"]) { parent.height?.wrappedValue = CGFloat(min(max(h, 60), 2000)) }
                if w == "ask", let t = d["text"] as? String { parent.ask(t) }
                return
            }
            guard let op = d["nanocodeApp"] as? String else { return }
            if op == "ask" { parent.ask(d["value"] as? String ?? ""); return }
            let id = Studio.number(d["id"]).map { Int($0) } ?? 0
            let key = d["key"] as? String, value = d["value"]
            guard let storage = parent.storage else { reply(id, nil, "this page keeps no data"); return }
            Task { @MainActor in
                do { reply(id, try await storage(op, key, value), nil) } catch { reply(id, nil, error.localizedDescription) }
            }
        }

        private func reply(_ id: Int, _ value: Any?, _ error: String?) {
            var msg: [String: Any] = ["nanocodeAppReply": 1, "id": id]
            if let error { msg["error"] = error } else { msg["value"] = value ?? NSNull() }
            guard JSONSerialization.isValidJSONObject(msg), let data = try? JSONSerialization.data(withJSONObject: msg) else { return }
            web?.evaluateJavaScript("window.postMessage(" + String(decoding: data, as: UTF8.self) + ",'*')")
        }

        /// Links out of a page open in Safari; the page itself stays.
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if a.navigationType == .linkActivated, let u = a.request.url, ["http", "https"].contains(u.scheme ?? "") {
                UIApplication.shared.open(u)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
