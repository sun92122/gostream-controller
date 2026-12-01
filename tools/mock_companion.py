#!/usr/bin/env python3
"""
Mock Bitfocus Companion Server (HTTP Port 8000 + Satellite TCP Port 16622)
供 DuetPad 本機與區網開發除錯使用（純 Python 3 標準函式庫，免安裝第三方套件）：

1. HTTP Remote Control & Web UI (預設 :8000):
   - GET  /                         互動式 Mock Admin GUI（含即時按鍵編輯、Connected Surfaces、變數與日誌）
   - GET  /tablet                   即時同步的 Mock Web Buttons（/buttons, /emulator 別名）
   - GET  /mock/state               JSON 狀態快照（供 Mock GUI 自動同步）
   - POST /api/location/<p>/<r>/<c>/press | down | up | rotate-left | rotate-right | step
   - POST|GET /api/location/<p>/<r>/<c>/style   修改 text / color / bgcolor / png64 並推播給 Satellite
   - GET|POST /api/custom-variable/<name>/value
   - GET  /api/variable/<connection>/<name>/value
   - POST /api/surfaces/rescan

2. Companion Satellite API (預設 TCP :16622):
   - 握手送出 BEGIN CompanionVersion=4.3.0-mock ApiVersion=1.8.0
   - 支援 ADD-DEVICE / REMOVE-DEVICE / PING -> PONG / KEY-PRESS / KEY-ROTATE / QUIT
   - 支援即時推播 KEY-STATE（Base64 TEXT、COLOR、TEXTCOLOR、FONT_SIZE、TYPE、PRESSED、LOCATION、72x72 RGB BITMAP）
"""

import argparse
import base64
import json
import shlex
import socket
import sys
import threading
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import parse_qs, unquote, urlparse

DEFAULT_HOST = "0.0.0.0"
DEFAULT_HTTP_PORT = 8000
DEFAULT_SATELLITE_PORT = 16622


def parse_hex_rgb(color_str: str, fallback: Tuple[int, int, int] = (28, 34, 46)) -> Tuple[int, int, int]:
    s = (color_str or "").strip()
    if s.startswith("#") and len(s) == 7:
        try:
            return int(s[1:3], 16), int(s[3:5], 16), int(s[5:7], 16)
        except ValueError:
            pass
    if s.startswith("rgb(") and s.endswith(")"):
        parts = [p.strip() for p in s[4:-1].split(",")]
        if len(parts) == 3:
            try:
                return tuple(max(0, min(255, int(p))) for p in parts)  # type: ignore[return-value]
            except ValueError:
                pass
    return fallback


def format_color_for_session(hex_color: str, mode: str) -> str:
    r, g, b = parse_hex_rgb(hex_color)
    if mode == "rgb":
        return f"rgb({r},{g},{b})"
    return f"#{r:02x}{g:02x}{b:02x}"


class BitmapCache:
    """快取 72x72 24-bit RGB 原始點陣圖（Base64），避免每次重算。"""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._cache: Dict[Tuple[str, bool, str], str] = {}

    def get_bitmap_b64(self, bgcolor: str, pressed: bool, key_type: str, size: int = 72) -> str:
        key = (bgcolor, pressed, key_type)
        with self._lock:
            cached = self._cache.get(key)
            if cached is not None:
                return cached

        r, g, b = parse_hex_rgb(bgcolor)
        if pressed:
            r = min(255, int(r * 1.25 + 45))
            g = min(255, int(g * 1.25 + 45))
            b = min(255, int(b * 1.25 + 45))

        border = (255, 255, 255) if pressed else (min(255, r + 42), min(255, g + 42), min(255, b + 42))
        accent = (96, 165, 250) if key_type in ("PAGEUP", "PAGEDOWN", "PAGENUM") else (248, 113, 113)

        buf = bytearray(size * size * 3)
        for y in range(size):
            for x in range(size):
                idx = (y * size + x) * 3
                is_border = x < 2 or y < 2 or x >= size - 2 or y >= size - 2
                is_tally_bar = (y >= 4 and y <= 7 and x >= 10 and x < size - 10) and (
                    pressed or key_type in ("PAGEUP", "PAGEDOWN", "PAGENUM")
                )
                if is_border:
                    px = border
                elif is_tally_bar:
                    px = accent
                else:
                    px = (r, g, b)
                buf[idx] = px[0]
                buf[idx + 1] = px[1]
                buf[idx + 2] = px[2]

        encoded = base64.b64encode(bytes(buf)).decode("ascii")
        with self._lock:
            self._cache[key] = encoded
        return encoded


BITMAP_CACHE = BitmapCache()


class SatelliteSession:
    def __init__(
        self,
        conn: socket.socket,
        peer_ip: str,
        device_id: str,
        product_name: str,
        keys_total: int,
        keys_per_row: int,
        bitmaps: int,
        colors_mode: str,
        text_enabled: bool,
        text_style: bool,
    ) -> None:
        self.conn = conn
        self.send_lock = threading.Lock()
        self.peer_ip = peer_ip
        self.device_id = device_id
        self.product_name = product_name
        self.keys_total = max(1, min(128, keys_total))
        self.keys_per_row = max(1, min(16, keys_per_row))
        self.bitmaps = bitmaps
        self.colors_mode = colors_mode
        self.text_enabled = text_enabled
        self.text_style = text_style
        self.current_page = 1
        self.connected_at = datetime.now().strftime("%H:%M:%S")
        self.last_ping = time.time()

    def send_line(self, line: str) -> bool:
        payload = (line.rstrip("\r\n") + "\n").encode("utf-8")
        try:
            with self.send_lock:
                self.conn.sendall(payload)
            return True
        except OSError:
            return False


