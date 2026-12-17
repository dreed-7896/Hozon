//
//  PlayerHandoff.swift
//  Hozon
//
//  Videos you play on a web page open in Hozon's own player (the one Downloads uses).
//  A small script in every frame watches for a video the user starts (or sends to full
//  screen) and hands its address, position and poster to the app, which pauses it when the
//  player takes over (so the page keeps playing when it doesn't). Muted
//  autoplay previews and very short clips stay on the page. Streams the page plays from
//  a blob (MSE) go to the player only when Hozon found the stream itself.
//

import WebKit

enum PlayerHandoff {
    static let handlerName = "hozonPlayer"

    static var userScript: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    /// Pauses the page's videos (and leaves the page's own full screen).
    static let pauseVideos = "window.__hozonPauseVideos && window.__hozonPauseVideos();"

    private static let source = #"""
    (function () {
      if (window.__hozonHandoff) { return; }
      window.__hozonHandoff = true;
      var last = 0;

      function address(video) {
        var src = video.currentSrc || video.src || "";
        if (!src) {
          var source = video.querySelector("source[src]");
          if (source) { src = source.src; }
        }
        return src;
      }

      function userStarted(video) {
        if (navigator.userActivation) { return navigator.userActivation.isActive; }
        return !video.muted;
      }

      function handoff(video, reason) {
        var now = Date.now();
        if (now - last < 1500) { return; }
        var src = address(video);
        var direct = /^https?:/i.test(src);
        if (!direct && src.indexOf("blob:") !== 0) { return; }
        if (reason === "play") {
          if (video.muted || !userStarted(video)) { return; }
          if (isFinite(video.duration) && video.duration > 0 && video.duration < 15) { return; }
        }
        last = now;
        var message = {
          url: direct ? src : null,
          time: video.currentTime || 0,
          duration: isFinite(video.duration) ? video.duration : 0,
          frame: location.href,
          title: document.title || "",
          poster: video.poster || ""
        };
        try { window.webkit.messageHandlers.hozonPlayer.postMessage(message); } catch (e) {}
      }

      document.addEventListener("play", function (event) {
        if (event.target && event.target.tagName === "VIDEO") { handoff(event.target, "play"); }
      }, true);
      document.addEventListener("webkitbeginfullscreen", function (event) {
        if (event.target && event.target.tagName === "VIDEO") { handoff(event.target, "fullscreen"); }
      }, true);

      window.__hozonPauseVideos = function () {
        Array.prototype.forEach.call(document.querySelectorAll("video"), function (video) {
          try { video.pause(); } catch (e) {}
          try { if (video.webkitDisplayingFullscreen) { video.webkitExitFullscreen(); } } catch (e) {}
        });
      };
    })();
    """#
}
