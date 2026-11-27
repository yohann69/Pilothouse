import SwiftUI
import WebKit

/// YouTube trailer through the IFrame API.
/// - `.ambient`: muted, no controls, cropped to fill (title bar pushed out of frame), looping — sits behind the hero.
/// - `.theater`: full controls with sound.
/// `onState` reports "playing", "ended" or "error" so callers fade the video in only once frames are moving.
struct TrailerView: NSViewRepresentable {
    enum Style { case ambient, theater }
    let key: String
    var style: Style = .ambient
    var muted = true
    var onState: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(onState: onState) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.add(context.coordinator, name: "yt")
        cfg.websiteDataStore = .nonPersistent()   // no YouTube cookies kept
        let web: WKWebView = style == .ambient ? InertWebView(frame: .zero, configuration: cfg) : WKWebView(frame: .zero, configuration: cfg)
        web.setValue(false, forKey: "drawsBackground")
        web.allowsMagnification = false
        context.coordinator.web = web
        web.loadHTMLString(html, baseURL: URL(string: "https://pilothouse.local"))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.onState = onState
        web.evaluateJavaScript(muted ? "window.ph && ph.mute && ph.mute()" : "window.ph && ph.unMute && ph.unMute()")
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.evaluateJavaScript("window.ph && ph.stopVideo && ph.stopVideo()")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "yt")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var onState: (String) -> Void
        weak var web: WKWebView?
        init(onState: @escaping (String) -> Void) { self.onState = onState }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            if let s = message.body as? String {
                #if DEBUG
                let log = (UserDefaults.standard.string(forKey: "debug.trailerState") ?? "") + " " + s
                UserDefaults.standard.set(String(log.suffix(400)), forKey: "debug.trailerState")
                #endif
                if ["playing", "ended"].contains(s) || s.hasPrefix("error") { onState(s.hasPrefix("error") ? "error" : s) }
            }
        }
    }

    private var html: String {
        let ambient = style == .ambient
        let vars = ambient
            ? "autoplay:1,mute:1,controls:0,disablekb:1,fs:0,iv_load_policy:3,loop:1,playlist:'\(key)',modestbranding:1,playsinline:1,rel:0"
            : "autoplay:1,mute:0,controls:1,fs:0,iv_load_policy:3,modestbranding:1,playsinline:1,rel:0"
        // Ambient: oversize the frame by 30% so YouTube's chrome falls outside the visible area.
        let frameCSS = ambient
            ? "position:absolute;top:50%;left:50%;width:max(130vw,231.1vh);height:max(73.1vw,130vh);transform:translate(-50%,-50%);pointer-events:none;"
            : "position:absolute;inset:0;width:100vw;height:100vh;"
        return """
        <!doctype html><html><head><meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;height:100%;background:transparent;overflow:hidden}#p{\(frameCSS)}</style></head>
        <body><div id="p"></div>
        <script>
        var tag=document.createElement('script');tag.src='https://www.youtube.com/iframe_api';document.head.appendChild(tag);
        var ph;function post(s){try{window.webkit.messageHandlers.yt.postMessage(s)}catch(e){}}
        post('boot');window.onerror=function(m){post('jserr:'+m)};tag.onerror=function(){post('apifail')};
        function onYouTubeIframeAPIReady(){post('apiready');
          ph=new YT.Player('p',{videoId:'\(key)',host:'https://www.youtube-nocookie.com',playerVars:{\(vars),origin:'https://pilothouse.local'},
            events:{onReady:function(e){post('ready');\(style == .ambient ? "e.target.mute();" : "")e.target.playVideo();document.addEventListener('visibilitychange',function(){if(!document.hidden&&e.target.getPlayerState()!==1)e.target.playVideo()});setInterval(function(){if(!document.hidden&&e.target.getPlayerState&&e.target.getPlayerState()===-1)e.target.playVideo()},2000);},onStateChange:function(e){post('state:'+e.data);if(e.data===1)post('playing');if(e.data===0)post('ended');},
                    onError:function(e){post('error:'+e.data)}}});
          window.ph=ph;
        }
        </script></body></html>
        """
    }
}

/// Full-window trailer with a cinematic open/close.
struct TheaterOverlay: View {
    let key: String
    let title: String
    var close: () -> Void
    @State private var shown = false
    @State private var playing = false

    var body: some View {
        ZStack {
            Color.black.opacity(shown ? 1 : 0).ignoresSafeArea()
            TrailerView(key: key, style: .theater, muted: false) { s in
                if s == "playing" { withAnimation(.easeOut(duration: 0.6)) { playing = true } }
                if s == "ended" { dismiss() }
            }
            .opacity(playing ? 1 : 0)
            .scaleEffect(shown ? 1 : 0.86)
            .padding(.top, 28)
            if !playing {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large).tint(Cinema.paper)
                    Text(title).font(Cinema.headline(20)).foregroundStyle(Cinema.mist)
                }
                .transition(.opacity)
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(CinemaIconButton())
                        .keyboardShortcut(.cancelAction)
                        .help("Close trailer")
                }
                Spacer()
            }
            .padding(.top, 40).padding(.trailing, 24)
        }
        .onAppear { withAnimation(Cinema.reveal) { shown = true } }
    }

    private func dismiss() {
        withAnimation(.easeIn(duration: 0.35)) { shown = false; playing = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { close() }
    }
}

/// A web view that never sees the mouse: background trailers must not show YouTube's hover controls.
final class InertWebView: WKWebView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        strip(self)
    }
    override func layout() {
        super.layout()
        strip(self)   // WebKit's inner views add their own tracking areas as the page loads
    }
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        strip(subview)
    }
    private func strip(_ v: NSView) {
        for area in v.trackingAreas { v.removeTrackingArea(area) }
        v.subviews.forEach(strip)
    }
    override func mouseMoved(with event: NSEvent) {}
    override func mouseEntered(with event: NSEvent) {}
    override func mouseExited(with event: NSEvent) {}
}
