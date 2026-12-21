"""Drive the real LuCI UI with Playwright against the host stack."""
import datetime
import json
import os
import socket
import sys
import time

from playwright.sync_api import sync_playwright

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
from harness import TESTS  # noqa
from pdugen import *  # noqa

W = os.environ.get("SMSF_WORK") or str(TESTS / ".work" / "ui")
OUT = W + "/shots"
os.makedirs(OUT, exist_ok=True)
BASE = "http://127.0.0.1:8080/cgi-bin/luci"
LOCALE = sys.argv[1] if len(sys.argv) > 1 else "zh-CN"
fails = []


def check(name, cond, info=""):
    print(("  ok   " if cond else "  FAIL ") + name, "" if cond else info)
    if not cond:
        fails.append(name)


def modem(req):
    s = socket.socket(socket.AF_UNIX)
    s.connect(W + "/modem.ctl")
    s.sendall((json.dumps(req) + "\n").encode())
    data = b""
    while not data.endswith(b"\n"):
        data += s.recv(65536)
    return json.loads(data)


dt = datetime.datetime.now().replace(microsecond=0)


def sms(sender, text, minutes_ago=0, **kw):
    t = dt - datetime.timedelta(minutes=minutes_ago)
    try:
        return deliver(sender, gsm7_septets(text), "gsm7", t, 32, **kw)
    except ValueError:
        return deliver(sender, ucs2_units(text), "ucs2", t, 32, **kw)


def seed():
    msgs = [
        ("95588", "【工商银行】您尾号6789卡10月15日12:01快捷支付支出(财付通-微信支付)128.00元，余额3,456.78元。", 50),
        ("10086", "【中国移动】尊敬的客户，您本月套餐内通用流量已使用80%，剩余4.2GB。回复KT办理加油包。", 35),
        ("+8613912345678", "晚上一起吃饭吗？老地方见 🍜", 20),
        ("Alipay", "Your verification code is 482913. Do not share it with anyone.", 12),
        ("+447700900123", "<b>html is shown as text</b> & not rendered <script>alert(1)</script>", 5),
    ]
    for sender, text, ago in msgs:
        modem({"op": "add", "mem": "SM", "pdu": sms(sender, text, ago)})
    long_text = ("【中国联通】尊敬的用户：您的宽带账户将于2026年10月31日到期。为避免影响使用，请及时续费。"
                 "续费可通过联通APP、营业厅或回复XF办理。如已续费请忽略本短信。感谢您的支持！") * 2
    units = ucs2_units(long_text)
    chunks = split_units(units, 134)
    for i, c in enumerate(chunks):
        modem({"op": "add", "mem": "ME", "pdu": deliver("10010", c, "ucs2", dt - datetime.timedelta(minutes=2), 32,
                                                         udh=concat_udh(0x42, len(chunks), i + 1))})
    # an incomplete one: only part 1 of 3
    part = ucs2_units("【京东】您的订单已发货，快递单号JD0012345678，预计明天送达。查看物流详情请点击链接或打开京东APP。")
    modem({"op": "add", "mem": "SM", "pdu": deliver("10690000", part, "ucs2", dt - datetime.timedelta(minutes=1), 32,
                                                     udh=concat_udh(0x10, 3, 1))})