class MockCompanionState:
    def __init__(self) -> None:
        self.lock = threading.RLock()
        self.start_time = time.time()
        self.custom_vars: Dict[str, str] = {
            "cue": "intro",
            "show": "DuetPad Demo",
            "status": "READY",
            "mic_gain": "0 dB",
        }
        self.module_vars: Dict[Tuple[str, str], str] = {
            ("gostream", "pgm"): "1",
            ("gostream", "pvw"): "2",
            ("gostream", "rec"): "OFF",
            ("gostream", "live"): "OFF",
            ("internal", "version"): "4.3.0-mock",
        }
        self.button_press_counts: Dict[str, int] = {}
        self.recent_events: List[str] = []
        self.pages: Dict[int, Dict[Tuple[int, int], Dict[str, Any]]] = {}
        self.page_names: Dict[int, str] = {
            1: "GoStream Switcher",
            2: "Audio & Macros",
            3: "Encoders & Cues",
        }
        self.sessions: Dict[str, SatelliteSession] = {}
        self._init_default_buttons()

    def _make_btn(
        self,
        text: str,
        bgcolor: str = "#1b202a",
        color: str = "#ffffff",
        btn_type: str = "BUTTON",
        action: str = "",
        font_size: int = 14,
    ) -> Dict[str, Any]:
        return {
            "text": text,
            "bgcolor": bgcolor,
            "color": color,
            "type": btn_type,
            "pressed": False,
            "action": action,
            "font_size": font_size,
            "step": 0,
        }

    def _init_default_buttons(self) -> None:
        # Page 1: GoStream Switcher (4x8)
        p1: Dict[Tuple[int, int], Dict[str, Any]] = {}
        for col in range(8):
            cam_num = col + 1
            is_pgm = cam_num == 1
            p1[(0, col)] = self._make_btn(
                f"CAM {cam_num}",
                bgcolor="#dc2626" if is_pgm else "#1e293b",
                action=f"pgm:{cam_num}",
            )

        row1_defs = [
            ("PVW 1", "#16a34a", "pvw:1"),
            ("PVW 2", "#15803d", "pvw:2"),
            ("PVW 3", "#1e293b", "pvw:3"),
            ("PVW 4", "#1e293b", "pvw:4"),
            ("CUT", "#ca8a04", "cut"),
            ("AUTO", "#2563eb", "auto"),
            ("REC", "#334155", "toggle_rec"),
            ("LIVE", "#334155", "toggle_live"),
        ]
        for col, (txt, bg, act) in enumerate(row1_defs):
            p1[(1, col)] = self._make_btn(txt, bgcolor=bg, action=act)

        row2_defs = [
            ("DSK 1", "#1e293b", "toggle"),
            ("DSK 2", "#1e293b", "toggle"),
            ("USK 1", "#1e293b", "toggle"),
            ("USK 2", "#1e293b", "toggle"),
            ("MV A", "#0f766e", "toggle"),
            ("MV B", "#1e293b", "toggle"),
            ("CUE NEXT", "#4f46e5", "cue_next"),
            ("FTB", "#7f1d1d", "toggle"),
        ]
        for col, (txt, bg, act) in enumerate(row2_defs):
            p1[(2, col)] = self._make_btn(txt, bgcolor=bg, action=act)

        row3_defs = [
            ("M1", "#6d28d9", "macro"),
            ("M2", "#6d28d9", "macro"),
            ("M3", "#6d28d9", "macro"),
            ("M4", "#6d28d9", "macro"),
            ("RESCAN", "#0369a1", "rescan"),
            ("PG -", "#0f172a", "pagedown", "PAGEDOWN"),
            ("PG 1", "#1e3a8a", "pagenum", "PAGENUM"),
            ("PG +", "#0f172a", "pageup", "PAGEUP"),
        ]
        for col, item in enumerate(row3_defs):
            txt, bg, act = item[0], item[1], item[2]
            btype = item[3] if len(item) > 3 else "BUTTON"
            p1[(3, col)] = self._make_btn(txt, bgcolor=bg, btn_type=btype, action=act)
        self.pages[1] = p1

        # Page 2: Audio & Macros (4x8)
        p2: Dict[Tuple[int, int], Dict[str, Any]] = {}
        p2_labels = [
            ("MIC 1 ON", "#15803d", "toggle"),
            ("MIC 2 ON", "#15803d", "toggle"),
            ("BGM AFV", "#d97706", "toggle"),
            ("TALKBACK", "#0284c7", "momentary"),
            ("LOWER 3RD", "#4338ca", "toggle"),
            ("LOGO", "#4338ca", "toggle"),
            ("STINGER", "#be123c", "momentary"),
            ("PAUSE", "#334155", "toggle"),
        ]
        for idx, (txt, bg, act) in enumerate(p2_labels):
            p2[(0, idx)] = self._make_btn(txt, bgcolor=bg, action=act)
        for row in range(1, 4):
            for col in range(8):
                if row == 3 and col == 5:
                    p2[(row, col)] = self._make_btn("PG -", bgcolor="#0f172a", btn_type="PAGEDOWN", action="pagedown")
                elif row == 3 and col == 6:
                    p2[(row, col)] = self._make_btn("PG 2", bgcolor="#1e3a8a", btn_type="PAGENUM", action="pagenum")
                elif row == 3 and col == 7:
                    p2[(row, col)] = self._make_btn("PG +", bgcolor="#0f172a", btn_type="PAGEUP", action="pageup")
                else:
                    p2[(row, col)] = self._make_btn(f"A{row*8+col+1}", bgcolor="#1b202a")
        self.pages[2] = p2

        # Page 3: Encoders & Cues
        p3: Dict[Tuple[int, int], Dict[str, Any]] = {}
        p3[(0, 0)] = self._make_btn("GAIN\n0 dB", bgcolor="#0f766e", action="rotary_gain")
        p3[(0, 1)] = self._make_btn("CUE:\nintro", bgcolor="#1d4ed8", action="cue_set:intro")
        p3[(0, 2)] = self._make_btn("CUE:\nmain", bgcolor="#1d4ed8", action="cue_set:main")
        p3[(0, 3)] = self._make_btn("CUE:\nqa", bgcolor="#1d4ed8", action="cue_set:qa")
        p3[(0, 4)] = self._make_btn("CUE:\nend", bgcolor="#1d4ed8", action="cue_set:end")
        p3[(3, 5)] = self._make_btn("PG -", bgcolor="#0f172a", btn_type="PAGEDOWN", action="pagedown")
        p3[(3, 6)] = self._make_btn("PG 3", bgcolor="#1e3a8a", btn_type="PAGENUM", action="pagenum")
        p3[(3, 7)] = self._make_btn("PG +", bgcolor="#0f172a", btn_type="PAGEUP", action="pageup")
        self.pages[3] = p3

    def record_event(self, message: str) -> None:
        ts = datetime.now().strftime("%H:%M:%S")
        line = f"[{ts}] {message}"
        with self.lock:
            self.recent_events.insert(0, line)
            if len(self.recent_events) > 80:
                self.recent_events = self.recent_events[:80]
        print(f"  {line}", flush=True)

    def ensure_button(self, page: int, row: int, col: int) -> Dict[str, Any]:
        with self.lock:
            page_map = self.pages.setdefault(page, {})
            if (row, col) not in page_map:
                page_map[(row, col)] = self._make_btn(f"{page}/{row}/{col}")
            return page_map[(row, col)]

    def register_session(self, session: SatelliteSession) -> None:
        with self.lock:
            self.sessions[session.device_id] = session
        self.record_event(
            f"SAT ADD-DEVICE {session.device_id} ('{session.product_name}', {session.keys_total} keys, {session.peer_ip})"
        )

    def unregister_session(self, device_id: str) -> None:
        with self.lock:
            removed = self.sessions.pop(device_id, None)
        if removed:
            self.record_event(f"SAT DISCONNECT {device_id}")

    def format_key_state_line(self, session: SatelliteSession, page: int, key_idx: int) -> str:
        row = key_idx // session.keys_per_row
        col = key_idx % session.keys_per_row
        with self.lock:
            btn = self.ensure_button(page, row, col)
            text = btn["text"]
            if btn["type"] == "PAGENUM":
                text = f"PG {page}"
            bgcolor = btn["bgcolor"]
            textcolor = btn["color"]
            pressed = 1 if btn["pressed"] else 0
            key_type = btn["type"]
            font_size = int(btn.get("font_size", 14))

        parts = [
            "KEY-STATE",
            f"DEVICEID={session.device_id}",
            f"KEY={key_idx}",
            f"LOCATION={page}/{row}/{col}",
            f"TYPE={key_type}",
            f"PRESSED={pressed}",
        ]
        if session.colors_mode != "false":
            parts.append(f"COLOR={format_color_for_session(bgcolor, session.colors_mode)}")
            parts.append(f"TEXTCOLOR={format_color_for_session(textcolor, session.colors_mode)}")
        if session.text_style:
            parts.append(f"FONT_SIZE={font_size}")
        if session.text_enabled:
            b64_text = base64.b64encode(text.encode("utf-8")).decode("ascii")
            parts.append(f"TEXT={b64_text}")
        if session.bitmaps > 0:
            bmp = BITMAP_CACHE.get_bitmap_b64(bgcolor, bool(pressed), key_type, size=72)
            parts.append(f"BITMAP={bmp}")
        return " ".join(parts)

    def push_full_page_to_session(self, session: SatelliteSession) -> None:
        for idx in range(session.keys_total):
            line = self.format_key_state_line(session, session.current_page, idx)
            if not session.send_line(line):
                break

    def broadcast_key_update(self, page: int, row: int, col: int) -> None:
        with self.lock:
            sessions = list(self.sessions.values())
        for session in sessions:
            if session.current_page != page:
                continue
            key_idx = row * session.keys_per_row + col
            if 0 <= key_idx < session.keys_total:
                line = self.format_key_state_line(session, page, key_idx)
                session.send_line(line)

    def broadcast_page_to_all(self, page: int) -> None:
        with self.lock:
            sessions = list(self.sessions.values())
        for session in sessions:
            if session.current_page == page:
                self.push_full_page_to_session(session)

    def apply_style(
        self,
        page: int,
        row: int,
        col: int,
        text: Optional[str] = None,
        color: Optional[str] = None,
        bgcolor: Optional[str] = None,
    ) -> None:
        with self.lock:
            btn = self.ensure_button(page, row, col)
            if text is not None:
                btn["text"] = text
            if color is not None and color.strip():
                btn["color"] = format_color_for_session(color, "hex")
            if bgcolor is not None and bgcolor.strip():
                btn["bgcolor"] = format_color_for_session(bgcolor, "hex")
        self.broadcast_key_update(page, row, col)

    def trigger_location(
        self,
        page: int,
        row: int,
        col: int,
        action: str,
        session: Optional[SatelliteSession] = None,
    ) -> None:
        loc = f"{page}/{row}/{col}"
        changed_coords: List[Tuple[int, int, int]] = [(page, row, col)]
        page_switched_session: Optional[SatelliteSession] = None

        with self.lock:
            btn = self.ensure_button(page, row, col)
            if action in ("press", "down", "up"):
                self.button_press_counts[loc] = self.button_press_counts.get(loc, 0) + (1 if action != "up" else 0)

            if action == "down":
                btn["pressed"] = True
            elif action == "up":
                btn["pressed"] = False
            elif action == "press":
                btn["pressed"] = True

            # 僅於按下時觸發模擬業務邏輯
            if action in ("press", "down"):
                act = btn.get("action", "")
                if act == "pageup" and session is not None:
                    session.current_page = 1 if session.current_page >= 3 else session.current_page + 1
                    page_switched_session = session
                elif act == "pagedown" and session is not None:
                    session.current_page = 3 if session.current_page <= 1 else session.current_page - 1
                    page_switched_session = session
                elif act.startswith("pgm:"):
                    target = int(act.split(":")[1])
                    self.module_vars[("gostream", "pgm")] = str(target)
                    for c in range(8):
                        cam_btn = self.ensure_button(1, 0, c)
                        cam_btn["bgcolor"] = "#dc2626" if (c + 1) == target else "#1e293b"
                        changed_coords.append((1, 0, c))
                elif act.startswith("pvw:"):
                    target = int(act.split(":")[1])
                    self.module_vars[("gostream", "pvw")] = str(target)
                    for c in range(4):
                        pvw_btn = self.ensure_button(1, 1, c)
                        pvw_btn["bgcolor"] = "#16a34a" if (c + 1) == target else "#1e293b"
                        changed_coords.append((1, 1, c))
                elif act == "cut":
                    pgm = self.module_vars.get(("gostream", "pgm"), "1")
                    pvw = self.module_vars.get(("gostream", "pvw"), "2")
                    self.module_vars[("gostream", "pgm")] = pvw
                    self.module_vars[("gostream", "pvw")] = pgm
                    for c in range(8):
                        cam_btn = self.ensure_button(1, 0, c)
                        cam_btn["bgcolor"] = "#dc2626" if str(c + 1) == pvw else "#1e293b"
                        changed_coords.append((1, 0, c))
                elif act == "toggle_rec":
                    is_on = self.module_vars.get(("gostream", "rec"), "OFF") == "ON"
                    self.module_vars[("gostream", "rec")] = "OFF" if is_on else "ON"
                    btn["bgcolor"] = "#334155" if is_on else "#dc2626"
                    btn["text"] = "REC" if is_on else "REC ON"
                elif act == "toggle_live":
                    is_on = self.module_vars.get(("gostream", "live"), "OFF") == "ON"
                    self.module_vars[("gostream", "live")] = "OFF" if is_on else "ON"
                    btn["bgcolor"] = "#334155" if is_on else "#ef4444"
                    btn["text"] = "LIVE" if is_on else "ON AIR"
                elif act == "cue_next":
                    cues = ["intro", "main", "qa", "end"]
                    cur = self.custom_vars.get("cue", "intro")
                    nxt = cues[(cues.index(cur) + 1) % len(cues)] if cur in cues else cues[0]
                    self.custom_vars["cue"] = nxt
                elif act.startswith("cue_set:"):
                    self.custom_vars["cue"] = act.split(":", 1)[1]
                elif act == "toggle":
                    is_lit = btn["bgcolor"] in ("#dc2626", "#16a34a", "#f59e0b")
                    btn["bgcolor"] = "#1e293b" if is_lit else "#f59e0b"

            if action in ("rotate-left", "rotate-right"):
                delta = -1 if action == "rotate-left" else 1
                btn["step"] = int(btn.get("step", 0)) + delta
                if btn.get("action") == "rotary_gain":
                    btn["text"] = f"GAIN\n{btn['step']:+d} dB"
                    self.custom_vars["mic_gain"] = f"{btn['step']:+d} dB"
            elif action == "step":
                btn["step"] = int(btn.get("step", 0)) + 1

        if page_switched_session is not None:
            self.push_full_page_to_session(page_switched_session)
            self.record_event(f"SAT PAGE -> {page_switched_session.device_id} now on Page {page_switched_session.current_page}")
        else:
            for cp, cr, cc in set(changed_coords):
                self.broadcast_key_update(cp, cr, cc)

        if action == "press":
            def release_later() -> None:
                time.sleep(0.14)
                with self.lock:
                    self.ensure_button(page, row, col)["pressed"] = False
                self.broadcast_key_update(page, row, col)

            threading.Thread(target=release_later, daemon=True).start()

    def snapshot(self) -> Dict[str, Any]:
        with self.lock:
            pages_out: Dict[str, List[Dict[str, Any]]] = {}
            for p_num in sorted(self.pages.keys()):
                rows_list: List[Dict[str, Any]] = []
                for r in range(4):
                    for c in range(8):
                        b = self.ensure_button(p_num, r, c)
                        rows_list.append({
                            "row": r,
                            "col": c,
                            "text": b["text"],
                            "bgcolor": b["bgcolor"],
                            "color": b["color"],
                            "type": b["type"],
                            "pressed": b["pressed"],
                        })
                pages_out[str(p_num)] = rows_list

            surfaces = [
                {
                    "device_id": s.device_id,
                    "product_name": s.product_name,
                    "peer_ip": s.peer_ip,
                    "grid": f"{s.keys_total // max(1, s.keys_per_row)}x{s.keys_per_row}",
                    "page": s.current_page,
                    "connected_at": s.connected_at,
                }
                for s in self.sessions.values()
            ]
            return {
                "uptime": int(time.time() - self.start_time),
                "press_total": sum(self.button_press_counts.values()),
                "custom_vars": dict(self.custom_vars),
                "module_vars": {f"{k[0]}:{k[1]}": v for k, v in self.module_vars.items()},
                "page_names": {str(k): v for k, v in self.page_names.items()},
                "pages": pages_out,
                "surfaces": surfaces,
                "events": list(self.recent_events[:25]),
            }


