#!/usr/bin/env python3
"""
Mock OSEE GoStream Duet 8 ISO — 虛擬導播機 TCP 伺服器 (Port 19010)
依據 bitfocus/companion-module-osee-gostream-series (v2.0.0) 協定實作：
- Wire format: [0xEB, 0xA6, 0x00, U16LE(len(json) + 2), UTF-8 JSON, U16LE(CRC-16 Modbus)]
- 支援 Mac 模擬器 (127.0.0.1:19010) 與同區網 iPad (<Mac IP>:19010) 同時連線
- 支援終端機互動指令模擬「按下實體導播機按鍵」，即時推播 pus 封包給 App
"""

import asyncio
import json
import socket
import struct
import sys
from typing import Any, Dict, List, Optional, Set, Tuple

HEAD1 = 0xEB
HEAD2 = 0xA6
PRO_TYPE = 0x00
DEFAULT_HOST = "0.0.0.0"
DEFAULT_PORT = 19010


def crc16_modbus(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            if crc & 1:
                crc = (crc >> 1) ^ 0xA001
            else:
                crc >>= 1
    return crc & 0xFFFF


def pack_command(cmd_id: str, req_type: str, value: Optional[List[Any]] = None) -> bytes:
    payload: Dict[str, Any] = {"id": cmd_id, "type": req_type}
    if value is not None:
        payload["value"] = value
    json_bytes = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    length_field = len(json_bytes) + 2  # JSON + 2-byte CRC
    header = struct.pack("<BBBH", HEAD1, HEAD2, PRO_TYPE, length_field)
    body = header + json_bytes
    crc = crc16_modbus(body)
    return body + struct.pack("<H", crc)


class PacketBuffer:
    """處理 TCP 黏包與拆包重組"""

    def __init__(self) -> None:
        self.buf = bytearray()

    def feed(self, chunk: bytes) -> List[Tuple[Optional[Dict[str, Any]], Optional[str]]]:
        self.buf.extend(chunk)
        results: List[Tuple[Optional[Dict[str, Any]], Optional[str]]] = []

        while len(self.buf) >= 7:
            # 尋找 0xEB 0xA6 標頭
            if self.buf[0] != HEAD1 or self.buf[1] != HEAD2:
                idx = self.buf.find(bytes([HEAD1, HEAD2]), 1)
                if idx == -1:
                    self.buf.clear()
                    break
                del self.buf[:idx]
                if len(self.buf) < 7:
                    break

            proto = self.buf[2]
            length_field = struct.unpack_from("<H", self.buf, 3)[0]
            total_len = 5 + length_field
            if length_field < 2:
                del self.buf[:2]
                results.append((None, "Invalid packet length < 2"))
                continue

            if len(self.buf) < total_len:
                # 封包尚未收齊，等待下一個 TCP chunk
                break

            raw_packet = bytes(self.buf[:total_len])
            del self.buf[:total_len]

            expected_crc = crc16_modbus(raw_packet[:-2])
            actual_crc = struct.unpack_from("<H", raw_packet, total_len - 2)[0]
            if expected_crc != actual_crc:
                results.append(
                    (None, f"CRC mismatch (expected 0x{expected_crc:04X}, got 0x{actual_crc:04X})")
                )
                continue

            if proto != PRO_TYPE:
                results.append((None, f"Unsupported protoid: {proto}"))
                continue

            try:
                cmd = json.loads(raw_packet[5:-2].decode("utf-8"))
                results.append((cmd, None))
            except Exception as exc:
                results.append((None, f"JSON decode error: {exc}"))

        return results


class MockDuet8ISO:
    def __init__(self) -> None:
        self.clients: Set[asyncio.StreamWriter] = set()
        self.state: Dict[str, Any] = {
            "deviceType": [0x10],  # Model.Duet_8ISO
            "version": ["2.1.0-mock"],
            "deviceName": ["Mock Duet 8 ISO"],
            "keyCount": [2],
            "dskCount": [2],
            "playCount": [2],
            "pgmIndex": [1],
            "pvwIndex": [2],
            "tBar": [0],
            "transitionStyle": ["MIX"],
            "transitionMixRate": [10],
            "transitionDipRate": [10],
            "transitionWipeRate": [10],
            "ftbStatus": [0],  # 0=off, 1=in transition, 2=on (flashing)
            "recordStatus": [0],  # 0=stopped, 1=recording
            "live": [0],  # 0=off, 1=on
            "multiViewLayout": [0],
            "outFormat": ["1080p60"],
        }
        # 依 index/source 儲存的複合狀態
        self.usk_on_air: Dict[int, int] = {0: 0, 1: 0}
        self.usk_enable: Dict[int, int] = {0: 0, 1: 0}
        self.usk_type: Dict[int, str] = {0: "Luma", 1: "Chroma"}
        self.dsk_on_air: Dict[int, int] = {0: 0, 1: 0}
        self.dsk_enable: Dict[int, int] = {0: 0, 1: 0}
        self.audio_enable: Dict[int, int] = {i: 1 for i in range(1, 9)}
        self.audio_fader: Dict[int, float] = {i: 0.0 for i in range(1, 9)}
        self.out_source: Dict[int, int] = {20001: 10010, 21001: 10010, 21002: 9001}

    async def broadcast_push(self, cmd_id: str, value: List[Any]) -> None:
        pkt = pack_command(cmd_id, "pus", value)
        print(f"  [PUSH -> {len(self.clients)} client(s)] id={cmd_id} value={value}")
        dead: List[asyncio.StreamWriter] = []
        for writer in list(self.clients):
            try:
                writer.write(pkt)
                await writer.drain()
            except Exception:
                dead.append(writer)
        for w in dead:
            self.clients.discard(w)

    async def send_reply(self, writer: asyncio.StreamWriter, cmd_id: str, req_type: str, value: List[Any]) -> None:
        pkt = pack_command(cmd_id, req_type, value)
        writer.write(pkt)
        await writer.drain()

    async def perform_cut(self) -> None:
        pgm = self.state["pgmIndex"][0]
        pvw = self.state["pvwIndex"][0]
        self.state["pgmIndex"] = [pvw]
        self.state["pvwIndex"] = [pgm]
        await self.broadcast_push("pgmIndex", self.state["pgmIndex"])
        await self.broadcast_push("pvwIndex", self.state["pvwIndex"])

    async def perform_auto(self) -> None:
        for step in (25, 50, 75, 100):
            self.state["tBar"] = [step]
            await self.broadcast_push("tBar", [step])
            await asyncio.sleep(0.1)
        await self.perform_cut()
        self.state["tBar"] = [0]
        await self.broadcast_push("tBar", [0])

    async def perform_ftb_toggle(self) -> None:
        cur = self.state["ftbStatus"][0]
        target = 0 if cur == 2 else 2
        self.state["ftbStatus"] = [1]
        await self.broadcast_push("ftbStatus", [1])
        await asyncio.sleep(0.25)
        self.state["ftbStatus"] = [target]
        await self.broadcast_push("ftbStatus", [target])

    async def handle_command(self, writer: asyncio.StreamWriter, cmd: Dict[str, Any]) -> None:
        cmd_id = str(cmd.get("id", ""))
        req_type = str(cmd.get("type", ""))
        value = cmd.get("value")
        print(f"[RECV] type={req_type} id={cmd_id} value={value}")

        if req_type == "get":
            if cmd_id in self.state:
                await self.send_reply(writer, cmd_id, "get", self.state[cmd_id])
            elif cmd_id == "dskOnAir" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                await self.send_reply(writer, cmd_id, "get", [idx, self.dsk_on_air.get(idx, 0)])
            elif cmd_id == "keyOnAir" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                await self.send_reply(writer, cmd_id, "get", [idx, self.usk_on_air.get(idx, 0)])
            elif cmd_id == "audioMixerFader" and isinstance(value, list) and len(value) >= 1:
                src = int(value[0])
                await self.send_reply(writer, cmd_id, "get", [src, self.audio_fader.get(src, 0.0)])
            elif cmd_id == "audioMixerEnable" and isinstance(value, list) and len(value) >= 1:
                src = int(value[0])
                await self.send_reply(writer, cmd_id, "get", [src, self.audio_enable.get(src, 1)])
            else:
                await self.send_reply(writer, cmd_id, "get", value if isinstance(value, list) else [])
            return

        if req_type == "set":
            # 模擬實體機數十毫秒非同步延遲
            await asyncio.sleep(0.02)

            if cmd_id == "cutTransition":
                await self.perform_cut()
            elif cmd_id == "autoTransition":
                asyncio.create_task(self.perform_auto())
            elif cmd_id == "ftb":
                asyncio.create_task(self.perform_ftb_toggle())
            elif cmd_id == "tBar" and isinstance(value, list) and len(value) >= 1:
                pos = int(value[0])
                self.state["tBar"] = [pos]
                await self.broadcast_push("tBar", [pos])
                if pos >= 100:
                    await self.perform_cut()
                    self.state["tBar"] = [0]
                    await self.broadcast_push("tBar", [0])
            elif cmd_id == "recordStart":
                self.state["recordStatus"] = [1]
                await self.broadcast_push("recordStatus", [1])
            elif cmd_id == "recordStop":
                self.state["recordStatus"] = [0]
                await self.broadcast_push("recordStatus", [0])
            elif cmd_id == "dskOnAir" and isinstance(value, list) and len(value) >= 2:
                idx, en = int(value[0]), int(value[1])
                self.dsk_on_air[idx] = en
                await self.broadcast_push("dskOnAir", [idx, en])
            elif cmd_id == "dskEnable" and isinstance(value, list) and len(value) >= 2:
                idx, en = int(value[0]), int(value[1])
                self.dsk_enable[idx] = en
                await self.broadcast_push("dskEnable", [idx, en])
            elif cmd_id == "keyOnAir" and isinstance(value, list) and len(value) >= 2:
                idx, en = int(value[0]), int(bool(value[1]))
                self.usk_on_air[idx] = en
                await self.broadcast_push("keyOnAir", [idx, en])
            elif cmd_id == "keyEnable" and isinstance(value, list) and len(value) >= 2:
                idx, en = int(value[0]), int(bool(value[1]))
                self.usk_enable[idx] = en
                await self.broadcast_push("keyEnable", [idx, en])
            elif cmd_id == "keyType" and isinstance(value, list) and len(value) >= 2:
                idx, ktype = int(value[0]), str(value[1])
                self.usk_type[idx] = ktype
                await self.broadcast_push("keyType", [idx, ktype])
            elif cmd_id == "audioMixerEnable" and isinstance(value, list) and len(value) >= 2:
                src, en = int(value[0]), int(value[1])
                self.audio_enable[src] = en
                await self.broadcast_push("audioMixerEnable", [src, en])
            elif cmd_id == "audioMixerFader" and isinstance(value, list) and len(value) >= 2:
                src, fader = int(value[0]), float(value[1])
                self.audio_fader[src] = fader
                await self.broadcast_push("audioMixerFader", [src, fader])
            elif cmd_id == "outSource" and isinstance(value, list) and len(value) >= 2:
                out_id, src = int(value[0]), int(value[1])
                self.out_source[out_id] = src
                await self.broadcast_push("outSource", [out_id, src])
            elif isinstance(value, list):
                self.state[cmd_id] = value
                await self.broadcast_push(cmd_id, value)

    async def handle_client(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        peer = writer.get_extra_info("peername")
        self.clients.add(writer)
        print(f"\n[+] Client connected: {peer} (total={len(self.clients)})")
        pbuf = PacketBuffer()
        try:
            while True:
                data = await reader.read(4096)
                if not data:
                    break
                for cmd, err in pbuf.feed(data):
                    if err:
                        print(f"[WARN] {peer}: {err}")
                    elif cmd is not None:
                        await self.handle_command(writer, cmd)
        except asyncio.CancelledError:
            pass
        except Exception as exc:
            print(f"[ERR] {peer}: {exc}")
        finally:
            self.clients.discard(writer)
            try:
                writer.close()
                await writer.wait_closed()
            except Exception:
                pass
            print(f"[-] Client disconnected: {peer} (total={len(self.clients)})")

    async def send_coalesced_burst(self) -> None:
        """刻意在單一 TCP write 塞入多筆封包，測試 App 黏包重組能力"""
        burst = b"".join([
            pack_command("pgmIndex", "pus", self.state["pgmIndex"]),
            pack_command("pvwIndex", "pus", self.state["pvwIndex"]),
            pack_command("ftbStatus", "pus", self.state["ftbStatus"]),
            pack_command("recordStatus", "pus", self.state["recordStatus"]),
        ])
        print(f"  [BURST 4 packets -> {len(self.clients)} client(s)]")
        for writer in list(self.clients):
            writer.write(burst)
            await writer.drain()


def get_lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        return "127.0.0.1"


async def console_loop(switcher: MockDuet8ISO) -> None:
    loop = asyncio.get_running_loop()
    help_text = (
        "\n可用互動指令（模擬按下實體導播機按鍵）：\n"
        "  pgm <1-8>         切換 PGM 頻道（例如 pgm 3）\n"
        "  pvw <1-8>         切換 PVW 頻道（例如 pvw 5）\n"
        "  cut               執行硬切 CUT\n"
        "  auto              執行 AUTO 轉場（含 T-Bar 動畫）\n"
        "  ftb               切換 Fade to Black (0/1/2 三態)\n"
        "  dsk <1|2> <0|1>   切換 DSK On-Air（例如 dsk 1 1）\n"
        "  rec <0|1>         切換錄影狀態\n"
        "  live <0|1>        切換直播串流狀態\n"
        "  burst             單次送出 4 筆黏包封包（測試拆包緩衝器）\n"
        "  status            顯示目前虛擬導播機狀態\n"
        "  help / quit       顯示說明 / 結束伺服器\n"
    )
    print(help_text)
    while True:
        try:
            line = await loop.run_in_executor(None, lambda: input("duet8> ").strip())
        except EOFError:
            break
        if not line:
            continue
        parts = line.split()
        cmd = parts[0].lower()

        if cmd in ("quit", "exit", "q"):
            break
        elif cmd == "help":
            print(help_text)
        elif cmd == "status":
            print(json.dumps({
                "clients": len(switcher.clients),
                "pgm": switcher.state["pgmIndex"][0],
                "pvw": switcher.state["pvwIndex"][0],
                "ftbStatus": switcher.state["ftbStatus"][0],
                "recordStatus": switcher.state["recordStatus"][0],
                "live": switcher.state["live"][0],
                "dskOnAir": switcher.dsk_on_air,
                "uskOnAir": switcher.usk_on_air,
            }, indent=2, ensure_ascii=False))
        elif cmd == "pgm" and len(parts) == 2:
            switcher.state["pgmIndex"] = [int(parts[1])]
            await switcher.broadcast_push("pgmIndex", switcher.state["pgmIndex"])
        elif cmd == "pvw" and len(parts) == 2:
            switcher.state["pvwIndex"] = [int(parts[1])]
            await switcher.broadcast_push("pvwIndex", switcher.state["pvwIndex"])
        elif cmd == "cut":
            await switcher.perform_cut()
        elif cmd == "auto":
            await switcher.perform_auto()
        elif cmd == "ftb":
            await switcher.perform_ftb_toggle()
        elif cmd == "dsk" and len(parts) == 3:
            idx = max(0, int(parts[1]) - 1)
            en = int(parts[2])
            switcher.dsk_on_air[idx] = en
            await switcher.broadcast_push("dskOnAir", [idx, en])
        elif cmd == "rec" and len(parts) == 2:
            en = int(parts[1])
            switcher.state["recordStatus"] = [en]
            await switcher.broadcast_push("recordStatus", [en])
        elif cmd == "live" and len(parts) == 2:
            en = int(parts[1])
            switcher.state["live"] = [en]
            await switcher.broadcast_push("live", [en])
        elif cmd == "burst":
            await switcher.send_coalesced_burst()
        else:
            print("未知指令，請輸入 help 查看用法。")


async def main() -> None:
    port = int(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_PORT
    switcher = MockDuet8ISO()
    server = await asyncio.start_server(switcher.handle_client, DEFAULT_HOST, port)
    lan_ip = get_lan_ip()
    print("=" * 60)
    print("  Mock OSEE GoStream Duet 8 ISO 虛擬導播機已啟動")
    print(f"  Mac 模擬器連線位址 : 127.0.0.1:{port}")
    print(f"  iPad 區網連線位址  : {lan_ip}:{port}")
    print("=" * 60)

    async with server:
        await console_loop(switcher)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        print("\n已停止虛擬導播機。")
