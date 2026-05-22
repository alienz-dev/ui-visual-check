#!/usr/bin/env python3
"""Layer 3: Heuristic DOM checks via CDP Runtime.evaluate."""

import argparse
import json
import sys
import time
import websocket

TIMEOUT = 15


def cdp_send(ws, method, params=None, timeout=10):
    """Send CDP command and return result."""
    msg_id = int(time.time() * 1000) % 1000000
    msg = {"id": msg_id, "method": method, "params": params or {}}
    ws.send(json.dumps(msg))
    deadline = time.time() + timeout
    while time.time() < deadline:
        resp = json.loads(ws.recv())
        if resp.get("id") == msg_id:
            if "error" in resp:
                raise RuntimeError(f"CDP error: {resp['error']}")
            return resp.get("result", {})
    raise TimeoutError(f"CDP timeout waiting for {method}")


def evaluate(ws, expression):
    """Evaluate JS in page context and return the value."""
    result = cdp_send(ws, "Runtime.evaluate", {
        "expression": expression,
        "returnByValue": True,
        "awaitPromise": True,
    })
    val = result.get("result", {})
    if val.get("type") == "undefined":
        return None
    if "value" in val:
        return val["value"]
    return None


# JavaScript checks executed in page context
CHECK_EMPTY_CONTAINERS = """
(function() {
    var findings = [];
    var sels = '[class*="list"], [class*="grid"], [class*="container"], [role="list"], [role="grid"], main, section';
    var els = document.querySelectorAll(sels);
    for (var i = 0; i < els.length; i++) {
        var el = els[i];
        var rect = el.getBoundingClientRect();
        if (rect.height < 50) continue;
        var text = el.textContent.trim();
        var hasImg = el.querySelector('img, svg, video, canvas');
        if (!text && !hasImg) {
            var id = el.tagName.toLowerCase() + (el.className ? '.' + el.className.split(' ')[0] : '');
            findings.push({check:'empty-container', element:id, severity:7,
                finding:'Container has no visible content (no text, images, or media)',
                suggestion:'Add empty state messaging or placeholder content'});
        }
    }
    return JSON.stringify(findings);
})()
"""

CHECK_TOUCH_TARGETS = """
(function() {
    var findings = [];
    var sels = 'a, button, input, select, textarea, [role="button"], [onclick], [tabindex]';
    var els = document.querySelectorAll(sels);
    for (var i = 0; i < els.length; i++) {
        var el = els[i];
        var rect = el.getBoundingClientRect();
        if (rect.width === 0 && rect.height === 0) continue;
        if (rect.width < 44 || rect.height < 44) {
            var id = el.tagName.toLowerCase() + (el.textContent.trim().substring(0,20) ? '("'+el.textContent.trim().substring(0,20)+'")' : '');
            var sev = (rect.width < 30 || rect.height < 30) ? 8 : 6;
            findings.push({check:'touch-target', element:id, severity:sev,
                finding:'Interactive element is '+Math.round(rect.width)+'x'+Math.round(rect.height)+'px (minimum 44x44px)',
                suggestion:'Increase padding or min-width/min-height to at least 44px'});
        }
    }
    return JSON.stringify(findings);
})()
"""

CHECK_TEXT_OVERFLOW = """
(function() {
    var findings = [];
    var all = document.querySelectorAll('p, span, div, h1, h2, h3, h4, h5, h6, li, td, th, label, a');
    for (var i = 0; i < Math.min(all.length, 500); i++) {
        var el = all[i];
        if (el.scrollWidth > el.clientWidth + 1 || el.scrollHeight > el.clientHeight + 1) {
            var cs = getComputedStyle(el);
            var ov = cs.overflow + cs.overflowX + cs.overflowY;
            if (!/hidden|scroll|auto/.test(ov) && cs.textOverflow !== 'ellipsis') {
                var id = el.tagName.toLowerCase() + (el.className ? '.' + el.className.split(' ')[0] : '');
                findings.push({check:'text-overflow', element:id, severity:6,
                    finding:'Text overflows container (scrollWidth='+el.scrollWidth+' > clientWidth='+el.clientWidth+')',
                    suggestion:'Add overflow:hidden + text-overflow:ellipsis, or allow wrapping'});
            }
        }
    }
    return JSON.stringify(findings);
})()
"""

CHECK_FOCUS_STYLES = """
(function() {
    var findings = [];
    var sels = 'a, button, input, select, textarea, [role="button"], [tabindex="0"]';
    var els = document.querySelectorAll(sels);
    for (var i = 0; i < Math.min(els.length, 100); i++) {
        var el = els[i];
        var rect = el.getBoundingClientRect();
        if (rect.width === 0 && rect.height === 0) continue;
        var cs = getComputedStyle(el);
        // Check if outline is explicitly removed without replacement
        if (cs.outlineStyle === 'none' && cs.boxShadow === 'none') {
            var id = el.tagName.toLowerCase() + (el.textContent.trim().substring(0,20) ? '("'+el.textContent.trim().substring(0,20)+'")' : '');
            findings.push({check:'missing-focus', element:id, severity:6,
                finding:'Interactive element has outline:none with no box-shadow alternative',
                suggestion:'Add :focus-visible styles with outline or box-shadow for keyboard users'});
        }
    }
    return JSON.stringify(findings);
})()
"""