STATE = MockCompanionState()


def parse_kv_args(tokens: List[str]) -> Dict[str, str]:
    result: Dict[str, str] = {}
    for tok in tokens:
        if "=" in tok:
            k, v = tok.split("=", 1)
            result[k.upper()] = v
    return result


def handle_satellite_client(conn: socket.socket, addr: Tuple[str, int]) -> None:
    peer_ip = addr[0]
    registered_ids: List[str] = []
    STATE.record_event(f"SAT TCP CONNECTED from {peer_ip}:{addr[1]}")
    try:
        conn.sendall(b"BEGIN CompanionVersion=4.3.0-mock ApiVersion=1.8.0\n")
        buf = b""
        while True:
            chunk = conn.recv(4096)
            if not chunk:
                break
            buf += chunk
            while b"\n" in buf:
                raw_line, buf = buf.split(b"\n", 1)
                line = raw_line.decode("utf-8", errors="replace").strip()
                if not line:
                    continue
                try:
                    tokens = shlex.split(line)
                except ValueError:
                    tokens = line.split()
                if not tokens:
                    continue
                cmd = tokens[0].upper()
                args = parse_kv_args(tokens[1:])

                if cmd == "PING":
                    conn.sendall(b"PONG\n")
                    for dev_id in registered_ids:
                        with STATE.lock:
                            sess = STATE.sessions.get(dev_id)
                            if sess:
                                sess.last_ping = time.time()
                elif cmd == "QUIT":
                    return
                elif cmd == "ADD-DEVICE":
                    dev_id = args.get("DEVICEID", f"sat-{addr[1]}")
                    product = args.get("PRODUCT_NAME", "Satellite Surface")
                    keys_total = int(args.get("KEYS_TOTAL", "32") or "32")
                    keys_per_row = int(args.get("KEYS_PER_ROW", "8") or "8")
                    bmp_raw = args.get("BITMAPS", "72").lower()
                    if bmp_raw in ("false", "0", "no"):
                        bitmaps = 0
                    elif bmp_raw in ("true", "yes"):
                        bitmaps = 72
                    else:
                        bitmaps = int(bmp_raw) if bmp_raw.isdigit() else 72
                    colors_raw = args.get("COLORS", "hex").lower()
                    colors_mode = "rgb" if colors_raw == "rgb" else ("false" if colors_raw == "false" else "hex")
                    text_enabled = args.get("TEXT", "true").lower() != "false"
                    text_style = args.get("TEXT_STYLE", "true").lower() != "false"

                    session = SatelliteSession(
                        conn=conn,
                        peer_ip=peer_ip,
                        device_id=dev_id,
                        product_name=product,
                        keys_total=keys_total,
                        keys_per_row=keys_per_row,
                        bitmaps=bitmaps,
                        colors_mode=colors_mode,
                        text_enabled=text_enabled,
                        text_style=text_style,
                    )
                    STATE.register_session(session)
                    if dev_id not in registered_ids:
                        registered_ids.append(dev_id)
                    session.send_line(f"ADD-DEVICE OK DEVICEID={dev_id}")
                    STATE.push_full_page_to_session(session)

                elif cmd == "REMOVE-DEVICE":
                    dev_id = args.get("DEVICEID", "")
                    if dev_id:
                        STATE.unregister_session(dev_id)
                        if dev_id in registered_ids:
                            registered_ids.remove(dev_id)
                        conn.sendall(f"REMOVE-DEVICE OK DEVICEID={dev_id}\n".encode("utf-8"))

                elif cmd == "KEY-PRESS":
                    dev_id = args.get("DEVICEID", registered_ids[0] if registered_ids else "")
                    key_raw = args.get("KEY", "0")
                    pressed_raw = args.get("PRESSED", "true").lower()
                    pressed = pressed_raw in ("1", "true", "yes")
                    with STATE.lock:
                        session = STATE.sessions.get(dev_id)
                    if session and key_raw.isdigit():
                        k_idx = int(key_raw)
                        row = k_idx // session.keys_per_row
                        col = k_idx % session.keys_per_row
                        action = "down" if pressed else "up"
                        STATE.record_event(f"SAT KEY-PRESS {dev_id} key={k_idx} ({session.current_page}/{row}/{col}) {action}")
                        STATE.trigger_location(session.current_page, row, col, action, session=session)

                elif cmd == "KEY-ROTATE":
                    dev_id = args.get("DEVICEID", registered_ids[0] if registered_ids else "")
                    key_raw = args.get("KEY", "0")
                    direction = int(args.get("DIRECTION", "1") or "1")
                    with STATE.lock:
                        session = STATE.sessions.get(dev_id)
                    if session and key_raw.isdigit():
                        k_idx = int(key_raw)
                        row = k_idx // session.keys_per_row
                        col = k_idx % session.keys_per_row
                        action = "rotate-right" if direction >= 0 else "rotate-left"
                        STATE.record_event(f"SAT KEY-ROTATE {dev_id} key={k_idx} dir={direction}")
                        STATE.trigger_location(session.current_page, row, col, action, session=session)
    except OSError:
        pass
    finally:
        for dev_id in registered_ids:
            STATE.unregister_session(dev_id)
        try:
            conn.close()
        except OSError:
            pass


