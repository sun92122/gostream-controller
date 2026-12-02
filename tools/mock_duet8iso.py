#!/usr/bin/env python3
"""
Mock OSEE GoStream Series — 虛擬導播機 TCP 伺服器 (Port 19010)
依據 bitfocus/companion-module-osee-gostream-series (v2.0.0 / v1.x) 協定實作：
- Wire format: [0xEB, 0xA6, 0x00, U16LE(len(json) + 2), UTF-8 JSON, U16LE(CRC-16 Modbus)]
- 預設保留 Duet 8 ISO 行為（python3 tools/mock_duet8iso.py），可透過 --model 切換模擬各款 OSEE 機型：
  duet8iso | duet8iso-v2 | duet | deck | fans | plus | v1
- 支援 Mac 模擬器 (127.0.0.1:19010) 與同區網 iPad (<Mac IP>:19010) 同時連線
- 支援終端機互動指令模擬「按下實體導播機按鍵」，即時推播 pus 封包給 App
"""

import argparse
import asyncio
import json
import socket
import struct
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


MODEL_PROFILES: Dict[str, Dict[str, Any]] = {
    "duet8iso": {
        "dialect": "v2",
        "deviceType": 0x10,
        "version": "2.1.0-mock",
        "deviceName": "Mock Duet 8 ISO",
        "inputList": [1, 2, 3, 4, 5, 6, 7, 8],
        "audioSources": [1, 2, 3, 4, 5, 6, 7, 8],
        "outSources": [21001, 21002, 20001],
        "keyCount": 2,
        "dskCount": 2,
        "playCount": 2,
        "msrcCount": 4,
        "isoChannels": [1, 2, 3, 4, 5, 6, 7, 8],
        "supportsFtb": True,
        "supportsIso": True,
        "rateUnit": "frames",
        "transitionStyle": "MIX",
        "defaultRate": 10,
    },
    "duet8iso-v2": {
        "dialect": "v2",
        "deviceType": 0x10,
        "version": "2.3.1",
        "deviceName": "GoStream Duet 8 ISO",
        "inputList": [1, 2, 3, 4, 5, 6, 7, 8, 4001, 5001, 3010, 3020],
        "audioSources": [1301, 1302, 1, 2, 3, 4, 5, 6, 7, 8, 4001, 4002],
        "outSources": [20001, 21001, 21002],
        "keyCount": 2,
        "dskCount": 2,
        "playCount": 2,
        "msrcCount": 4,
        "isoChannels": [1, 2, 3, 4, 5, 6, 7, 8],
        "supportsFtb": False,  # Real 8-ch firmware leaves FTB unhandled
        "supportsIso": True,
        "rateUnit": "seconds",
        "transitionStyle": "Mix",
        "defaultRate": 1.5,
    },
    "duet": {
        "dialect": "v2",
        "deviceType": 1,
        "version": "2.3.0",
        "deviceName": "GoStream Duet",
        "inputList": [1, 2, 3, 4, 4001, 5001, 3010, 3020],
        "audioSources": [1301, 1302, 1, 2, 3, 4, 4001],
        "outSources": [20001, 21001, 21002, 22001],
        "keyCount": 1,
        "dskCount": 1,
        "playCount": 1,
        "msrcCount": 2,
        "isoChannels": [],
        "supportsFtb": True,
        "supportsIso": False,
        "rateUnit": "seconds",
        "transitionStyle": "Mix",
        "defaultRate": 1.0,
    },
    "deck": {
        "dialect": "v2",
        "deviceType": 0,
        "version": "2.3.0",
        "deviceName": "GoStream Deck",
        "inputList": [1, 2, 3, 4, 4001, 5001, 3010, 3020],
        "audioSources": [1301, 1302, 1, 2, 3, 4, 4001],
        "outSources": [21001, 21002, 22001],
        "keyCount": 1,
        "dskCount": 1,
        "playCount": 1,
        "msrcCount": 2,
        "isoChannels": [],
        "supportsFtb": True,
        "supportsIso": False,
        "rateUnit": "seconds",
        "transitionStyle": "Mix",
        "defaultRate": 1.0,
    },
    "fans": {
        "dialect": "v2",
        "deviceType": 2,
        "version": "2.3.0",
        "deviceName": "GoStream Deck FANS",
        "inputList": [1, 2, 3, 4, 4001, 5001, 3010, 3020],
        "audioSources": [1301, 1302, 1, 2, 3, 4, 4001],
        "outSources": [21001, 21002, 22001],
        "keyCount": 1,
        "dskCount": 1,
        "playCount": 1,
        "msrcCount": 2,
        "isoChannels": [],
        "supportsFtb": True,
        "supportsIso": False,
        "rateUnit": "seconds",
        "transitionStyle": "Mix",
        "defaultRate": 1.0,
    },
    "plus": {
        "dialect": "v2",
        "deviceType": 3,
        "version": "2.3.0",
        "deviceName": "GoStream Deck PLUS",
        "inputList": [1, 2, 3, 4, 4001, 5001, 3010, 3020],
        "audioSources": [1301, 1302, 1, 2, 3, 4, 4001],
        "outSources": [21001, 21002, 22001],
        "keyCount": 1,
        "dskCount": 1,
        "playCount": 1,
        "msrcCount": 2,
        "isoChannels": [],
        "supportsFtb": True,
        "supportsIso": False,
        "rateUnit": "seconds",
        "transitionStyle": "Mix",
        "defaultRate": 1.0,
    },
    "v1": {
        "dialect": "v1",
        "deviceType": None,
        "version": "1.4.2",
        "deviceName": "GoStream Deck",
        "inputList": [0, 1, 2, 3, 4, 5, 6, 7],
        "audioSources": [0, 1, 2, 3, 4, 5, 6],
        "outSources": [0, 1, 2],
        "keyCount": 1,
        "dskCount": 1,
        "playCount": 1,
        "msrcCount": 2,
        "isoChannels": [],
        "supportsFtb": True,
        "supportsIso": False,
        "rateUnit": "seconds",
        "transitionStyle": "Mix",
        "defaultRate": 1.0,
    },
}


