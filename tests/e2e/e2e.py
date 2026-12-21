"""End-to-end test: ubusd + mock modem + mock Pushover + smsforwardd."""
import datetime
import json
import os
import shutil
import socket
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
from harness import HOST, LIB, PKG_FILES, work_dir, ucode_cmd, host_env, free_port, require_host  # noqa
from pdugen import *  # noqa

require_host()
WORK = work_dir("e2e")
CONFDIR = WORK / "config"
SOCK = WORK / "ubus.sock"
DEV = str(WORK / "ttyMOCK")
CTL = str(WORK / "modem.ctl")
REC = str(WORK / "pushover.jsonl")
STORE = str(WORK / "store")
PORT = free_port()

env = host_env(SMSFORWARD_PUSHOVER_URL="http://127.0.0.1:%d/1/messages.json" % PORT,
               SMSFORWARD_UBUS_SOCKET=SOCK, SMSFORWARD_UCI_CONFDIR=CONFDIR)
procs = []
fails = []


def check(name, cond, info=""):
    if cond:
        print("  ok  ", name)
    else:
        print("  FAIL", name, info)
        fails.append(name)


def ubus(method, args=None, timeout=30):
    cmd = [str(HOST / "bin" / "ubus"), "-s", str(SOCK), "-t", str(timeout), "call", "smsforward", method]
    if args is not None:
        cmd.append(json.dumps(args))
    r = subprocess.run(cmd, env=env, capture_output=True, text=True)
    if r.returncode != 0:
        return {"_rc": r.returncode, "_err": r.stderr.strip()}
    return json.loads(r.stdout or "{}")


def modem(req):
    s = socket.socket(socket.AF_UNIX)
    s.connect(CTL)
    s.sendall((json.dumps(req) + "\n").encode())
    data = b""
    while not data.endswith(b"\n"):
        data += s.recv(65536)
    return json.loads(data)


def pushes():
    if not os.path.exists(REC):
        return []
    return [json.loads(l) for l in open(REC)]


def write_config(**kw):
    o = dict(enabled="1", device=DEV, interval="300", mode="archive", max_messages="500",
             concat_timeout="30", store_dir=STORE, debug="1")
    o.update(kw)
    po = dict(enabled="1", token="atoken", user="ukey", title="{sender}", priority="0")
    for k in list(o):
        if k.startswith("po_"):
            po[k[3:]] = o.pop(k)
    with open(CONFDIR / "smsforward", "w") as f:
        f.write("config smsforward 'main'\n")
        for k, v in o.items():
            f.write("\toption %s '%s'\n" % (k, v))
        f.write("\tlist storage 'SM'\n\tlist storage 'ME'\n\n")
        f.write("config pushover 'pushover'\n")
        for k, v in po.items():
            f.write("\toption %s '%s'\n" % (k, v))


daemon = None


def start_daemon(extra_env=None):
    global daemon
    e = dict(env)
    if extra_env:
        e.update(extra_env)
    log = open(WORK / "daemon.log", "a")
    cmd = ucode_cmd(WORK, PKG_FILES / "smsforwardd")
    cmd.insert(1, "-S")
    daemon = subprocess.Popen(cmd, env=e, stdout=log, stderr=log)
    for _ in range(50):
        r = ubus("status")
        if "pid" in r:
            return r
        time.sleep(0.1)
    raise SystemExit("daemon did not come up")


def stop_daemon():
    global daemon
    if daemon:
        daemon.terminate()
        daemon.wait(5)
        daemon = None


dt = datetime.datetime.now().replace(microsecond=0)


def sms(sender, text, enc="auto", tzq=32, **kw):
    if enc == "auto":
        try:
            u = gsm7_septets(text)
            enc = "gsm7"
        except ValueError:
            enc = "ucs2"
    units = gsm7_septets(text) if enc == "gsm7" else ucs2_units(text)
    return deliver(sender, units, enc, dt, tzq, **kw)