with sync_playwright() as pw:
    browser = pw.chromium.launch()
    ctx = browser.new_context(locale=LOCALE, viewport={"width": 1280, "height": 900})
    page = ctx.new_page()
    errors = []
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.on("response", lambda r: errors.append("HTTP %d %s" % (r.status, r.url)) if r.status >= 400 else None)

    page.goto(BASE + "/")
    page.fill("#luci_password", "test")
    page.locator("button.cbi-button-positive").click()
    page.wait_for_load_state("networkidle")

    # empty inbox first (push_existing=0, first start)
    page.goto(BASE + "/admin/services/smsforward/inbox")
    page.wait_for_selector(".smsf-toolbar")
    check("inbox renders", page.locator("h2").first.inner_text() != "")

    seed()
    page.click(".smsf-toolbar .cbi-button-action")  # read now
    page.wait_for_function("document.querySelectorAll('.smsf-text').length >= 7", timeout=20000)
    time.sleep(0.5)
    rows = page.locator(".smsf-text").all_inner_texts()
    check("7 messages shown", len(rows) == 7, rows)
    check("html shown escaped", any("<script>" in r for r in rows), rows)
    check("no script injected", page.locator("td.smsf-text b").count() == 0)
    check("long sms joined", any(r.count("【中国联通】") == 2 for r in rows))
    page.screenshot(path=OUT + "/inbox-%s.png" % LOCALE, full_page=True)

    # filter
    page.fill(".smsf-toolbar input[type=search]", "10086")
    time.sleep(0.3)
    check("filter works", page.locator(".smsf-text").count() == 1)
    page.fill(".smsf-toolbar input[type=search]", "")
    time.sleep(0.3)

    # push again on one message
    btn = page.locator("tr:has(td.smsf-sender:text-is('95588')) .cbi-button-action")
    n0 = len(open(W + "/pushover.jsonl").read().splitlines()) if os.path.exists(W + "/pushover.jsonl") else 0
    btn.click()
    time.sleep(1.5)
    n1 = len(open(W + "/pushover.jsonl").read().splitlines())
    check("manual push from inbox", n1 == n0 + 1, (n0, n1))

    # delete single
    page.locator("tr:has(td.smsf-sender:text-is('Alipay')) .cbi-button-remove").click()
    page.locator(".modal .cbi-button-negative").click()
    page.wait_for_function("document.querySelectorAll('.smsf-text').length == 6", timeout=10000)
    check("single delete", page.locator(".smsf-text").count() == 6)

    # select two and delete
    page.locator("tr:has(td.smsf-sender:text-is('10086')) input[type=checkbox]").check()
    page.locator("tr:has(td.smsf-sender:text-is('95588')) input[type=checkbox]").check()
    page.click(".smsf-toolbar .cbi-button-remove")
    page.locator(".modal .cbi-button-negative").click()
    page.wait_for_function("document.querySelectorAll('.smsf-text').length == 4", timeout=10000)
    check("batch delete", page.locator(".smsf-text").count() == 4)
    page.screenshot(path=OUT + "/inbox-after-delete-%s.png" % LOCALE, full_page=True)

    # settings page
    page.goto(BASE + "/admin/services/smsforward/settings")
    page.wait_for_selector("#cbid\\.smsforward\\.main\\.device, [data-name=device]", timeout=15000)
    page.screenshot(path=OUT + "/settings-%s.png" % LOCALE, full_page=True)
    # probe
    page.locator("[data-name=_probe] button").click()
    page.wait_for_selector(".modal pre", timeout=15000)
    check("probe shows modem identity", "RM520N" in page.locator(".modal").inner_text())
    page.screenshot(path=OUT + "/probe-%s.png" % LOCALE)
    page.locator(".modal button").last.click()
    # test push
    page.locator("[data-name=_test] button").click()
    page.wait_for_selector(".alert-message", timeout=15000)
    time.sleep(0.5)
    txt = page.locator("#tabmenu ~ * .alert-message, .alert-message").all_inner_texts()
    check("test push notification", any(("测试" in t or "Test" in t) for t in txt), txt)
    # advanced tab
    page.locator("[data-tab=advanced]").first.click()
    time.sleep(0.3)
    page.screenshot(path=OUT + "/settings-advanced-%s.png" % LOCALE, full_page=True)

    # change interval and save & apply
    page.locator("[data-tab=general]").first.click()
    page.fill("#widget\\.cbid\\.smsforward\\.main\\.interval", "45")
    page.locator(".cbi-page-actions .cbi-button-apply").first.click()
    time.sleep(6)
    cfg = open("/etc/config/smsforward").read()
    check("interval saved to uci", "option interval '45'" in cfg, cfg)
    # no procd in the test stack: the daemon must notice the changed config file itself
    time.sleep(1)

    # clear all
    page.goto(BASE + "/admin/services/smsforward/inbox")
    page.wait_for_selector(".smsf-text")
    status_txt = page.locator(".smsf-status").inner_text()
    check("interval change applied", "45" in status_txt, status_txt)
    page.click(".smsf-toolbar .cbi-button-negative")
    page.locator(".modal .cbi-button-negative").click()
    page.wait_for_function("document.querySelectorAll('.smsf-text').length == 0", timeout=10000)
    check("clear all", page.locator(".smsf-text").count() == 0)

    # mobile layout
    mp = ctx.new_page()
    mp.set_viewport_size({"width": 390, "height": 800})
    seed()
    mp.goto(BASE + "/admin/services/smsforward/inbox")
    mp.wait_for_selector(".smsf-toolbar")
    mp.click(".smsf-toolbar .cbi-button-action")
    mp.wait_for_function("document.querySelectorAll('.smsf-text').length >= 6", timeout=20000)
    mp.screenshot(path=OUT + "/inbox-mobile-%s.png" % LOCALE, full_page=True)

    # login page 403 and the status overview page (needs luci-mod-status
    # backends that are not part of this test stack) are expected
    real_errors = [e for e in errors if not (e.endswith("/cgi-bin/luci/") or "/admin/status/overview" in e or "/cgi-bin/cgi-exec" in e)]
    check("no JS errors", not real_errors, real_errors)
    browser.close()

print("RESULT:", "ALL PASSED" if not fails else fails)
sys.exit(1 if fails else 0)