class MockDuet8ISO:
    def __init__(self, model: str = "duet8iso", sd_inserted: bool = True) -> None:
        if model not in MODEL_PROFILES:
            raise ValueError(f"Unknown model profile: {model}")
        self.model = model
        self.profile = MODEL_PROFILES[model]
        self.dialect: str = self.profile["dialect"]
        self.sd_inserted = sd_inserted
        self.clients: Set[asyncio.StreamWriter] = set()

        self.input_sources: List[int] = list(self.profile["inputList"])
        self.audio_sources: List[int] = list(self.profile["audioSources"])
        self.out_sources: List[int] = list(self.profile["outSources"])
        self.key_count: int = int(self.profile["keyCount"])
        self.dsk_count: int = int(self.profile["dskCount"])
        self.supports_ftb: bool = bool(self.profile["supportsFtb"])
        self.supports_iso: bool = bool(self.profile["supportsIso"])
        default_rate = self.profile["defaultRate"]

        if self.dialect == "v1":
            self.state: Dict[str, Any] = {
                "version": [self.profile["version"]],
                "deviceName": [self.profile["deviceName"]],
                "pgmIndex": [0],
                "pvwIndex": [1],
                "tBar": [0],
                "transitionIndex": [0],
                "ftb": [0],
                "record": [0],
                "live": [0],
                "mvLayout": [0],
                "keyOnAir": [0],
                "dskOnAir": [0],
                "upStreamKeyType": [0],
            }
            self.v1_rates: Dict[int, float] = {0: float(default_rate), 1: float(default_rate), 2: float(default_rate)}
            self.audio_enable: Dict[int, int] = {i: 1 for i in self.audio_sources}
            self.audio_fader: Dict[int, float] = {i: 0.0 for i in self.audio_sources}
            self.out_source: Dict[int, int] = {0: 5, 1: 7, 2: 5}
            self.usk_on_air: Dict[int, int] = {0: 0}
            self.usk_enable: Dict[int, int] = {0: 0}
            self.usk_type: Dict[int, str] = {0: "Luma"}
            self.dsk_on_air: Dict[int, int] = {0: 0}
            self.dsk_enable: Dict[int, int] = {0: 0}
        else:
            self.state = {
                "deviceType": [self.profile["deviceType"]],
                "version": [self.profile["version"]],
                "deviceName": [self.profile["deviceName"]],
                "inputList": self.input_sources,
                "audioMixerInputSourceList": self.audio_sources,
                "outSourceList": self.out_sources,
                "keyCount": [self.key_count],
                "dskCount": [self.dsk_count],
                "playCount": [self.profile["playCount"]],
                "multiSourceWindowCount": [self.profile["msrcCount"]],
                "pgmIndex": [1],
                "pvwIndex": [2],
                "tBar": [0],
                "transitionStyle": [self.profile["transitionStyle"]],
                "transitionMixRate": [default_rate],
                "transitionDipRate": [default_rate],
                "transitionWipeRate": [default_rate],
                "ftbStatus": [0],  # 0=off, 1=in transition, 2=on (flashing)
                "recordStatus": [0],  # 0=stopped, 1=PGM rec, 2=ISO rec
                "recordDuration": [0],
                "live": [0],  # 0=off, 1=on, 2=abnormal
                "multiViewLayout": [0],
                "outFormat": ["1080p60"],
            }
            if self.supports_iso:
                self.state["recordISOChannelList"] = list(self.profile["isoChannels"])
            self.usk_on_air = {i: 0 for i in range(self.key_count)}
            self.usk_enable = {i: 0 for i in range(self.key_count)}
            self.usk_type = {i: ("Chroma" if i == 1 else "Luma") for i in range(self.key_count)}
            self.dsk_on_air = {i: 0 for i in range(self.dsk_count)}
            self.dsk_enable = {i: 0 for i in range(self.dsk_count)}
            self.audio_enable = {i: 1 for i in self.audio_sources}
            self.audio_fader = {i: 0.0 for i in self.audio_sources}
            self.out_source = {}
            for idx, out_id in enumerate(self.out_sources):
                self.out_source[out_id] = 9001 if (out_id == 21002 and idx > 0) else 10010

        self.macro_names: Dict[int, str] = {0: "Intro", 1: "Camera Pair", 2: "Lower Third"}

    def _out_source_range_for(self, out_id: int) -> List[int]:
        phys = [s for s in self.input_sources if 1 <= s <= 8]
        extras = [s for s in [4001, 5001, 3010, 3020, 9001, 10010, 10011] if s in self.input_sources or s >= 5001]
        return [out_id] + phys + extras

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
        if self.dialect == "v1":
            await asyncio.sleep(0.15)
            await self.perform_cut()
            return
        for step in (25, 50, 75, 100):
            self.state["tBar"] = [step]
            await self.broadcast_push("tBar", [step])
            await asyncio.sleep(0.08)
        await self.perform_cut()
        self.state["tBar"] = [0]
        await self.broadcast_push("tBar", [0])

    async def perform_ftb_toggle(self) -> None:
        if not self.supports_ftb:
            return
        if self.dialect == "v1":
            cur = self.state["ftb"][0]
            target = 0 if cur == 1 else 1
            self.state["ftb"] = [target]
            await self.broadcast_push("ftb", [target])
            return
        cur = self.state["ftbStatus"][0]
        target = 0 if cur == 2 else 2
        self.state["ftbStatus"] = [1]
        await self.broadcast_push("ftbStatus", [1])
        await asyncio.sleep(0.2)
        self.state["ftbStatus"] = [target]
        await self.broadcast_push("ftbStatus", [target])

    async def _handle_v1_command(self, writer: asyncio.StreamWriter, cmd_id: str, req_type: str, value: Any) -> None:
        if req_type == "get":
            if cmd_id in self.state:
                await self.send_reply(writer, cmd_id, "get", self.state[cmd_id])
            elif cmd_id == "transitionRate" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                await self.send_reply(writer, cmd_id, "get", [idx, self.v1_rates.get(idx, 1.0)])
            elif cmd_id == "audioEnable" and isinstance(value, list) and len(value) >= 1:
                ch = int(value[0])
                if ch in self.audio_enable:
                    await self.send_reply(writer, cmd_id, "get", [ch, self.audio_enable[ch]])
            elif cmd_id == "audioFader" and isinstance(value, list) and len(value) >= 1:
                ch = int(value[0])
                await self.send_reply(writer, cmd_id, "get", [ch, self.audio_fader.get(ch, 0.0)])
            elif cmd_id == "outSource" and isinstance(value, list) and len(value) >= 1:
                out_idx = int(value[0])
                await self.send_reply(writer, cmd_id, "get", [out_idx, self.out_source.get(out_idx, 4)])
            # Notice: v2-only probes like deviceType / inputList receive no reply on real v1 hardware
            return

        if req_type == "set":
            await asyncio.sleep(0.02)
            if cmd_id == "cutTransition":
                await self.perform_cut()
            elif cmd_id == "autoTransition":
                asyncio.create_task(self.perform_auto())
            elif cmd_id == "ftb":
                asyncio.create_task(self.perform_ftb_toggle())
            elif cmd_id in ("pgmIndex", "pvwIndex") and isinstance(value, list) and len(value) >= 1:
                src = int(value[0])
                if src in self.input_sources:
                    self.state[cmd_id] = [src]
                    await self.broadcast_push(cmd_id, [src])
            elif cmd_id == "transitionIndex" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                if idx in (0, 1, 2):
                    self.state["transitionIndex"] = [idx]
                    await self.broadcast_push("transitionIndex", [idx])
            elif cmd_id == "transitionRate" and isinstance(value, list) and len(value) >= 2:
                idx, val = int(value[0]), float(value[1])
                self.v1_rates[idx] = val
                await self.broadcast_push("transitionRate", [idx, val])
            elif cmd_id == "keyOnAir":
                new_val = 0 if self.state["keyOnAir"][0] else 1
                if isinstance(value, list) and len(value) >= 1:
                    new_val = int(bool(value[-1]))
                self.state["keyOnAir"] = [new_val]
                await self.broadcast_push("keyOnAir", [new_val])
            elif cmd_id == "dskOnAir":
                new_val = 0 if self.state["dskOnAir"][0] else 1
                if isinstance(value, list) and len(value) >= 1:
                    new_val = int(bool(value[-1]))
                self.state["dskOnAir"] = [new_val]
                await self.broadcast_push("dskOnAir", [new_val])
            elif cmd_id == "upStreamKeyType" and isinstance(value, list) and len(value) >= 1:
                ktype = int(value[0])
                self.state["upStreamKeyType"] = [ktype]
                await self.broadcast_push("upStreamKeyType", [ktype])
            elif cmd_id == "record" and isinstance(value, list) and len(value) >= 1:
                en = int(bool(value[0]))
                self.state["record"] = [en]
                await self.broadcast_push("record", [en])
            elif cmd_id == "live" and isinstance(value, list) and len(value) >= 1:
                en = int(value[0])
                self.state["live"] = [en]
                await self.broadcast_push("live", [en])
            elif cmd_id == "mvLayout" and isinstance(value, list) and len(value) >= 1:
                lay = int(value[0])
                self.state["mvLayout"] = [lay]
                await self.broadcast_push("mvLayout", [lay])
            elif cmd_id == "audioEnable" and isinstance(value, list) and len(value) >= 2:
                ch, en = int(value[0]), int(value[1])
                if ch in self.audio_enable:
                    if ch in (0, 1) and en == 2:
                        return
                    self.audio_enable[ch] = en
                    await self.broadcast_push("audioEnable", [ch, en])
            elif cmd_id == "audioFader" and isinstance(value, list) and len(value) >= 2:
                ch, fader = int(value[0]), float(value[1])
                self.audio_fader[ch] = fader
                await self.broadcast_push("audioFader", [ch, fader])
            elif cmd_id == "outSource" and isinstance(value, list) and len(value) >= 2:
                out_idx, src = int(value[0]), int(value[1])
                if out_idx in self.out_sources:
                    self.out_source[out_idx] = src
                    await self.broadcast_push("outSource", [out_idx, src])
            elif cmd_id == "macroRun" and isinstance(value, list) and len(value) >= 2:
                idx = int(value[1])
                if idx in self.macro_names:
                    await self.broadcast_push("macroRun", [1, idx])
                    await asyncio.sleep(0.15)
                    await self.broadcast_push("macroRun", [0, idx])

    async def handle_command(self, writer: asyncio.StreamWriter, cmd: Dict[str, Any]) -> None:
        cmd_id = str(cmd.get("id", ""))
        req_type = str(cmd.get("type", ""))
        value = cmd.get("value")
        print(f"[RECV:{self.model}] type={req_type} id={cmd_id} value={value}")

        if self.dialect == "v1":
            await self._handle_v1_command(writer, cmd_id, req_type, value)
            return

        if req_type == "get":
            if cmd_id in self.state:
                await self.send_reply(writer, cmd_id, "get", self.state[cmd_id])
            elif cmd_id == "dskOnAir" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                if 0 <= idx < self.dsk_count:
                    await self.send_reply(writer, cmd_id, "get", [idx, self.dsk_on_air.get(idx, 0)])
            elif cmd_id == "dskEnable" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                if 0 <= idx < self.dsk_count:
                    await self.send_reply(writer, cmd_id, "get", [idx, self.dsk_enable.get(idx, 0)])
            elif cmd_id == "keyOnAir" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                if 0 <= idx < self.key_count:
                    await self.send_reply(writer, cmd_id, "get", [idx, self.usk_on_air.get(idx, 0)])
            elif cmd_id == "keyEnable" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                if 0 <= idx < self.key_count:
                    await self.send_reply(writer, cmd_id, "get", [idx, self.usk_enable.get(idx, 0)])
            elif cmd_id == "keyType" and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                if 0 <= idx < self.key_count:
                    await self.send_reply(writer, cmd_id, "get", [idx, self.usk_type.get(idx, "Luma")])
            elif cmd_id == "audioMixerFader" and isinstance(value, list) and len(value) >= 1:
                src = int(value[0])
                if src in self.audio_fader:
                    await self.send_reply(writer, cmd_id, "get", [src, self.audio_fader[src]])
            elif cmd_id == "audioMixerEnable" and isinstance(value, list) and len(value) >= 1:
                src = int(value[0])
                if src in self.audio_enable:
                    await self.send_reply(writer, cmd_id, "get", [src, self.audio_enable[src]])
            elif cmd_id == "outSource" and isinstance(value, list) and len(value) >= 1:
                out_id = int(value[0])
                if out_id in self.out_source:
                    await self.send_reply(writer, cmd_id, "get", [out_id, self.out_source[out_id]])
            elif cmd_id == "outSourceRange" and isinstance(value, list) and len(value) >= 1:
                out_id = int(value[0])
                if out_id in self.out_sources:
                    await self.send_reply(writer, cmd_id, "get", self._out_source_range_for(out_id))
            elif cmd_id == "macroInfos":
                for idx, name in self.macro_names.items():
                    await self.send_reply(writer, "macroInfos", "get", [idx, name])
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
            elif cmd_id in ("pgmIndex", "pvwIndex") and isinstance(value, list) and len(value) >= 1:
                src = int(value[0])
                # Unsupported input channels are silently ignored by real hardware
                if src in self.input_sources:
                    self.state[cmd_id] = [src]
                    await self.broadcast_push(cmd_id, [src])
            elif cmd_id == "tBar" and isinstance(value, list) and len(value) >= 1:
                pos = int(value[0])
                self.state["tBar"] = [pos]
                await self.broadcast_push("tBar", [pos])
                if pos >= 100:
                    await self.perform_cut()
                    self.state["tBar"] = [0]
                    await self.broadcast_push("tBar", [0])
            elif cmd_id == "recordStart":
                mode = int(value[0]) if isinstance(value, list) and len(value) >= 1 else 0
                if mode == 1:
                    if not self.supports_iso:
                        return
                    if not self.sd_inserted:
                        await self.broadcast_push("ISORecordStartError", [0])
                        return
                    self.state["recordStatus"] = [2]
                    await self.broadcast_push("recordStatus", [2])
                else:
                    if not self.sd_inserted:
                        return
                    self.state["recordStatus"] = [1]
                    await self.broadcast_push("recordStatus", [1])
            elif cmd_id == "recordStop":
                self.state["recordStatus"] = [0]
                await self.broadcast_push("recordStatus", [0])
            elif cmd_id == "dskOnAir" and isinstance(value, list) and len(value) >= 2:
                idx, en = int(value[0]), int(value[1])
                if 0 <= idx < self.dsk_count:
                    self.dsk_on_air[idx] = en
                    await self.broadcast_push("dskOnAir", [idx, en])
            elif cmd_id == "dskEnable" and isinstance(value, list) and len(value) >= 2:
                idx, en = int(value[0]), int(value[1])
                if 0 <= idx < self.dsk_count:
                    self.dsk_enable[idx] = en
                    await self.broadcast_push("dskEnable", [idx, en])
            elif cmd_id == "keyOnAir" and isinstance(value, list) and len(value) >= 2:
                idx, en = int(value[0]), int(bool(value[1]))
                if 0 <= idx < self.key_count:
                    self.usk_on_air[idx] = en
                    await self.broadcast_push("keyOnAir", [idx, en])
            elif cmd_id == "keyEnable" and isinstance(value, list) and len(value) >= 2:
                idx, en = int(value[0]), int(bool(value[1]))
                if 0 <= idx < self.key_count:
                    self.usk_enable[idx] = en
                    await self.broadcast_push("keyEnable", [idx, en])
            elif cmd_id == "keyType" and isinstance(value, list) and len(value) >= 2:
                idx, ktype = int(value[0]), str(value[1])
                if 0 <= idx < self.key_count:
                    self.usk_type[idx] = ktype
                    await self.broadcast_push("keyType", [idx, ktype])
            elif cmd_id == "audioMixerEnable" and isinstance(value, list) and len(value) >= 2:
                src, en = int(value[0]), int(value[1])
                if src in self.audio_enable:
                    # Mic 1/2 (1301/1302) do not support AFV (2) on real OSEE hardware
                    if src in (1301, 1302) and en == 2:
                        return
                    self.audio_enable[src] = en
                    await self.broadcast_push("audioMixerEnable", [src, en])
            elif cmd_id == "audioMixerFader" and isinstance(value, list) and len(value) >= 2:
                src, fader = int(value[0]), float(value[1])
                if src in self.audio_fader:
                    self.audio_fader[src] = fader
                    await self.broadcast_push("audioMixerFader", [src, fader])
            elif cmd_id == "outSource" and isinstance(value, list) and len(value) >= 2:
                out_id, src = int(value[0]), int(value[1])
                if out_id in self.out_sources:
                    self.out_source[out_id] = src
                    await self.broadcast_push("outSource", [out_id, src])
            elif cmd_id in ("macroRunStart", "macroRunIndex") and isinstance(value, list) and len(value) >= 1:
                idx = int(value[0])
                if idx in self.macro_names:
                    async def _run_macro(m_idx: int) -> None:
                        await self.broadcast_push("macroRunIndex", [m_idx, 1])
                        await asyncio.sleep(0.15)
                        await self.broadcast_push("macroRunIndex", [m_idx, 0])
                    asyncio.create_task(_run_macro(idx))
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
        ftb_key = "ftb" if self.dialect == "v1" else "ftbStatus"
        rec_key = "record" if self.dialect == "v1" else "recordStatus"
        burst = b"".join([
            pack_command("pgmIndex", "pus", self.state["pgmIndex"]),
            pack_command("pvwIndex", "pus", self.state["pvwIndex"]),
            pack_command(ftb_key, "pus", self.state[ftb_key]),
            pack_command(rec_key, "pus", self.state[rec_key]),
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
            ftb_key = "ftb" if switcher.dialect == "v1" else "ftbStatus"
            rec_key = "record" if switcher.dialect == "v1" else "recordStatus"
            print(json.dumps({
                "model": switcher.model,
                "dialect": switcher.dialect,
                "clients": len(switcher.clients),
                "pgm": switcher.state["pgmIndex"][0],
                "pvw": switcher.state["pvwIndex"][0],
                "ftbStatus": switcher.state[ftb_key][0],
                "recordStatus": switcher.state[rec_key][0],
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
            if switcher.dialect == "v1":
                switcher.state["dskOnAir"] = [en]
                await switcher.broadcast_push("dskOnAir", [en])
            else:
                switcher.dsk_on_air[idx] = en
                await switcher.broadcast_push("dskOnAir", [idx, en])
        elif cmd == "rec" and len(parts) == 2:
            en = int(parts[1])
            rec_key = "record" if switcher.dialect == "v1" else "recordStatus"
            switcher.state[rec_key] = [en]
            await switcher.broadcast_push(rec_key, [en])
        elif cmd == "live" and len(parts) == 2:
            en = int(parts[1])
            switcher.state["live"] = [en]
            await switcher.broadcast_push("live", [en])
        elif cmd == "burst":
            await switcher.send_coalesced_burst()
        else:
            print("未知指令，請輸入 help 查看用法。")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Mock OSEE GoStream Series TCP Switcher")
    parser.add_argument("positional_port", nargs="?", type=int, help="Optional TCP port (default 19010)")
    parser.add_argument("--port", type=int, default=None, help="TCP port to listen on (default 19010)")
    parser.add_argument(
        "--model",
        choices=sorted(MODEL_PROFILES.keys()),
        default="duet8iso",
        help="Model profile to emulate (default: duet8iso)",
    )
    parser.add_argument(
        "--no-sd",
        action="store_true",
        help="Simulate missing SD/SSD storage when starting recording",
    )
    return parser.parse_args()


async def main() -> None:
    args = parse_args()
    port = args.port if args.port is not None else (args.positional_port or DEFAULT_PORT)
    switcher = MockDuet8ISO(model=args.model, sd_inserted=not args.no_sd)
    server = await asyncio.start_server(switcher.handle_client, DEFAULT_HOST, port)
    lan_ip = get_lan_ip()
    print("=" * 60)
    print(f"  Mock OSEE {switcher.profile['deviceName']} ({args.model}, {switcher.dialect}) 已啟動")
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