def start_satellite_server(host: str, port: int) -> socket.socket:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((host, port))
    srv.listen(16)

    def accept_loop() -> None:
        while True:
            try:
                client, addr = srv.accept()
            except OSError:
                break
            t = threading.Thread(target=handle_satellite_client, args=(client, addr), daemon=True)
            t.start()

    threading.Thread(target=accept_loop, daemon=True).start()
    return srv


def render_admin_html(host_display: str, http_port: int, sat_port: int) -> str:
    return f"""<!DOCTYPE html>
<html lang="zh-Hant">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Bitfocus Companion — Mock Admin GUI</title>
  <style>
    * {{ box-sizing:border-box; }}
    body {{ margin:0; padding:18px; background:#0f1218; color:#f3f4f6; font-family:-apple-system,BlinkMacSystemFont,sans-serif; }}
    .bar {{ display:flex; justify-content:space-between; align-items:center; border-bottom:1px solid #262e3d; padding-bottom:12px; margin-bottom:16px; flex-wrap:wrap; gap:10px; }}
    .badge {{ background:#16a34a; color:#fff; padding:4px 10px; border-radius:999px; font-size:12px; font-weight:700; }}
    .badge-blue {{ background:#2563eb; color:#fff; padding:4px 10px; border-radius:999px; font-size:12px; font-weight:700; }}
    .grid-layout {{ display:grid; grid-template-columns:1.5fr 1fr; gap:14px; }}
    @media (max-width: 960px) {{ .grid-layout {{ grid-template-columns:1fr; }} }}
    .card {{ background:#171c25; border:1px solid #262e3d; border-radius:10px; padding:14px; margin-bottom:14px; }}
    h2 {{ margin:0 0 10px; font-size:15px; color:#93c5fd; display:flex; justify-content:space-between; align-items:center; }}
    .keys {{ display:grid; grid-template-columns:repeat(8,1fr); gap:6px; }}
    .key {{ border:1px solid #334155; border-radius:8px; padding:8px 4px; min-height:56px; display:flex; flex-direction:column; justify-content:center; align-items:center; cursor:pointer; font-size:11px; font-weight:700; text-align:center; white-space:pre-line; }}
    .key.pressed {{ outline:2px solid #fff; transform:scale(0.96); }}
    .coord {{ font-size:9px; opacity:0.7; font-family:ui-monospace,monospace; margin-bottom:2px; }}
    table {{ width:100%; border-collapse:collapse; font-size:12px; }}
    td, th {{ padding:6px 8px; border-bottom:1px solid #242b38; text-align:left; }}
    ul {{ margin:0; padding-left:16px; font-family:ui-monospace,monospace; font-size:11px; line-height:1.6; color:#cbd5e1; max-height:240px; overflow:auto; }}
    a.btn, button.btn {{ background:#2563eb; color:#fff; border:none; text-decoration:none; padding:7px 12px; border-radius:8px; font-size:12px; font-weight:600; cursor:pointer; }}
    input, select {{ background:#0f1218; color:#fff; border:1px solid #334155; border-radius:6px; padding:5px 8px; font-size:12px; }}
  </style>
</head>
<body>
  <div class="bar">
    <div>
      <strong>Bitfocus Companion (Mock Server)</strong>
      <div style="font-size:12px;color:#94a3b8;margin-top:4px;">HTTP {host_display}:{http_port} · Satellite TCP :{sat_port} · <span id="press-total">0</span> 次觸發</div>
    </div>
    <div style="display:flex;gap:8px;align-items:center;">
      <a class="btn" href="/tablet">開啟 Web Buttons</a>
      <span class="badge-blue" id="sat-count">0 Surfaces</span>
      <span class="badge">MOCK ONLINE</span>
    </div>
  </div>

  <div class="grid-layout">
    <div>
      <div class="card">
        <h2>
          <span>Buttons Matrix</span>
          <span style="display:flex;gap:6px;align-items:center;">
            <select id="page-select" onchange="selectedPage = Number(this.value); refreshState();">
              <option value="1">Page 1: GoStream Switcher</option>
              <option value="2">Page 2: Audio &amp; Macros</option>
              <option value="3">Page 3: Encoders &amp; Cues</option>
            </select>
          </span>
        </h2>
        <div id="keys-grid" class="keys"></div>
      </div>

      <div class="card">
        <h2>Connected Satellite Surfaces (TCP :{sat_port})</h2>
        <table>
          <thead><tr><th>Device ID</th><th>Product</th><th>Peer IP</th><th>Grid</th><th>Page</th></tr></thead>
          <tbody id="surfaces-body"></tbody>
        </table>
      </div>
    </div>

    <div>
      <div class="card">
        <h2>Edit Button Style &amp; Broadcast</h2>
        <div style="display:grid;grid-template-columns:1fr 1fr;gap:8px;margin-bottom:8px;">
          <input id="edit-loc" value="1/0/0" placeholder="page/row/col">
          <input id="edit-text" value="CAM 1 LIVE" placeholder="Button Text">
          <input id="edit-bg" value="#dc2626" placeholder="BG Hex (#rrggbb)">
          <input id="edit-fg" value="#ffffff" placeholder="Text Hex (#ffffff)">
        </div>
        <button class="btn" onclick="pushStyle()">套用並推播 KEY-STATE</button>
      </div>

      <div class="card">
        <h2>Variables</h2>
        <table><tbody id="vars-body"></tbody></table>
      </div>

      <div class="card">
        <h2>Recent API &amp; Satellite Activity</h2>
        <ul id="events-list"></ul>
      </div>
    </div>
  </div>

  <script>
    let selectedPage = 1;
    function esc(s) {{
      return String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
    }}
    async function pressKey(p, r, c) {{
      await fetch(`/api/location/${{p}}/${{r}}/${{c}}/press`, {{ method: 'POST' }});
      await refreshState();
    }}
    async function pushStyle() {{
      const [p, r, c] = document.getElementById('edit-loc').value.split('/');
      const text = document.getElementById('edit-text').value;
      const bgcolor = document.getElementById('edit-bg').value;
      const color = document.getElementById('edit-fg').value;
      await fetch(`/api/location/${{p}}/${{r}}/${{c}}/style`, {{
        method: 'POST',
        headers: {{ 'Content-Type': 'application/json' }},
        body: JSON.stringify({{ text, bgcolor, color }})
      }});
      await refreshState();
    }}
    async function refreshState() {{
      const res = await fetch('/mock/state');
      const data = await res.json();
      document.getElementById('press-total').textContent = data.press_total;
      document.getElementById('sat-count').textContent = `${{data.surfaces.length}} Surfaces`;

      const pageKeys = data.pages[String(selectedPage)] || [];
      document.getElementById('keys-grid').innerHTML = pageKeys.map(k =>
        `<button class="key ${{k.pressed ? 'pressed' : ''}}" style="background:${{esc(k.bgcolor)}};color:${{esc(k.color)}}" onclick="pressKey(${{selectedPage}},${{k.row}},${{k.col}})">` +
        `<span class="coord">${{selectedPage}}/${{k.row}}/${{k.col}}</span>` +
        `<span>${{esc(k.text)}}</span></button>`
      ).join('');

      document.getElementById('surfaces-body').innerHTML = data.surfaces.length
        ? data.surfaces.map(s => `<tr><td><code>${{s.device_id}}</code></td><td>${{s.product_name}}</td><td>${{s.peer_ip}}</td><td>${{s.grid}}</td><td>${{s.page}}</td></tr>`).join('')
        : '<tr><td colspan="5" style="color:#64748b;">尚無 Satellite 裝置連線（請將 App 連至 Port {sat_port}）</td></tr>';

      const varRows = Object.entries(data.custom_vars).map(([k, v]) => `<tr><td><code>$(custom:${{k}})</code></td><td>${{v}}</td></tr>`)
        .concat(Object.entries(data.module_vars).map(([k, v]) => `<tr><td><code>$(${{k}})</code></td><td>${{v}}</td></tr>`));
      document.getElementById('vars-body').innerHTML = varRows.join('');
      document.getElementById('events-list').innerHTML = data.events.map(e => `<li>${{e}}</li>`).join('') || '<li>尚無操作紀錄</li>';
    }}
    refreshState();
    setInterval(refreshState, 1200);
  </script>
</body>
</html>"""


