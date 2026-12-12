#!/usr/bin/env python3
"""QA 用的 Modbus TCP 伺服器：只回 FC 3（Holding Registers），數值隨時間變化，給輪詢趨勢截圖用。
用法：python3 scripts/qa-modbus.py 15020"""
import math, random, socket, struct, sys, threading, time

def regs(start, count):
    t = time.time()
    v = [235 + 15 * math.sin(t / 10), 1013 + random.uniform(-3, 3), 1200 + int(t) % 1000,
         0 if int(t) % 40 < 6 else 1, 1450 + random.uniform(-8, 8), 52 + 4 * math.sin(t / 5), 0, 2205 + random.uniform(-5, 5)]
    return [int(v[(start + i) % len(v)]) & 0xFFFF for i in range(count)]

def serve(conn):
    with conn:
        while True:
            head = conn.recv(7)
            if len(head) < 7:
                return
            tx, _, length, unit = struct.unpack(">HHHB", head)
            pdu = conn.recv(length - 1)
            if pdu[0] == 3:
                start, count = struct.unpack(">HH", pdu[1:5])
                body = bytes([3, count * 2]) + b"".join(struct.pack(">H", r) for r in regs(start, count))
            else:
                body = bytes([pdu[0] | 0x80, 1])   # 其他功能碼回「不支援」
            conn.sendall(struct.pack(">HHHB", tx, 0, len(body) + 1, unit) + body)

s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 15020))
s.listen(4)
while True:
    c, _ = s.accept()
    threading.Thread(target=serve, args=(c,), daemon=True).start()
