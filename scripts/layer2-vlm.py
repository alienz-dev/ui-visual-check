#!/usr/bin/env python3
"""Layer 2: CDP screenshot capture + VLM critique via local Anthropic API."""

import argparse
import base64
import json
import signal
import sys
import time
from pathlib import Path

def timeout_handler(signum, frame):
    print("ERROR: 30s timeout exceeded", file=sys.stderr)
    print(json.dumps([]))
    sys.exit(0)

signal.signal(signal.SIGALRM, timeout_handler)
signal.alarm(30)


def find_cdp_endpoint():
    """Auto-detect CDP browser websocket URL on port 9222 or 9223."""
    import urllib.request
    for port in (9222, 9223):
        try:
            resp = urllib.request.urlopen(f"http://localhost:{port}/json/version", timeout=3)
            data = json.loads(resp.read())
            ws_url = data.get("webSocketDebuggerUrl", "")
            if ws_url:
                return ws_url, port
        except Exception:
            continue
    return None, None


def cdp_screenshot(browser_ws_url, port, url, viewport_width):
    """Create target, set viewport, navigate, capture screenshot, close target."""
    import websocket

    # Connect to browser and create a target
    bws = websocket.create_connection(browser_ws_url, timeout=10)
    bws.send(json.dumps({"id": 1, "method": "Target.createTarget", "params": {"url": "about:blank"}}))

    target_id = None
    deadline = time.time() + 5
    while time.time() < deadline:
        bws.settimeout(3)
        msg = json.loads(bws.recv())
        if msg.get("id") == 1:
            target_id = msg.get("result", {}).get("targetId")
            break

    if not target_id:
        bws.close()
        raise RuntimeError("Failed to create CDP target")

    # Get the page websocket URL for this target
    page_ws_url = f"ws://localhost:{port}/devtools/page/{target_id}"

    try:
        ws = websocket.create_connection(page_ws_url, timeout=10)
        msg_id = 0

        def send_cmd(method, params=None):
            nonlocal msg_id
            msg_id += 1
            payload = {"id": msg_id, "method": method, "params": params or {}}
            ws.send(json.dumps(payload))
            deadline_inner = time.time() + 10
            while time.time() < deadline_inner:
                try:
                    ws.settimeout(2)
                    resp = json.loads(ws.recv())
                    if resp.get("id") == msg_id:
                        return resp
                except Exception:
                    break
            return {}

        send_cmd("Page.enable")

        send_cmd("Emulation.setDeviceMetricsOverride", {
            "width": viewport_width,
            "height": 900,
            "deviceScaleFactor": 1,
            "mobile": viewport_width < 768
        })

        send_cmd("Page.navigate", {"url": url})

        # Wait for load event
        load_deadline = time.time() + 10
        while time.time() < load_deadline:
            try:
                ws.settimeout(1)
                msg = json.loads(ws.recv())
                if msg.get("method") == "Page.loadEventFired":
                    break
            except Exception:
                pass

        time.sleep(1)  # render settle

        result = send_cmd("Page.captureScreenshot", {"format": "png"})
        ws.close()
        return result.get("result", {}).get("data", "")
    finally:
        # Close the target
        bws.send(json.dumps({"id": 99, "method": "Target.closeTarget", "params": {"targetId": target_id}}))
        time.sleep(0.2)
        bws.close()


def call_vlm(screenshots, design_context=None):
    """Send screenshots to VLM for critique. Returns findings array."""
    import urllib.request

    content = []
    for vp, b64_data in screenshots:
        content.append({"type": "text", "text": f"Screenshot at {vp}px viewport:"})
        content.append({
            "type": "image",
            "source": {"type": "base64", "media_type": "image/png", "data": b64_data}
        })

    prompt_text = """Analyze these UI screenshots for visual/UX issues. Return ONLY a JSON array of findings.

Each finding must have:
- "finding": description of the issue
- "severity": 1-10 (10 = critical)
- "category": one of [spacing, alignment, contrast, hierarchy, empty-state, responsive, overflow, touch-target]
- "suggestion": specific fix recommendation
- "viewport": which viewport width has the issue (e.g. "375px")

"""
    if design_context:
        prompt_text += f"Design system reference:\n{design_context}\n\n"

    prompt_text += "Return ONLY the JSON array, no markdown fencing, no explanation."
    content.append({"type": "text", "text": prompt_text})

    payload = {
        "model": "claude-sonnet-4-20250514",
        "max_tokens": 4096,
        "messages": [{"role": "user", "content": content}]
    }

    req = urllib.request.Request(
        "http://localhost:8080/v1/messages",
        data=json.dumps(payload).encode(),
        headers={
            "Content-Type": "application/json",
            "x-api-key": "dummy",
            "anthropic-version": "2023-06-01"
        }
    )

    try:
        resp = urllib.request.urlopen(req, timeout=20)
        data = json.loads(resp.read())
        text = ""
        for block in data.get("content", []):
            if block.get("type") == "text":
                text += block.get("text", "")
        text = text.strip()
        if text.startswith("```"):
            text = text.split("\n", 1)[1] if "\n" in text else text[3:]
            if text.endswith("```"):
                text = text[:-3]
            text = text.strip()
        return json.loads(text)
    except Exception as e:
        print(f"WARNING: VLM call failed: {e}", file=sys.stderr)
        return []


def main():
    parser = argparse.ArgumentParser(description="Layer 2: CDP screenshot + VLM critique")
    parser.add_argument("--url", required=True, help="Page URL to screenshot")
    parser.add_argument("--viewports", default="375,768,1280", help="Comma-separated viewport widths")
    parser.add_argument("--design", help="Path to DESIGN.md for token context")
    parser.add_argument("--output", help="Output JSON file path")
    args = parser.parse_args()

    viewports = [int(v.strip()) for v in args.viewports.split(",")]

    ws_url, port = find_cdp_endpoint()
    if not ws_url:
        print("WARNING: No CDP endpoint found on 9222 or 9223", file=sys.stderr)
        findings = []
        output = json.dumps(findings, indent=2)
        if args.output:
            Path(args.output).write_text(output)
        print(output)
        sys.exit(0)

    design_context = None
    if args.design and Path(args.design).exists():
        design_context = Path(args.design).read_text()[:4000]

    screenshot_dir = Path("/tmp/ui-check-screenshots")
    screenshot_dir.mkdir(parents=True, exist_ok=True)
    screenshots = []

    for vp in viewports:
        try:
            b64_data = cdp_screenshot(ws_url, port, args.url, vp)
            if b64_data:
                (screenshot_dir / f"{vp}.png").write_bytes(base64.b64decode(b64_data))
                screenshots.append((vp, b64_data))
                print(f"  ✓ Captured {vp}px ({len(b64_data) // 1024}KB)", file=sys.stderr)
            else:
                print(f"WARNING: Empty screenshot for viewport {vp}", file=sys.stderr)
        except Exception as e:
            print(f"WARNING: Screenshot failed for viewport {vp}: {e}", file=sys.stderr)

    if not screenshots:
        print("WARNING: No screenshots captured", file=sys.stderr)
        findings = []
    else:
        findings = call_vlm(screenshots, design_context)

    if not isinstance(findings, list):
        findings = []

    output = json.dumps(findings, indent=2)
    if args.output:
        Path(args.output).write_text(output)
    print(output)


if __name__ == "__main__":
    main()
