"""Optional Chromium smoke test. Run tools/preview.py first."""
import os
from pathlib import Path
from playwright.sync_api import sync_playwright

url = (Path(__file__).resolve().parents[1] / 'build/demo.html').as_uri()
with sync_playwright() as pw:
    browser = pw.chromium.launch(executable_path=os.getenv('CHROMIUM'))
    for width in [1280, 375]:
        page = browser.new_page(viewport=dict(width=width, height=920), is_mobile=width < 500)
        errors = []
        page.on('pageerror', lambda e: errors.append(str(e)))
        page.set_default_timeout(5000)
        page.goto(url)
        page.click('[data-id=hall]')
        assert 'Below 1000 Mbps' in page.text_content('#app')
        assert '720.6' in page.text_content('#app')
        page.screenshot(path=f'build/topology-{width}.png', full_page=True)
        assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
        page.click('text=Clients')
        assert '-88 dBm' in page.text_content('#app')
        page.evaluate("nodes[1].state='stale';delete nodes[1].radios;nodes[0].label='<img src=x>';refreshMesh()")
        assert '-88 dBm' not in page.text_content('#app')
        assert not page.locator('#app img').count()
        page.evaluate("nodes[0].label='Living room'")
        page.click('text=Roaming')
        page.wait_for_selector('text=would suggest')
        assert '9 dB' in page.text_content('#app')
        assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
        page.screenshot(path=f'build/roaming-{width}.png', full_page=True)
        page.click('#manage')
        page.fill('#mesh-ssid', 'New Wi-Fi')
        page.screenshot(path=f'build/manage-{width}.png', full_page=True)
        assert page.evaluate('document.documentElement.scrollWidth <= innerWidth')
        page.fill('#mesh-key', 'example123')
        page.click('#app button:has-text("Preview")')
        assert 'do not match' in page.text_content('#app')
        page.fill('#mesh-repeat', 'example123')
        page.click('#app button:has-text("Preview")')
        page.click('#modal button:has-text("Apply")')
        page.wait_for_selector('text=All participating APs verified.')
        assert page.input_value('#mesh-key') == ''
        page.click('#app button:has-text("Rollback")')
        page.click('#modal button:has-text("Cancel")')
        page.select_option('#mesh-candidate', 'attic')
        page.click('text=Check AP')
        page.click('#modal button:has-text("Enroll AP")')
        page.wait_for_selector('text=All participating APs verified.')
        assert not errors, errors
        print(width, 'ok')
        page.close()
    browser.close()
