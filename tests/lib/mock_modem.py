"""Simulated 3GPP modem AT port on a pseudo terminal.

The slave side is symlinked to the given path. A control UNIX socket accepts
JSON commands to inject messages and faults.
"""
import json
import os
import pty
import re
import select
import socket
import sys
import time

link, ctl_path = sys.argv[1], sys.argv[2]

master, slave = pty.openpty()
slave_name = os.ttyname(slave)
if os.path.lexists(link):
    os.unlink(link)
os.symlink(slave_name, link)

state = {
    "cmgf": 0,
    "mem1": "SM",
    "cnmi": "2,2,0,0,0",       # deliberately "direct to TE" to test the fix-up
    "qurccfg": None,
    "slave_fd": slave,
    "storage": {"SM": {}, "ME": {}},
    "capacity": {"SM": 50, "ME": 180},
    "faults": set(),
    "log": [],
    "echo": False,
}

ctl = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
if os.path.exists(ctl_path):
    os.unlink(ctl_path)
ctl.bind(ctl_path)
ctl.listen(5)

buf = b""


def out(s):
    os.write(master, s.encode())


def respond(lines, final="OK"):
    data = "".join("\r\n%s\r\n" % l for l in lines)
    data += "\r\n%s\r\n" % final
    out(data)


def free_index(mem):
    used = state["storage"][mem]
    for i in range(state["capacity"][mem]):
        if i not in used:
            return i
    return None