def render_tablet_html() -> str:
    return """<!DOCTYPE html>
<html lang="zh-Hant">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
  <title>Bitfocus Companion — Mock Web Buttons</title>
  <style>
    * { box-sizing:border-box; }
    body { margin:0; padding:12px; background:#0b0d11; color:#fff; font-family:-apple-system,BlinkMacSystemFont,sans-serif; }
    .top { display:flex; justify-content:space-between; align-items:center; margin-bottom:10px; gap:8px; }
    .grid { display:grid; grid-template-columns:repeat(8, 1fr); gap:10px; height:calc(100vh - 66px); }
    .key { border:1px solid #333c4d; border-radius:10px; display:flex; flex-direction:column; justify-content:center; align-items:center; gap:6px; cursor:pointer; transition:transform .08s; white-space:pre-line; }
    .key:active, .key.pressed { outline:2px solid #fff; transform:scale(0.96); }
    .coord { font-family:ui-monospace,monospace; font-size:11px; opacity:0.75; }
    .lbl { font-size:14px; font-weight:700; text-align:center; }
    #toast { font-family:ui-monospace,monospace; font-size:12px; color:#4ade80; }
    .pg-btn { background:#1e293b; color:#fff; border:1px solid #334155; border-radius:6px; padding:6px 12px; font-weight:600; cursor:pointer; }
    .pg-btn.active { background:#2563eb; border-color:#60a5fa; }
  </style>
</head>
<body>
  <div class="top">
    <div id="toast">Bitfocus Companion Mock Web Buttons (/tablet)</div>
    <div style="display:flex;gap:6px;align-items:center;">
      <select id="grid-sel" class="pg-btn" onchange="applyGrid(this.value)">
        <option value="4x8">4x8 (STREAM DECK XL)</option>
        <option value="3x5">3x5 (STREAM DECK)</option>
      </select>
      <button class="pg-btn active" onclick="setPage(1,this)">Page 1</button>
      <button class="pg-btn" onclick="setPage(2,this)">Page 2</button>
      <button class="pg-btn" onclick="setPage(3,this)">Page 3</button>
    </div>
  </div>
  <div id="grid" class="grid"></div>
  <script>
    let page = 1;
    let maxRows = 4;
    let maxCols = 8;
    const params = new URLSearchParams(window.location.search);
    if (params.get('rows') && params.get('cols')) {
      maxRows = Math.max(1, Math.min(8, Number(params.get('rows')) || 4));
      maxCols = Math.max(1, Math.min(12, Number(params.get('cols')) || 8));
      const val = `${maxRows}x${maxCols}`;
      const sel = document.getElementById('grid-sel');
      if ([...sel.options].some(o => o.value === val)) sel.value = val;
    }
    function applyGrid(val) {
      const [r, c] = val.split('x').map(Number);
      maxRows = r || 4;
      maxCols = c || 8;
      syncGrid();
    }
    function setPage(p, el) {
      page = p;
      document.querySelectorAll('button.pg-btn').forEach(b => b.classList.remove('active'));
      el.classList.add('active');
      syncGrid();
    }
    async function pressKey(r, c) {
      const res = await fetch(`/api/location/${page}/${r}/${c}/press`, { method: 'POST' });
      document.getElementById('toast').textContent = `POST /api/location/${page}/${r}/${c}/press -> HTTP ${res.status}`;
      await syncGrid();
    }
    async function syncGrid() {
      const res = await fetch('/mock/state');
      const data = await res.json();
      const gridEl = document.getElementById('grid');
      gridEl.style.gridTemplateColumns = `repeat(${maxCols}, 1fr)`;
      const keys = (data.pages[String(page)] || []).filter(k => k.row < maxRows && k.col < maxCols);
      gridEl.innerHTML = keys.map(k =>
        `<button class="key ${k.pressed ? 'pressed' : ''}" style="background:${k.bgcolor};color:${k.color}" onclick="pressKey(${k.row},${k.col})">` +
        `<span class="coord">${page}/${k.row}/${k.col}</span><span class="lbl">${k.text}</span></button>`
      ).join('');
    }
    syncGrid();
    setInterval(syncGrid, 1000);
  </script>
</body>
</html>"""


