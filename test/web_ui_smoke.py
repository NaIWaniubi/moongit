from __future__ import annotations

import json
import time
from pathlib import Path

from playwright.sync_api import sync_playwright


ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "submission" / "evidence"
OUT.mkdir(parents=True, exist_ok=True)


def wait_for_text(page, selector: str, expected: str) -> str:
    deadline = time.monotonic() + 60
    text = ""
    while time.monotonic() < deadline:
        text = page.locator(selector).inner_text().strip()
        if expected in text:
            return text
        page.wait_for_timeout(100)
    raise AssertionError(f"{selector} did not contain {expected!r}; got {text!r}")


with sync_playwright() as p:
    browser = p.chromium.launch(headless=True)
    page = browser.new_page(viewport={"width": 1440, "height": 1000}, device_scale_factor=1)
    console_errors: list[str] = []
    page_errors: list[str] = []
    page.on("console", lambda message: console_errors.append(message.text) if message.type == "error" else None)
    page.on("pageerror", lambda error: page_errors.append(str(error)))

    page.goto("http://127.0.0.1:8882", wait_until="networkidle")
    wait_for_text(page, "#coreStatusText", "就绪")
    wait_for_text(page, "#statObjects", "3")
    wait_for_text(page, "#statEdges", "2")
    repo = {
        "objects": page.locator("#statObjects").inner_text().strip(),
        "edges": page.locator("#statEdges").inner_text().strip(),
        "root": page.locator("#graphRootLabel").inner_text().strip(),
    }
    assert repo["objects"] == "3", repo
    assert repo["edges"] == "2", repo
    page.screenshot(path=str(OUT / "object-explorer-repo.png"), full_page=True)

    page.locator("#fixturePack").click()
    wait_for_text(page, "#statObjects", "5")
    wait_for_text(page, "#statEdges", "4")
    wait_for_text(page, "#statDeltas", "1")
    wait_for_text(page, "#packChecksum", "有效")
    delta_sizes = page.locator("#deltaSizes").inner_text().strip()
    delta_ops = page.locator("#deltaOps").inner_text().strip()
    assert "14 B" in delta_sizes and "KiB" in delta_sizes, delta_sizes
    assert delta_ops == "3", delta_ops
    pack = {
        "objects": page.locator("#statObjects").inner_text().strip(),
        "edges": page.locator("#statEdges").inner_text().strip(),
        "deltas": page.locator("#statDeltas").inner_text().strip(),
        "checksum": page.locator("#packChecksum").inner_text().strip(),
        "delta_sizes": delta_sizes,
        "delta_operations": delta_ops,
    }
    page.screenshot(path=str(OUT / "object-explorer-pack.png"), full_page=True)

    page.set_viewport_size({"width": 390, "height": 844})
    page.wait_for_timeout(250)
    overflow = page.evaluate("document.documentElement.scrollWidth - window.innerWidth")
    assert overflow <= 1, f"mobile horizontal overflow: {overflow}"
    page.screenshot(path=str(OUT / "object-explorer-mobile.png"), full_page=True)

    assert not console_errors, console_errors
    assert not page_errors, page_errors
    result = {
        "core_status": page.locator("#coreStatusText").inner_text().strip(),
        "repo": repo,
        "pack": pack,
        "mobile_overflow_px": overflow,
        "console_errors": console_errors,
        "page_errors": page_errors,
        "screenshots": [
            "submission/evidence/object-explorer-repo.png",
            "submission/evidence/object-explorer-pack.png",
            "submission/evidence/object-explorer-mobile.png",
        ],
    }
    (OUT / "object-explorer-browser.json").write_text(
        json.dumps(result, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    print(json.dumps(result, ensure_ascii=False, indent=2))
    browser.close()