def run_single(cmd):
    """Execute one extended command (without AT prefix). Returns (lines, error)."""
    m = re.fullmatch(r"\+CMGF=(\d)", cmd)
    if m:
        state["cmgf"] = int(m.group(1))
        return [], None
    if cmd == "+CMGF?":
        return ["+CMGF: %d" % state["cmgf"]], None
    m = re.fullmatch(r'\+CPMS="(\w+)"(?:,.*)?', cmd)
    if m:
        mem = m.group(1)
        if mem not in state["storage"] or "nome" in state["faults"] and mem == "ME":
            return None, "+CMS ERROR: 302"
        state["mem1"] = mem
        u = len(state["storage"][mem])
        c = state["capacity"][mem]
        return ["+CPMS: %d,%d,%d,%d,%d,%d" % (u, c, u, c, u, c)], None
    if cmd == "+CPMS?":
        mem = state["mem1"]
        u = len(state["storage"][mem])
        return ['+CPMS: "%s",%d,%d,"SM",0,50,"SM",0,50' % (mem, u, state["capacity"][mem])], None
    m = re.fullmatch(r"\+CMGL=(\d)", cmd)
    if m:
        if state["cmgf"] != 0:
            return None, "+CMS ERROR: 304"
        if "flip" in state["faults"]:
            # another program on another channel switches the storage mid-line
            state["faults"].discard("flip")
            state["mem1"] = "ME" if state["mem1"] == "SM" else "SM"
        lines = []
        want = int(m.group(1))
        for idx in sorted(state["storage"][state["mem1"]]):
            stat, pdu = state["storage"][state["mem1"]][idx]
            if want != 4 and stat != want:
                continue
            lines.append("+CMGL: %d,%d,,%d" % (idx, stat, len(pdu) // 2 - 8))
            if "urc_mid" in state["faults"]:
                lines.append("+CMTI: \"SM\",99")
            lines.append(pdu)
            if stat == 0:
                state["storage"][state["mem1"]][idx] = (1, pdu)
        return lines, None
    m = re.fullmatch(r"\+CMGD=(\d+)", cmd)
    if m:
        idx = int(m.group(1))
        if idx not in state["storage"][state["mem1"]]:
            return None, "+CMS ERROR: 321"
        del state["storage"][state["mem1"]][idx]
        state["log"].append("deleted %s:%d" % (state["mem1"], idx))
        return [], None
    if cmd == "+CNMI?":
        return ["+CNMI: " + state["cnmi"]], None
    m = re.fullmatch(r"\+CNMI=([\d,]+)", cmd)
    if m:
        state["cnmi"] = m.group(1)
        return [], None
    if cmd == '+QURCCFG="urcport"':
        if state.get("qurccfg") is None:
            return None, "ERROR"
        return ['+QURCCFG: "urcport","%s"' % state["qurccfg"]], None
    m = re.fullmatch(r'\+QURCCFG="urcport","(\w+)"', cmd)
    if m:
        if state.get("qurccfg") is None:
            return None, "ERROR"
        state["qurccfg"] = m.group(1)
        return [], None
    if cmd == "+CSCA?":
        return ['+CSCA: "+8613800210500",145'], None
    if cmd == "I":
        return ["Quectel", "RM520N-GL", "Revision: MOCK"], None
    if cmd == "":
        return [], None
    return None, "ERROR"


def handle(line):
    line = line.strip()
    if not line:
        return
    if state["echo"]:
        out(line + "\r\n")
    state["log"].append(line)
    if "stale_ok" in state["faults"]:
        state["faults"].discard("stale_ok")
        out("\r\n+CSQ: 20,99\r\n\r\nOK\r\n")
        time.sleep(0.05)
    if not line.upper().startswith("AT"):
        respond([], "ERROR")
        return
    body = line[2:]
    if body.upper() == "I":
        cmds = ["I"]
    else:
        cmds = [c.strip() for c in body.split(";")] if body else [""]
        if len(cmds) > 1 and "nochain" in state["faults"]:
            respond([], "ERROR")
            return
    all_lines = []
    for c in cmds:
        lines, err = run_single(c)
        if err:
            respond(all_lines, err)
            return
        all_lines += lines
    if "slow" in state["faults"]:
        time.sleep(1)
    delay = state.get("per_msg_delay", 0)
    if delay and any(c.startswith("+CMGL") for c in cmds):
        # like an RM520N reading ME: each stored message takes a while
        for l in all_lines:
            if l.startswith("+CMGL"):
                time.sleep(delay)
            out("\r\n%s\r\n" % l)
        out("\r\nOK\r\n")
        return
    respond(all_lines)


def control(conn):
    data = b""
    while not data.endswith(b"\n"):
        chunk = conn.recv(65536)
        if not chunk:
            break
        data += chunk
    req = json.loads(data)
    op = req["op"]
    res = {"ok": True}
    if op == "add":
        mem = req.get("mem", "SM")
        idx = free_index(mem)
        state["storage"][mem][idx] = (req.get("stat", 0), req["pdu"])
        res["idx"] = idx
        if req.get("notify") and re.match(r"^[12],1\b", state["cnmi"]):
            out('\r\n+CMTI: "%s",%d\r\n' % (mem, idx))
    elif op == "hold_slave":
        if req["on"]:
            if state["slave_fd"] is None:
                state["slave_fd"] = os.open(slave_name, os.O_RDWR | os.O_NOCTTY)
        else:
            if state["slave_fd"] is not None:
                os.close(state["slave_fd"])
                state["slave_fd"] = None
    elif op == "set_cnmi":
        state["cnmi"] = req["cnmi"]
    elif op == "set_qurccfg":
        state["qurccfg"] = req["val"]
    elif op == "raw_out":
        out(req["data"])
    elif op == "fault":
        state["faults"].add(req["name"])
    elif op == "clear_fault":
        state["faults"].discard(req["name"])
    elif op == "delay":
        state["per_msg_delay"] = req["seconds"]
    elif op == "stat":
        mem, idx = req["mem"], req["idx"]
        st, pdu = state["storage"][mem][idx]
        state["storage"][mem][idx] = (req["stat"], pdu)
    elif op == "echo":
        state["echo"] = req["on"]
    elif op == "dump":
        res["storage"] = {m: {str(k): v for k, v in s.items()} for m, s in state["storage"].items()}
        res["cnmi"] = state["cnmi"]
        res["qurccfg"] = state.get("qurccfg")
        res["log"] = state["log"][-50:]
    elif op == "remove":
        state["storage"][req["mem"]].pop(req["idx"], None)
    conn.sendall((json.dumps(res) + "\n").encode())
    conn.close()


print("mock modem on", slave_name, "->", link, flush=True)
while True:
    r, _, _ = select.select([master, ctl], [], [])
    if ctl in r:
        conn, _ = ctl.accept()
        try:
            control(conn)
        except Exception as e:  # noqa
            print("control error", e, flush=True)
    if master in r:
        try:
            data = os.read(master, 4096)
        except OSError:
            time.sleep(0.02)
            continue
        buf += data
        while b"\r" in buf:
            line, buf = buf.split(b"\r", 1)
            buf = buf.lstrip(b"\n")
            handle(line.decode(errors="replace"))