class CompanionHTTPHandler(BaseHTTPRequestHandler):
    sat_port: int = DEFAULT_SATELLITE_PORT

    def log_message(self, format: str, *args) -> None:
        return

    def _send(self, code: int, body: str, content_type: str = "text/plain; charset=utf-8") -> None:
        raw = body.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path
        query = parse_qs(parsed.query)

        if path in ("/", "/index.html"):
            host_display = self.headers.get("Host", f"localhost:{DEFAULT_HTTP_PORT}").split(":")[0]
            port = self.server.server_port
            self._send(200, render_admin_html(host_display, port, self.sat_port), "text/html; charset=utf-8")
            return

        if path in ("/tablet", "/tablet/", "/buttons", "/emulator"):
            self._send(200, render_tablet_html(), "text/html; charset=utf-8")
            return

        if path == "/mock/state":
            self._send(200, json.dumps(STATE.snapshot(), ensure_ascii=False), "application/json; charset=utf-8")
            return

        parts = [unquote(p) for p in path.strip("/").split("/") if p]
        if len(parts) == 4 and parts[0] == "api" and parts[1] == "custom-variable" and parts[3] == "value":
            var_name = parts[2]
            with STATE.lock:
                val = STATE.custom_vars.get(var_name, "")
            STATE.record_event(f"GET custom-variable '{var_name}' -> '{val}'")
            self._send(200, val)
            return

        if len(parts) == 5 and parts[0] == "api" and parts[1] == "variable" and parts[4] == "value":
            conn_label, var_name = parts[2], parts[3]
            with STATE.lock:
                if conn_label == "custom":
                    val = STATE.custom_vars.get(var_name, "")
                else:
                    val = STATE.module_vars.get((conn_label, var_name), "")
            STATE.record_event(f"GET variable '{conn_label}:{var_name}' -> '{val}'")
            self._send(200, val)
            return

        # 支援 GET /api/location/<p>/<r>/<c>/style?text=...&color=...&bgcolor=...
        if len(parts) == 6 and parts[0] == "api" and parts[1] == "location" and parts[5] == "style":
            try:
                page, row, col = int(parts[2]), int(parts[3]), int(parts[4])
            except ValueError:
                self._send(400, "Invalid location coordinates")
                return
            text = query.get("text", [None])[0]
            color = query.get("color", [None])[0]
            bgcolor = query.get("bgcolor", [None])[0]
            if text is not None or color is not None or bgcolor is not None:
                STATE.apply_style(page, row, col, text=text, color=color, bgcolor=bgcolor)
                STATE.record_event(f"GET style {page}/{row}/{col} text={text} bg={bgcolor} fg={color}")
                self._send(200, "OK")
                return
            with STATE.lock:
                btn = STATE.ensure_button(page, row, col)
            self._send(200, json.dumps(btn, ensure_ascii=False), "application/json; charset=utf-8")
            return

        self._send(404, f"Not Found: {path}")

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        path = parsed.path
        query = parse_qs(parsed.query)
        content_len = int(self.headers.get("Content-Length", "0") or "0")
        body_raw = self.rfile.read(content_len).decode("utf-8", errors="replace").strip() if content_len > 0 else ""

        parts = [unquote(p) for p in path.strip("/").split("/") if p]

        if len(parts) == 6 and parts[0] == "api" and parts[1] == "location":
            try:
                page, row, col = int(parts[2]), int(parts[3]), int(parts[4])
            except ValueError:
                self._send(400, "Invalid location coordinates")
                return
            action = parts[5]
            if action == "style":
                payload: Dict[str, Any] = {}
                if body_raw.startswith("{"):
                    try:
                        payload = json.loads(body_raw)
                    except json.JSONDecodeError:
                        payload = {}
                text = payload.get("text", query.get("text", [None])[0])
                color = payload.get("color", query.get("color", [None])[0])
                bgcolor = payload.get("bgcolor", query.get("bgcolor", [None])[0])
                STATE.apply_style(page, row, col, text=text, color=color, bgcolor=bgcolor)
                STATE.record_event(f"POST style {page}/{row}/{col} text={text} bg={bgcolor} fg={color}")
                self._send(200, "OK")
                return

            STATE.trigger_location(page, row, col, action)
            STATE.record_event(f"POST location {page}/{row}/{col} [{action}]" + (f" body={body_raw}" if body_raw else ""))
            self._send(200, "OK")
            return

        if len(parts) == 4 and parts[0] == "api" and parts[1] == "custom-variable" and parts[3] == "value":
            var_name = parts[2]
            new_val = query.get("value", [body_raw])[0]
            with STATE.lock:
                STATE.custom_vars[var_name] = new_val
            STATE.record_event(f"POST custom-variable '{var_name}' = '{new_val}'")
            self._send(200, "OK")
            return

        if parts == ["api", "surfaces", "rescan"]:
            STATE.record_event("POST surfaces/rescan -> Rescanned mock USB surfaces")
            self._send(200, "OK")
            return

        self._send(404, f"Not Found: {path}")


