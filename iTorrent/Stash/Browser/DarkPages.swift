//
//  DarkPages.swift
//  Hozon
//
//  Dark pages done properly: no inverting. The web view asks sites for their own dark theme
//  (prefers-color-scheme), and pages that have none get their colors remapped: light
//  backgrounds become dark ones of the same hue, dark text becomes light, borders follow.
//  Images and video are never touched. Readable stylesheets are rewritten into override
//  rules (hover states and pseudo-elements included); whatever stays light after that is
//  fixed from computed styles. Turning it off removes every change without a reload.
//

import Foundation

enum DarkPages {
    /// Defines `window.__hozonDark` (enable/disable). Safe to run more than once.
    static let source = #"""
    (function () {
      if (window.__hozonDark) { return; }
      var api = {};
      window.__hozonDark = api;
      var on = false, gen = 0, styles = [], inline = [], sheets = new WeakSet(), cache = new Map();
      var probe = null, observer = null, timer = null, rescan = null, queue = [], native = false;

      function css(id, text, add) {
        var el = document.getElementById(id);
        if (!add) { if (el) { el.remove(); } return; }
        if (el) { return; }
        el = document.createElement("style");
        el.id = id;
        el.setAttribute("data-hozon", "1");
        el.textContent = text;
        (document.head || document.documentElement).appendChild(el);
      }
      function base(add) { css("hozon-dark-base", ":root{color-scheme:dark!important}", add); }
      // Until the page is checked it stays dark, so it doesn't flash white.
      function shield(add) { css("hozon-dark-shield", "html,body{background-color:#151517!important}", add); }

      // MARK: colors
      function alpha(v) {
        if (v === undefined || v === null || v === "") { return 1; }
        return v.indexOf("%") > 0 ? parseFloat(v) / 100 : parseFloat(v);
      }
      function hex(h) {
        h = h.slice(1);
        if (h.length === 3 || h.length === 4) { h = h.split("").map(function (c) { return c + c; }).join(""); }
        if (h.length !== 6 && h.length !== 8) { return null; }
        var n = parseInt(h.slice(0, 6), 16);
        return [(n >> 16) & 255, (n >> 8) & 255, n & 255, h.length === 8 ? parseInt(h.slice(6), 16) / 255 : 1];
      }
      function parse(value) {
        if (!value) { return null; }
        value = String(value).trim();
        var low = value.toLowerCase();
        if (!low || low.indexOf("var(") >= 0 || low.indexOf("gradient") >= 0 ||
            /^(inherit|initial|unset|revert|revert-layer|currentcolor|transparent|none|auto)$/.test(low)) { return null; }
        if (cache.has(low)) { return cache.get(low); }
        var result = null;
        var m = low.match(/^rgba?\(\s*([\d.]+)[\s,]+([\d.]+)[\s,]+([\d.]+)\s*(?:[,\/]\s*([\d.]+%?))?\s*\)$/);
        if (m) { result = [+m[1], +m[2], +m[3], alpha(m[4])]; }
        else if (/^#[0-9a-f]{3,8}$/.test(low)) { result = hex(low); }
        else if (document.documentElement) {
          if (!probe) { probe = document.createElement("i"); probe.style.display = "none"; probe.setAttribute("data-hozon", "1"); }
          if (!probe.isConnected) { document.documentElement.appendChild(probe); }
          probe.style.color = "";
          probe.style.color = value;
          if (probe.style.color) {
            var c = getComputedStyle(probe).color.match(/rgba?\(([\d.]+),\s*([\d.]+),\s*([\d.]+)(?:,\s*([\d.]+))?/);
            if (c) { result = [+c[1], +c[2], +c[3], c[4] === undefined ? 1 : +c[4]]; }
          }
        }
        cache.set(low, result);
        return result;
      }
      function lum(c) { return (0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]) / 255; }
      function hsl(r, g, b) {
        r /= 255; g /= 255; b /= 255;
        var max = Math.max(r, g, b), min = Math.min(r, g, b), h = 0, s = 0, l = (max + min) / 2;
        if (max !== min) {
          var d = max - min;
          s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
          if (max === r) { h = (g - b) / d + (g < b ? 6 : 0); } else if (max === g) { h = (b - r) / d + 2; } else { h = (r - g) / d + 4; }
          h /= 6;
        }
        return [h, s, l];
      }
      function rgb(h, s, l) {
        function f(p, q, t) {
          if (t < 0) { t += 1; } if (t > 1) { t -= 1; }
          if (t < 1 / 6) { return p + (q - p) * 6 * t; }
          if (t < 1 / 2) { return q; }
          if (t < 2 / 3) { return p + (q - p) * (2 / 3 - t) * 6; }
          return p;
        }
        if (s === 0) { return [l * 255, l * 255, l * 255]; }
        var q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
        return [f(p, q, h + 1 / 3) * 255, f(p, q, h) * 255, f(p, q, h - 1 / 3) * 255];
      }
      function shift(c, role) {
        var x = hsl(c[0], c[1], c[2]), h = x[0], s = x[1], l = x[2];
        if (role === "bg") { l = l < 0.45 ? l * 0.84 : 0.08 + (1 - l) * 0.545; s *= 0.85; }
        else if (role === "text") { if (l < 0.55) { l = 0.92 - l * 0.5; } }
        else { l = l > 0.5 ? 0.18 + (1 - l) * 0.4 : l * 0.9; s *= 0.8; }
        var y = rgb(h, s, l);
        return [Math.round(y[0]), Math.round(y[1]), Math.round(y[2]), c[3]];
      }
      function fmt(c) {
        var a = Math.round(c[3] * 1000) / 1000;
        return a >= 1 ? "rgb(" + c[0] + ", " + c[1] + ", " + c[2] + ")" : "rgba(" + c[0] + ", " + c[1] + ", " + c[2] + ", " + a + ")";
      }
      function convert(value, role) { var c = parse(value); return c ? fmt(shift(c, role)) : null; }
      function gradient(value) {
        if (!value || value.indexOf("gradient") < 0 || value.indexOf("url(") >= 0) { return null; }
        var changed = false;
        var out = value.replace(/#[0-9a-fA-F]{3,8}\b|rgba?\([^)]*\)|hsla?\([^)]*\)|\b(?:white|black)\b/g, function (t) {
          var r = convert(t, "bg");
          if (r) { changed = true; return r; }
          return t;
        });
        return changed ? out : null;
      }
      // Custom properties: the name says what they're for; otherwise light ones are backgrounds
      // and dark ones are text. Mid-tone accent colors are left alone.
      function variable(name, value) {
        var v = String(value).trim(), n = name.toLowerCase();
        var triplet = v.match(/^(\d{1,3})(\s*,\s*|\s+)(\d{1,3})(\s*,\s*|\s+)(\d{1,3})$/);
        var c = triplet ? [+triplet[1], +triplet[3], +triplet[5], 1] : parse(v);
        if (!c) { return null; }
        var role;
        if (/(^|-)(bg|background|surface|base|paper|canvas|card|panel|backdrop|page|body-bg|fill)(-|$)/.test(n)) { role = "bg"; }
        else if (/(text|fg|foreground|ink|font|heading|title|label|body-color|link)/.test(n)) { role = "text"; }
        else if (/(border|divider|separator|outline|stroke|line|rule)/.test(n)) { role = "border"; }
        else {
          var x = hsl(c[0], c[1], c[2]);
          if (x[2] > 0.3 && x[2] < 0.7 && x[1] > 0.25) { return null; }
          role = x[2] >= 0.5 ? "bg" : "text";
        }
        var d = shift(c, role);
        if (triplet) { var sep = triplet[2].indexOf(",") >= 0 ? ", " : " "; return d[0] + sep + d[1] + sep + d[2]; }
        return fmt(d);
      }

      // MARK: stylesheets
      var props = [["background-color", "bg"], ["color", "text"], ["border-top-color", "border"], ["border-right-color", "border"],
                   ["border-bottom-color", "border"], ["border-left-color", "border"], ["outline-color", "border"],
                   ["-webkit-text-fill-color", "text"]];
      function important(style, name) { return style.getPropertyPriority(name) === "important" ? "!important" : ""; }
      function declarations(style) {
        var out = "";
        for (var i = 0; i < props.length; i++) {
          var value = style.getPropertyValue(props[i][0]);
          if (!value) { continue; }
          var converted = convert(value, props[i][1]);
          if (converted) { out += props[i][0] + ":" + converted + important(style, props[i][0]) + ";"; }
        }
        var g = gradient(style.getPropertyValue("background-image"));
        if (g) { out += "background-image:" + g + important(style, "background-image") + ";"; }
        for (var k = 0; k < style.length; k++) {
          var name = style[k];
          if (name.indexOf("--") !== 0) { continue; }
          var v = variable(name, style.getPropertyValue(name));
          if (v) { out += name + ":" + v + important(style, name) + ";"; }
        }
        return out;
      }
      function rules(list) {
        var out = "";
        for (var i = 0; i < list.length; i++) {
          var rule = list[i];
          try {
            if (rule.type === 1) {
              var body = declarations(rule.style);
              if (body) { out += rule.selectorText + "{" + body + "}"; }
            } else if (rule.type === 3) {
              var imported = rule.styleSheet ? rules(rule.styleSheet.cssRules) : "";
              var media = rule.media && rule.media.mediaText;
              if (imported) { out += media ? "@media " + media + "{" + imported + "}" : imported; }
            } else if (rule.cssRules) {
              var inner = rules(rule.cssRules);
              if (!inner) { continue; }
              if (rule.type === 4) { out += "@media " + rule.media.mediaText + "{" + inner + "}"; }
              else if (rule.type === 12) { out += "@supports " + rule.conditionText + "{" + inner + "}"; }
              else if (rule.conditionText !== undefined && rule.containerQuery !== undefined) { out += "@container " + rule.conditionText + "{" + inner + "}"; }
              else { out += inner; }
            }
          } catch (e) {}
        }
        return out;
      }
      function add(text) {
        if (!text) { return; }
        var el = document.createElement("style");
        el.setAttribute("data-hozon", "1");
        el.textContent = text;
        document.documentElement.appendChild(el);
        styles.push(el);
      }
      function fetchSheet(sheet) {
        var href = sheet.href, current = gen;
        fetch(href, { credentials: "omit", mode: "cors" })
          .then(function (r) { return r.ok ? r.text() : Promise.reject(); })
          .then(function (text) {
            if (!on || current !== gen) { return; }
            var copy = new CSSStyleSheet();
            copy.replaceSync(text.replace(/@import[^;]+;/g, ""));
            var out = rules(copy.cssRules), media = sheet.media && sheet.media.mediaText;
            add(out && media ? "@media " + media + "{" + out + "}" : out);
            schedule(document.body);
          })
          .catch(function () { schedule(document.body); });
      }
      function sheet(s) {
        if (!s || sheets.has(s)) { return; }
        var owner = s.ownerNode;
        if (owner && owner.getAttribute && owner.getAttribute("data-hozon")) { return; }
        var list = null;
        try { list = s.cssRules; } catch (e) { list = null; }
        if (!list) {
          if (s.href) { sheets.add(s); fetchSheet(s); }
          return;
        }
        sheets.add(s);
        add(rules(list));
      }
      function scanSheets() {
        if (!on || native) { return; }
        for (var i = 0; i < document.styleSheets.length; i++) { sheet(document.styleSheets[i]); }
        if (document.adoptedStyleSheets) { document.adoptedStyleSheets.forEach(sheet); }
      }

      // MARK: computed fallback (unreadable stylesheets, inline styles, scripted colors)
      var skipTags = /^(IMG|VIDEO|CANVAS|PICTURE|IFRAME|EMBED|OBJECT|svg|path|SCRIPT|STYLE|LINK|META|HEAD|BR)$/;
      function schedule(root) {
        if (!on || native || !root) { return; }
        queue.push(root);
        if (timer) { return; }
        timer = setTimeout(function () {
          timer = null;
          var roots = queue;
          queue = [];
          var writes = [];
          roots.forEach(function (r) {
            if (!r.isConnected) { return; }
            var list = [r];
            if (r.querySelectorAll) { list = list.concat(Array.prototype.slice.call(r.querySelectorAll("*"), 0, 4000)); }
            list.forEach(function (el) {
              if (el.nodeType !== 1 || el.__hozonGen === gen || skipTags.test(el.tagName)) { return; }
              el.__hozonGen = gen;
              var cs = getComputedStyle(el);
              var bg = parse(cs.backgroundColor);
              if (bg && bg[3] > 0.3 && lum(bg) > 0.55) { writes.push([el, "background-color", fmt(shift(bg, "bg"))]); }
              var color = parse(cs.color);
              if (color && lum(color) < 0.5) { writes.push([el, "color", fmt(shift(color, "text"))]); }
              var border = parse(cs.borderTopColor);
              if (border && parseFloat(cs.borderTopWidth) > 0 && lum(border) > 0.7) { writes.push([el, "border-color", fmt(shift(border, "border"))]); }
            });
          });
          writes.forEach(function (w) {
            var el = w[0];
            inline.push([el, w[1], el.style.getPropertyValue(w[1]), el.style.getPropertyPriority(w[1])]);
            el.style.setProperty(w[1], w[2], "important");
          });
        }, 150);
      }

      // MARK: lifecycle
      function pageIsDark() {
        var body = document.body;
        if (!body) { return false; }
        var bg = parse(getComputedStyle(body).backgroundColor);
        if (!bg || bg[3] < 0.1) { bg = parse(getComputedStyle(document.documentElement).backgroundColor); }
        if (bg && bg[3] >= 0.1) { return lum(bg) < 0.3; }
        var text = parse(getComputedStyle(body).color);
        return text ? lum(text) > 0.6 : false;
      }
      function decide() {
        if (!on || !document.body) { return; }
        shield(false);
        native = pageIsDark();
        if (native) { return; }
        scanSheets();
        schedule(document.body);
        if (!observer) {
          observer = new MutationObserver(function (records) {
            records.forEach(function (record) {
              record.addedNodes.forEach(function (node) {
                if (node.nodeType !== 1 || (node.getAttribute && node.getAttribute("data-hozon"))) { return; }
                if (node.tagName === "STYLE" || node.tagName === "LINK") {
                  if (node.sheet) { sheet(node.sheet); }
                  node.addEventListener("load", function () { sheet(node.sheet); }, { once: true });
                } else {
                  schedule(node);
                }
              });
            });
          });
          observer.observe(document.documentElement, { childList: true, subtree: true });
        }
        if (!rescan) { rescan = setInterval(scanSheets, 2000); }
      }
      function ready() {
        if (!on) { return; }
        if (document.readyState === "loading") {
          document.addEventListener("DOMContentLoaded", decide, { once: true });
        } else {
          decide();
        }
        window.addEventListener("load", function () {
          // Late stylesheets can turn a page that looked dark light again.
          if (on && native && !pageIsDark()) { native = false; decide(); }
          else if (on && !native) { scanSheets(); schedule(document.body); }
        }, { once: true });
      }

      api.enable = function () {
        if (on) { return; }
        on = true;
        gen += 1;
        native = false;
        base(true);
        if (document.readyState === "loading") { shield(true); }
        ready();
      };
      api.disable = function () {
        if (!on) { return; }
        on = false;
        gen += 1;
        base(false);
        shield(false);
        styles.forEach(function (el) { el.remove(); });
        styles = [];
        inline.forEach(function (entry) {
          if (entry[2]) { entry[0].style.setProperty(entry[1], entry[2], entry[3]); } else { entry[0].style.removeProperty(entry[1]); }
        });
        inline = [];
        sheets = new WeakSet();
        if (observer) { observer.disconnect(); observer = null; }
        if (rescan) { clearInterval(rescan); rescan = null; }
        if (timer) { clearTimeout(timer); timer = null; }
        queue = [];
      };
    })();
    """#

    /// Script that turns dark pages on or off in a page that's already open.
    static func toggle(_ enabled: Bool) -> String {
        source + (enabled ? "\nwindow.__hozonDark.enable();" : "\nwindow.__hozonDark && window.__hozonDark.disable();")
    }

    /// Injected at document start while dark pages are on.
    static var startScript: String { source + "\nwindow.__hozonDark.enable();" }
}