def long_sms(sender, text, ref, size=134):
    units = ucs2_units(text)
    chunks = split_units(units, size)
    return [deliver(sender, c, "ucs2", dt, 32, udh=concat_udh(ref, len(chunks), i + 1)) for i, c in enumerate(chunks)]


def main():
    CONFDIR.mkdir()

    procs.append(subprocess.Popen([str(HOST / "sbin" / "ubusd"), "-s", str(SOCK)], env=env))
    procs.append(subprocess.Popen([sys.executable, "-I", str(LIB / "mock_modem.py"), DEV, CTL],
                                  stdout=open(WORK / "modem.log", "w"), stderr=subprocess.STDOUT))
    procs.append(subprocess.Popen([sys.executable, "-I", str(LIB / "mock_pushover.py"), str(PORT), REC]))
    time.sleep(1)

    print("[1] first start: existing messages are archived but not pushed")
    modem({"op": "add", "mem": "SM", "pdu": sms("10086", "旧短信一"), "stat": 1})
    modem({"op": "add", "mem": "ME", "pdu": sms("+8613900000001", "old message two")})
    write_config()
    start_daemon()
    time.sleep(2)
    lst = ubus("list")
    check("two messages listed", lst.get("total") == 2, lst)
    check("first-sync messages skipped", all(m["push"]["state"] == "skipped" for m in lst.get("messages", [])), lst)
    d = modem({"op": "dump"})
    check("archive mode emptied modem", d["storage"] == {"SM": {}, "ME": {}}, d["storage"])
    check("CNMI 2,2 fixed to store-and-notify", d["cnmi"].startswith("2,1"), d["cnmi"])
    st = ubus("status")
    check("storage usage reflects archived deletions", st["storage"]["SM"]["used"] == 0 and st["storage"]["ME"]["used"] == 0, st["storage"])
    check("no pushes yet", len(pushes()) == 0)
    st = ubus("status")
    check("status port ok", st.get("port_ok") is True and st.get("last_error") is None, st)
    check("status holders show mock", any(h["comm"].startswith("python") for h in st.get("holders", [])), st.get("holders"))

    print("[2] new Chinese SMS is pushed")
    text = "【招商银行】您尾号1234的账户于10月15日收入人民币5,000.00元，余额8,888.88元。😀"
    modem({"op": "add", "mem": "SM", "pdu": sms("95555", text)})
    r = ubus("poll")
    check("poll ok", r.get("ok") is True, r)
    p = pushes()
    check("one push", len(p) == 1, p)
    if p:
        check("push text utf-8 intact", p[-1]["message"] == text, p[-1])
        check("push title = sender", p[-1]["title"] == "95555", p[-1])
        check("push timestamp", p[-1].get("timestamp") == str(epoch(dt, 32)), p[-1])
        check("form encoded", p[-1]["_ctype"].startswith("application/x-www-form-urlencoded"), p[-1]["_ctype"])
    lst = ubus("list")
    m = lst["messages"][0]
    check("newest first", m["text"] == text, m)
    check("push state sent", m["push"]["state"] == "sent", m)

    print("[3] long SMS, parts out of order across polls")
    long_text = "尊敬的客户：您的宽带将于2026年10月31日到期，" * 12 + "回复TD退订"
    parts = long_sms("10010", long_text, 0x5A)
    check("long message has 3+ parts", len(parts) >= 3, len(parts))
    modem({"op": "add", "mem": "ME", "pdu": parts[2]})
    ubus("poll")
    lst = ubus("list")
    m = lst["messages"][0]
    check("partial message shown incomplete", not m["complete"] and m["have"] == 1, m)
    check("partial not pushed yet", m["push"]["state"] == "pending" and len(pushes()) == 1, m)
    for pd in [parts[0]] + parts[3:] + [parts[1]]:
        modem({"op": "add", "mem": "SM", "pdu": pd})
    ubus("poll")
    lst = ubus("list")
    m = [x for x in lst["messages"] if x["sender"] == "10010"][0]
    check("long message complete", m["complete"] and m["text"] == long_text, m["text"][:60])
    check("long message pushed once", len(pushes()) == 2 and pushes()[-1]["message"] == long_text)

    print("[3b] duplicate delivery of the same PDU")
    dup = sms("+8613900000011", "重复投递测试")
    modem({"op": "add", "mem": "SM", "pdu": dup})
    modem({"op": "add", "mem": "ME", "pdu": dup})
    n = len(pushes())
    ubus("poll")
    lst = ubus("list")
    d = modem({"op": "dump"})
    check("duplicate shown once", sum(1 for x in lst["messages"] if x["text"] == "重复投递测试") == 1)
    check("duplicate pushed once", len(pushes()) == n + 1, len(pushes()) - n)
    check("both copies removed from modem", d["storage"] == {"SM": {}, "ME": {}}, d["storage"])

    print("[4] stale OK from another program -> no deletion this round")
    modem({"op": "add", "mem": "SM", "pdu": sms("+8613900000002", "stale test")})
    modem({"op": "fault", "name": "stale_ok"})
    r = ubus("poll")
    d = modem({"op": "dump"})
    # the first command (SM listing) got a stale OK, so nothing of SM was deleted
    check("listing flagged as unexpected", r.get("ok") is False and "will retry" in (r.get("error") or ""), r)
    check("message kept on modem", len(d["storage"]["SM"]) == 1, d["storage"])
    r = ubus("poll")
    d = modem({"op": "dump"})
    check("next poll recovers", r.get("ok") is True and d["storage"]["SM"] == {}, (r, d["storage"]))
    lst = ubus("list")
    check("no duplicate after recovery", sum(1 for x in lst["messages"] if x["text"] == "stale test") == 1)

    print("[4b] storage switched by another program mid-command")
    modem({"op": "add", "mem": "SM", "pdu": sms("+8613900000009", "flip test")})
    modem({"op": "add", "mem": "ME", "pdu": sms("+8613900000010", "flip test ME")})
    modem({"op": "fault", "name": "flip"})
    n_before = ubus("list")["total"]
    r = ubus("poll")
    d = modem({"op": "dump"})
    check("mismatching storage rejected", r.get("ok") is False and len(d["storage"]["SM"]) == 1 and len(d["storage"]["ME"]) == 1, (r, d["storage"]))
    check("nothing ingested from mismatched listing", ubus("list")["total"] == n_before)
    r = ubus("poll")
    lst = ubus("list")
    texts = [m["text"] for m in lst["messages"]]
    check("recovered with correct attribution", r.get("ok") and texts.count("flip test") == 1 and texts.count("flip test ME") == 1, (r, texts[:4]))

    print("[5] URC between +CMGL header and PDU, echo on")
    modem({"op": "fault", "name": "urc_mid"})
    modem({"op": "echo", "on": True})
    modem({"op": "add", "mem": "SM", "pdu": sms("+8613900000003", "urc test")})
    r = ubus("poll")
    lst = ubus("list")
    check("parsed despite URC and echo", any(x["text"] == "urc test" for x in lst["messages"]) and r.get("ok"), r)
    modem({"op": "clear_fault", "name": "urc_mid"})
    modem({"op": "echo", "on": False})

    print("[6] modem without chained command support, ME unsupported")
    modem({"op": "fault", "name": "nochain"})
    modem({"op": "fault", "name": "nome"})
    modem({"op": "add", "mem": "SM", "pdu": sms("+8613900000004", "nochain test")})
    r = ubus("poll")
    lst = ubus("list")
    d = modem({"op": "dump"})
    check("fallback to unchained works", any(x["text"] == "nochain test" for x in lst["messages"]), r)
    check("deleted with unchained commands", d["storage"]["SM"] == {}, d["storage"])
    check("ME error reported", "ME" in (r.get("error") or ""), r)
    modem({"op": "clear_fault", "name": "nochain"})
    modem({"op": "clear_fault", "name": "nome"})

    print("[7] push failure -> retry with backoff, then resend")
    urllib.request.urlopen("http://127.0.0.1:%d/mode/down" % PORT).read()
    modem({"op": "add", "mem": "SM", "pdu": sms("+8613900000005", "retry me")})
    ubus("poll")
    m = [x for x in ubus("list")["messages"] if x["text"] == "retry me"][0]
    check("push pending after failure", m["push"]["state"] == "pending" and m["push"]["tries"] == 1 and m["push"]["err"], m["push"])
    urllib.request.urlopen("http://127.0.0.1:%d/mode/ok" % PORT).read()
    r = ubus("resend", {"id": m["id"]})
    m = [x for x in ubus("list")["messages"] if x["text"] == "retry me"][0]
    check("manual resend ok", r.get("ok") is True and m["push"]["state"] == "sent", (r, m["push"]))
    urllib.request.urlopen("http://127.0.0.1:%d/mode/bad" % PORT).read()
    r = ubus("test_push", {})
    check("pushover error message surfaced", r.get("ok") is False and "user identifier" in (r.get("error") or ""), r)
    urllib.request.urlopen("http://127.0.0.1:%d/mode/ok" % PORT).read()
    r = ubus("test_push", {"token": "wrong"})
    check("test_push uses form values", r.get("ok") is False and "token is invalid" in r.get("error", ""), r)
    r = ubus("test_push", {})
    check("test_push ok", r.get("ok") is True, r)

    print("[8] incomplete long SMS expires and is pushed with marker")
    parts = long_sms("10086", "这是一条只收到部分内容的长短信。" * 15, 0x77)
    modem({"op": "add", "mem": "SM", "pdu": parts[0]})
    ubus("poll")
    n_before = len(pushes())
    print("     waiting 31s for concat timeout...")
    time.sleep(31)
    ubus("poll")
    m = [x for x in ubus("list")["messages"] if x["sender"] == "10086" and x["total"] > 1][0]
    check("expired flagged", m["expired"] and not m["complete"], m)
    check("pushed with missing marker", len(pushes()) == n_before + 1 and "[…]" in pushes()[-1]["message"])
    for pd in parts[1:]:
        modem({"op": "add", "mem": "SM", "pdu": pd})
    ubus("poll")
    m = [x for x in ubus("list")["messages"] if x["sender"] == "10086" and x["total"] > 1][0]
    check("late parts complete the message", m["complete"], m)
    check("completed text re-pushed", len(pushes()) == n_before + 2 and "[…]" not in pushes()[-1]["message"])

    print("[9] delete and clear (archive mode)")
    lst = ubus("list")
    total = lst["total"]
    r = ubus("delete", {"ids": [lst["messages"][0]["id"], lst["messages"][1]["id"]]})
    check("delete two", r.get("deleted") == 2 and ubus("list")["total"] == total - 2, r)
    r = ubus("list", {"offset": 1, "limit": 2})
    check("pagination", len(r["messages"]) == 2 and r["offset"] == 1, r)
    r = ubus("clear")
    check("clear all", ubus("list")["total"] == 0, r)
    stop_daemon()
    check("store persisted", os.path.exists(STORE + "/messages.json"))

    print("[10] keep mode: messages stay on modem, delete removes them there")
    write_config(mode="keep")
    modem({"op": "add", "mem": "SM", "pdu": sms("+8613900000006", "keep one")})
    modem({"op": "add", "mem": "ME", "pdu": sms("+8613900000007", "keep two")})
    parts = long_sms("10010", "保留模式下的长短信测试内容。" * 12, 0x33)
    idxs = [modem({"op": "add", "mem": "SM", "pdu": pd})["idx"] for pd in parts]
    start_daemon()
    time.sleep(2)
    d = modem({"op": "dump"})
    lst = ubus("list")
    check("keep mode leaves modem untouched", len(d["storage"]["SM"]) == 1 + len(parts) and len(d["storage"]["ME"]) == 1, d["storage"])
    check("keep mode lists 3", lst["total"] == 3, lst["total"])
    check("on_modem reported", all(m["on_modem"] for m in lst["messages"]), [m["on_modem"] for m in lst["messages"]])
    # pushed? (store existed -> not first sync -> pending -> sent)
    check("keep mode pushes new messages", sum(1 for x in pushes() if x["message"] in ("keep one", "keep two")) == 2)
    lm = [m for m in lst["messages"] if m["total"] > 1][0]
    r = ubus("delete", {"ids": [lm["id"]]})
    d = modem({"op": "dump"})
    check("multi-part deleted from modem", r.get("deleted") == 1 and len(d["storage"]["SM"]) == 1, (r, d["storage"]))
    # external removal: another tool deletes 'keep two'
    me_idx = list(d["storage"]["ME"].keys())[0]
    modem({"op": "remove", "mem": "ME", "idx": int(me_idx)})
    ubus("poll")
    m = [x for x in ubus("list")["messages"] if x["text"] == "keep two"][0]
    check("externally removed -> not on modem", m["on_modem"] == [], m)
    r = ubus("clear")
    d = modem({"op": "dump"})
    check("clear in keep mode empties modem", d["storage"]["SM"] == {} and ubus("list")["total"] == 0, d["storage"])

    print("[10b] slow module: long listing survives a short idle timeout, steady state uses unread-only listing")
    stop_daemon()
    write_config(mode="keep", at_timeout="2")
    modem({"op": "delay", "seconds": 0.4})
    for i in range(8):
        modem({"op": "add", "mem": "ME", "pdu": sms("+86139000001%02d" % i, "slow %d" % i), "stat": 1})
    start_daemon()
    time.sleep(6)
    lst = ubus("list")
    st = ubus("status")
    check("8 slow messages read (3.2 s listing, 2 s idle timeout)", sum(1 for m in lst["messages"] if m["text"].startswith("slow ")) == 8, (lst["total"], st.get("last_error")))
    t0 = time.time()
    r = ubus("poll")
    dt_poll = time.time() - t0
    st = ubus("status")
    check("steady-state poll is quick (unread only)", r.get("ok") and dt_poll < 1.5 and st["storage"]["ME"]["full"] is False, (dt_poll, st["storage"]))
    modem({"op": "add", "mem": "ME", "pdu": sms("+8613900000199", "new while keeping")})
    ubus("poll")
    st = ubus("status")
    check("new unread picked up without full listing", any(m["text"] == "new while keeping" for m in ubus("list")["messages"]) and st["storage"]["ME"]["full"] is False, st["storage"]["ME"])
    # another program reads a new message first (marks it read) -> count mismatch -> full listing
    idx = modem({"op": "add", "mem": "ME", "pdu": sms("+8613900000198", "read by someone else")})["idx"]
    modem({"op": "stat", "mem": "ME", "idx": idx, "stat": 1})
    ubus("poll")
    st = ubus("status")
    check("read-by-others message found via full listing", any(m["text"] == "read by someone else" for m in ubus("list")["messages"]) and st["storage"]["ME"]["full"] is True, st["storage"]["ME"])
    # external deletion -> count mismatch -> full listing -> flagged not on modem
    d = modem({"op": "dump"})
    first = sorted(int(k) for k in d["storage"]["ME"])[0]
    modem({"op": "remove", "mem": "ME", "idx": first})
    ubus("poll")
    gone = [m for m in ubus("list")["messages"] if not m["on_modem"]]
    check("external deletion noticed", len(gone) == 1, len(gone))
    modem({"op": "delay", "seconds": 0})
    ubus("clear")
    stop_daemon()
    write_config(mode="keep")
    start_daemon()

    print("[11] ports / probe / port missing")
    r = ubus("probe", {"device": DEV})
    check("probe ok", r.get("ok") is True and any("RM520N" in l for x in r["results"] for l in x["lines"]), r)
    r = ubus("ports")
    check("ports call works", "ports" in r, r)
    stop_daemon()
    write_config(device=str(WORK / "nonexistent"))
    start_daemon()
    time.sleep(2)
    st = ubus("status")
    check("missing port reported", st.get("port_ok") is False and "does not exist" in (st.get("last_error") or ""), st)
    stop_daemon()

    print("[12] uclient-fetch path (no curl in PATH)")
    bindir = str(WORK / "bin")
    os.makedirs(bindir)
    for tool in ["sh", "stty"]:
        os.symlink(shutil.which(tool), bindir + "/" + tool)
    os.symlink(str(HOST / "bin" / "uclient-fetch"), bindir + "/uclient-fetch")
    write_config()
    start_daemon({"PATH": bindir})
    modem({"op": "add", "mem": "SM", "pdu": sms("+8613900000008", "via uclient 你好")})
    n = len(pushes())
    ubus("poll")
    check("pushed via uclient-fetch", len(pushes()) == n + 1 and pushes()[-1]["message"] == "via uclient 你好", pushes()[-1:])
    urllib.request.urlopen("http://127.0.0.1:%d/mode/bad" % PORT).read()
    r = ubus("test_push", {})
    check("uclient error mapped", r.get("ok") is False and "400" in r.get("error", ""), r)
    urllib.request.urlopen("http://127.0.0.1:%d/mode/ok" % PORT).read()
    stop_daemon()

    print("[12b] config changed on disk without a reload signal is picked up")
    write_config(enabled="0", device=DEV)
    start_daemon()
    st = ubus("status")
    check("starts disabled", st.get("enabled") is False, st.get("enabled"))
    time.sleep(1.1)  # mtime granularity
    write_config(enabled="1", device=DEV, interval="77")
    st = ubus("status")
    check("enabled after config change", st.get("enabled") is True and st.get("interval") == 77, (st.get("enabled"), st.get("interval")))
    time.sleep(2)
    st = ubus("status")
    check("polling started after enabling", st.get("last_poll", 0) > 0 and st.get("port_ok") is True, st)
    time.sleep(1.1)
    write_config(enabled="1", device=str(WORK / "nonexistent"))
    r = ubus("poll")
    st = ubus("status")
    check("device change applied", st.get("device", "").endswith("nonexistent") and st.get("port_ok") is False, st.get("device"))
    stop_daemon()

    print("[13] corrupt store is moved aside")
    with open(STORE + "/messages.json", "w") as f:
        f.write("{broken")
    start_daemon()
    check("starts with corrupt store", ubus("list").get("total") == 0)
    check("corrupt store kept as .bad", os.path.exists(STORE + "/messages.json.bad"))
    stop_daemon()

    print("[14] real-time mode (+CMTI) and port contention fallback")
    modem({"op": "hold_slave", "on": True})
    write_config(realtime="1", interval="300")
    start_daemon()
    time.sleep(2)
    st = ubus("status")
    check("realtime blocked when port is shared",
          st.get("realtime") is True and st.get("realtime_active") is False and st.get("realtime_blocked") == "shared", st)

    modem({"op": "set_cnmi", "cnmi": "0,0,0,0,0"})
    modem({"op": "set_qurccfg", "val": "usbat"})
    modem({"op": "hold_slave", "on": False})
    r = ubus("poll")
    st = ubus("status")
    d = modem({"op": "dump"})
    check("realtime active once port is free",
          r.get("ok") is True and st.get("realtime_active") is True and st.get("realtime_blocked") is None and st.get("poll_interval") == 300, st)
    check("CNMI and Quectel urcport configured for realtime",
          d.get("cnmi") == "2,1,0,0,0" and d.get("qurccfg") == "all", (d.get("cnmi"), d.get("qurccfg")))

    n0 = len(pushes())
    t0 = time.time()
    modem({"op": "add", "mem": "ME", "pdu": sms("95588", "实时短信验证码 8848"), "notify": True})
    deadline = t0 + 3.0
    while time.time() < deadline and len(pushes()) < n0 + 1:
        time.sleep(0.05)
    dt_rt = time.time() - t0
    d = modem({"op": "dump"})
    check("realtime single SMS pushed quickly",
          len(pushes()) == n0 + 1 and dt_rt < 3.0 and pushes()[-1]["message"] == "实时短信验证码 8848", (len(pushes()) - n0, dt_rt, pushes()[-1:]))
    check("realtime single SMS archived", d["storage"]["ME"] == {}, d["storage"])

    n0 = len(pushes())
    rt_long_text = "实时长短信分段合并测试内容。" * 10
    parts = long_sms("10086", rt_long_text, 0x61)
    check("realtime long SMS has 3+ parts", len(parts) >= 3, len(parts))
    for pd in parts:
        modem({"op": "add", "mem": "ME", "pdu": pd, "notify": True})
        time.sleep(0.08)
    deadline = time.time() + 4.0
    while time.time() < deadline and len(pushes()) < n0 + 1:
        time.sleep(0.05)
    time.sleep(0.5)
    d = modem({"op": "dump"})
    check("realtime long SMS joined and pushed once",
          len(pushes()) == n0 + 1 and pushes()[-1]["message"] == rt_long_text, (len(pushes()) - n0, pushes()[-1:]))
    check("realtime long SMS archived", d["storage"]["ME"] == {}, d["storage"])

    r = ubus("probe", {"device": DEV})
    st = ubus("status")
    check("probe works while watching", r.get("ok") is True and st.get("realtime_active") is True, (r, st))

    time.sleep(1.1)
    write_config(realtime="1", mode="keep", interval="300")
    ubus("poll")
    modem({"op": "add", "mem": "SM", "pdu": sms("10010", "realtime keep delete"), "notify": True})
    deadline = time.time() + 3.0
    found = None
    while time.time() < deadline:
        matches = [m for m in ubus("list")["messages"] if m["text"] == "realtime keep delete"]
        if matches:
            found = matches[0]
            break
        time.sleep(0.05)
    check("realtime keep SMS ingested", found is not None)
    if found:
        r = ubus("delete", {"ids": [found["id"]]})
        d = modem({"op": "dump"})
        st = ubus("status")
        check("delete works while watching",
              r.get("deleted") == 1 and d["storage"]["SM"] == {} and st.get("realtime_active") is True, (r, d["storage"], st))

    modem({"op": "raw_out", "data": "\r\n+CSQ: 25,99\r\n\r\nOK\r\n"})
    time.sleep(0.5)
    st = ubus("status")
    check("foreign idle traffic pauses realtime",
          st.get("realtime_active") is False and st.get("realtime_blocked") == "shared", st)

    modem({"op": "hold_slave", "on": True})
    time.sleep(1.1)
    write_config(realtime="1", interval="10")
    ubus("poll")
    st = ubus("status")
    check("holder pauses realtime after reload",
          st.get("realtime_active") is False and st.get("realtime_blocked") == "shared", st)

    modem({"op": "hold_slave", "on": False})
    ubus("poll")
    st = ubus("status")
    check("realtime resumes when holder releases port",
          st.get("realtime_active") is True and st.get("realtime_blocked") is None, st)

    time.sleep(1.1)
    write_config(realtime="0", interval="300")
    ubus("poll")
    st = ubus("status")
    check("realtime=0 disables watching", st.get("realtime") is False and st.get("realtime_active") is False, st)
    modem({"op": "add", "mem": "SM", "pdu": sms("95555", "disabled realtime test"), "notify": True})
    time.sleep(1.0)
    check("realtime=0 ignores idle +CMTI",
          not any(m["text"] == "disabled realtime test" for m in ubus("list")["messages"]))
    ubus("poll")
    check("manual poll reads message when realtime=0",
          any(m["text"] == "disabled realtime test" for m in ubus("list")["messages"]))

    modem({"op": "hold_slave", "on": True})
    stop_daemon()


try:
    main()
except BaseException:
    import traceback
    traceback.print_exc()
    fails.append("exception")
finally:
    stop_daemon()
    for p in procs:
        p.terminate()
    print("\nRESULT:", "ALL PASSED" if not fails else "%d FAILED: %s" % (len(fails), fails))
    sys.exit(1 if fails else 0)