def get_lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        if ip and not ip.startswith("127."):
            return ip
    except Exception:
        pass
    try:
        ip = socket.gethostbyname(socket.gethostname())
        if ip and not ip.startswith("127."):
            return ip
    except Exception:
        pass
    return "localhost"


def console_loop(http_server: ThreadingHTTPServer) -> None:
    print(
        "\n可用互動指令：\n"
        "  vars                                列出目前所有變數\n"
        "  set <name> <value>                  設定自訂變數（例如 set cue scene2）\n"
        "  surfaces                            顯示已連線 Satellite 裝置\n"
        "  press <p> <r> <c>                   模擬觸發按鍵並推播 Satellite\n"
        "  style <p> <r> <c> <text> [bgcolor]  修改按鍵圖文並推播（例如 style 1 0 0 LIVE #dc2626）\n"
        "  page <n>                            將所有 Satellite 裝置切換至指定頁\n"
        "  log                                 顯示最近 15 筆紀錄\n"
        "  quit                                結束模擬伺服器\n"
    )
    while True:
        try:
            line = input("companion> ").strip()
        except (EOFError, KeyboardInterrupt):
            break
        if not line:
            continue
        parts = line.split()
        cmd = parts[0].lower()
        if cmd in ("quit", "exit", "q"):
            break
        elif cmd == "vars":
            with STATE.lock:
                print(json.dumps({"custom": STATE.custom_vars, "module": {f"{k[0]}:{k[1]}": v for k, v in STATE.module_vars.items()}}, indent=2, ensure_ascii=False))
        elif cmd == "set" and len(parts) >= 3:
            val = " ".join(parts[2:])
            with STATE.lock:
                STATE.custom_vars[parts[1]] = val
            print(f"已更新 $(custom:{parts[1]}) = {val}")
        elif cmd == "surfaces":
            snap = STATE.snapshot()
            print(json.dumps(snap["surfaces"], indent=2, ensure_ascii=False))
        elif cmd == "press" and len(parts) == 4:
            p, r, c = int(parts[1]), int(parts[2]), int(parts[3])
            STATE.trigger_location(p, r, c, "press")
            print(f"已觸發 {p}/{r}/{c}")
        elif cmd == "style" and len(parts) >= 5:
            p, r, c = int(parts[1]), int(parts[2]), int(parts[3])
            bg = parts[5] if len(parts) >= 6 and parts[5].startswith("#") else None
            txt = parts[4] if bg else " ".join(parts[4:])
            STATE.apply_style(p, r, c, text=txt, bgcolor=bg)
            print(f"已更新樣式 {p}/{r}/{c} -> text='{txt}' bg={bg or '(unchanged)'}")
        elif cmd == "page" and len(parts) == 2:
            target_p = max(1, int(parts[1]))
            with STATE.lock:
                sessions = list(STATE.sessions.values())
                for s in sessions:
                    s.current_page = target_p
            for s in sessions:
                STATE.push_full_page_to_session(s)
            print(f"已將 {len(sessions)} 台 Satellite 裝置切換至 Page {target_p}")
        elif cmd == "log":
            with STATE.lock:
                for entry in STATE.recent_events[:15]:
                    print(" ", entry)
        else:
            print("未知指令，請輸入 vars / set / surfaces / press / style / page / log / quit")
    http_server.shutdown()