CHECK_CONTRAST = """
(function() {
    function luminance(r, g, b) {
        var a = [r, g, b].map(function(v) {
            v /= 255;
            return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
        });
        return 0.2126 * a[0] + 0.7152 * a[1] + 0.0722 * a[2];
    }
    function parseColor(str) {
        var m = str.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)/);
        if (m) return [parseInt(m[1]), parseInt(m[2]), parseInt(m[3])];
        return null;
    }
    function contrastRatio(l1, l2) {
        var lighter = Math.max(l1, l2);
        var darker = Math.min(l1, l2);
        return (lighter + 0.05) / (darker + 0.05);
    }
    var findings = [];
    var els = document.querySelectorAll('p, span, h1, h2, h3, h4, h5, h6, li, a, button, label, td, th');
    for (var i = 0; i < Math.min(els.length, 200); i++) {
        var el = els[i];
        if (!el.textContent.trim()) continue;
        var rect = el.getBoundingClientRect();
        if (rect.width === 0 || rect.height === 0) continue;
        var cs = getComputedStyle(el);
        var fg = parseColor(cs.color);
        var bg = parseColor(cs.backgroundColor);
        if (!fg || !bg) continue;
        if (bg[0] === 0 && bg[1] === 0 && bg[2] === 0 && cs.backgroundColor.indexOf('rgba(0, 0, 0, 0') === 0) continue;
        var fgL = luminance(fg[0], fg[1], fg[2]);
        var bgL = luminance(bg[0], bg[1], bg[2]);
        var ratio = contrastRatio(fgL, bgL);
        var fontSize = parseFloat(cs.fontSize);
        var isBold = parseInt(cs.fontWeight) >= 700;
        var isLarge = fontSize >= 18 || (isBold && fontSize >= 14);
        var threshold = isLarge ? 3.0 : 4.5;
        if (ratio < threshold) {
            var id = el.tagName.toLowerCase() + (el.textContent.trim().substring(0,20) ? '("'+el.textContent.trim().substring(0,20)+'")' : '');
            var sev = ratio < 3.0 ? 9 : 7;
            findings.push({check:'contrast', element:id, severity:sev,
                finding:'Contrast ratio '+ratio.toFixed(2)+':1 (needs '+threshold+':1). Color: '+cs.color+' on '+cs.backgroundColor,
                suggestion:'Increase contrast — darken text or lighten background to meet WCAG AA'});
        }
    }
    return JSON.stringify(findings);
})()
"""


def main():
    parser = argparse.ArgumentParser(description="Layer 3: Heuristic DOM checks via CDP")
    parser.add_argument("--url", required=True, help="Page URL to check")
    parser.add_argument("--viewport", type=int, default=1280, help="Viewport width (375|768|1280)")
    parser.add_argument("--output", default="/tmp/heuristic-findings.json", help="Output JSON path")
    parser.add_argument("--ws-url", help="CDP WebSocket URL (auto-detected if not provided)")
    args = parser.parse_args()

    start = time.time()

    # Get WebSocket URL
    ws_url = args.ws_url
    if not ws_url:
        import urllib.request
        try:
            resp = urllib.request.urlopen("http://localhost:9222/json/version", timeout=5)
            data = json.loads(resp.read())
            ws_url = data["webSocketDebuggerUrl"]
        except Exception as e:
            print(json.dumps([]), file=sys.stdout)
            print(f"ERROR: Cannot connect to CDP: {e}", file=sys.stderr)
            sys.exit(0)

    # Connect
    try:
        ws = websocket.create_connection(ws_url, timeout=TIMEOUT)
    except Exception as e:
        print(json.dumps([]), file=sys.stdout)
        print(f"ERROR: WebSocket connection failed: {e}", file=sys.stderr)
        sys.exit(0)

    try:
        # Enable page
        cdp_send(ws, "Page.enable")

        # Set viewport
        cdp_send(ws, "Emulation.setDeviceMetricsOverride", {
            "width": args.viewport,
            "height": 900,
            "deviceScaleFactor": 1,
            "mobile": args.viewport < 768,
        })

        # Navigate
        cdp_send(ws, "Page.navigate", {"url": args.url})
        # Wait for load
        time.sleep(2)

        # Run all checks
        all_findings = []
        checks = [
            CHECK_EMPTY_CONTAINERS,
            CHECK_TOUCH_TARGETS,
            CHECK_TEXT_OVERFLOW,
            CHECK_FOCUS_STYLES,
            CHECK_CONTRAST,
        ]

        for check_js in checks:
            if time.time() - start > TIMEOUT - 2:
                print("WARNING: Timeout approaching, skipping remaining checks", file=sys.stderr)
                break
            result = evaluate(ws, check_js)
            if result:
                try:
                    findings = json.loads(result)
                    all_findings.extend(findings)
                except (json.JSONDecodeError, TypeError):
                    pass

        # Write output
        with open(args.output, "w") as f:
            json.dump(all_findings, f, indent=2)

        print(json.dumps(all_findings, indent=2))

    finally:
        ws.close()


if __name__ == "__main__":
    main()
