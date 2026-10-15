"""Generate SMS-DELIVER test vectors (written as JSON to argv[1]).

If the third-party `smspdudecoder` package is installed, every single-part
vector is also decoded with it as an independent cross-check of the encoder.
"""
import datetime
import json
import random
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
from pdugen import *  # noqa

try:
    from smspdudecoder.easy import read_incoming_sms
except Exception:  # optional
    read_incoming_sms = None

random.seed(7)
vectors = []
dt = datetime.datetime(2026, 10, 15, 12, 30, 45)


def add(name, pdu, sender, text, ts, tz, concat=None, xcheck=True):
    v = {"name": name, "pdu": pdu, "sender": sender, "text": text, "ts": ts, "tz": tz, "concat": concat}
    if xcheck and read_incoming_sms:
        r = read_incoming_sms(pdu)
        if not concat:
            assert r["content"] == text, (name, r["content"], text)
        assert r["sender"] == sender, (name, r["sender"], sender)
    vectors.append(v)


# 1. plain GSM7 with extension chars
t = "Hello [world] {x} ~|^\\ €5 @£$ äöü"
add("gsm7-ext", deliver("+8613912345678", gsm7_septets(t), "gsm7", dt, 32), "+8613912345678", t, epoch(dt, 32), 32)

# 2. UCS2 Chinese
t = "【中国移动】您的验证码是 123456，5分钟内有效。"
add("ucs2-zh", deliver("10086", ucs2_units(t), "ucs2", dt, 32), "10086", t, epoch(dt, 32), 32)

# 3. UCS2 with emoji (surrogate pairs)
t = "测试表情😀👍🏻结束"
add("ucs2-emoji", deliver("+8613800000000", ucs2_units(t), "ucs2", dt, 32), "+8613800000000", t, epoch(dt, 32), 32)

# 4. alphanumeric sender, negative timezone
t = "Your code is 4242"
add("alnum-negtz", deliver("Alipay", gsm7_septets(t), "gsm7", dt, -20), "Alipay", t, epoch(dt, -20), -20)

# 5. no SMSC in PDU
t = "no smsc"
add("no-smsc", deliver("+15551234567", gsm7_septets(t), "gsm7", dt, 0, smsc=None), "+15551234567", t, epoch(dt, 0), 0)

# 6. long UCS2 Chinese, 8-bit ref, split at 134 octets such that a surrogate pair is cut
long_zh = ("尊敬的客户您好：您本月的账单已出，套餐内通用流量已使用百分之八十，"
           "为避免产生额外费用请关注用量。😀如需办理加油包请回复KT，" * 4)
units = ucs2_units(long_zh)
# force a split in the middle of the emoji surrogate pair
emoji_off = long_zh.index("😀")
byte_off = len(long_zh[:emoji_off].encode("utf-16-be"))
chunks = [units[:byte_off + 2]] + split_units(units[byte_off + 2:], 134)
parts = []
for i, c in enumerate(chunks):
    pdu = deliver("10086", c, "ucs2", dt + datetime.timedelta(seconds=i), 32, udh=concat_udh(0xA7, len(chunks), i + 1))
    parts.append({"pdu": pdu, "seq": i + 1})
vectors.append({"name": "ucs2-long-8bitref", "parts": parts, "total": len(chunks), "ref": 0xA7,
                "text": long_zh, "sender": "10086"})

# 7. long GSM7, 16-bit ref, split so that an escape sequence spans the boundary
long_en = "Price list: " + "item{n} costs €12 [promo] | " * 12
sept = gsm7_septets(long_en)
# find an escape near 150
cut = next(i for i in range(140, 160) if sept[i] == 0x1B)
chunks = [sept[:cut + 1]] + split_units(sept[cut + 1:], 152)
parts = []
for i, c in enumerate(chunks):
    pdu = deliver("+447700900123", c, "gsm7", dt, 4, udh=concat_udh(0x1234, len(chunks), i + 1, ref16=True))
    parts.append({"pdu": pdu, "seq": i + 1})
vectors.append({"name": "gsm7-long-16bitref", "parts": parts, "total": len(chunks), "ref": 0x1234,
                "text": long_en, "sender": "+447700900123"})

# 8. 8-bit printable
add("8bit", deliver("+8613912345678", list(b"plain 8bit"), "8bit", dt, 32), "+8613912345678", "plain 8bit",
    epoch(dt, 32), 32, xcheck=False)

json.dump(vectors, open(sys.argv[1], "w"), ensure_ascii=False, indent=1)
print("wrote", len(vectors), "vectors")