def main() -> None:
    parser = argparse.ArgumentParser(description="Mock Bitfocus Companion (HTTP + Satellite TCP)")
    parser.add_argument("legacy_port", nargs="?", type=int, help="Optional HTTP port positional arg")
    parser.add_argument("--host", default=DEFAULT_HOST)
    parser.add_argument("--http-port", type=int, default=None)
    parser.add_argument("--sat-port", type=int, default=DEFAULT_SATELLITE_PORT)
    parser.add_argument("--no-console", action="store_true")
    args = parser.parse_args()

    http_port = args.http_port or args.legacy_port or DEFAULT_HTTP_PORT
    sat_port = args.sat_port

    CompanionHTTPHandler.sat_port = sat_port
    http_server = ThreadingHTTPServer((args.host, http_port), CompanionHTTPHandler)
    sat_server = start_satellite_server(args.host, sat_port)

    lan_ip = get_lan_ip()
    print("=" * 64)
    print("  Mock Bitfocus Companion 雙協定伺服器已啟動")
    print(f"  HTTP Admin GUI : http://{lan_ip}:{http_port}/")
    print(f"  Web Buttons    : http://{lan_ip}:{http_port}/tablet")
    print(f"  Satellite TCP  : {lan_ip}:{sat_port}  (localhost:{sat_port})")
    print("=" * 64)

    http_thread = threading.Thread(target=http_server.serve_forever, daemon=True)
    http_thread.start()
    try:
        if args.no_console:
            while True:
                time.sleep(1)
        else:
            console_loop(http_server)
    except KeyboardInterrupt:
        pass
    finally:
        sat_server.close()
        http_server.server_close()
        print("已停止 Mock Companion 伺服器。")


if __name__ == "__main__":
    main()
