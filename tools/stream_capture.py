#!/usr/bin/env python3
"""
Mac 免 OBS 擷取卡低延遲廣播工具（FFmpeg AVFoundation -> MediaMTX -> iPad WebRTC）
- 與 OBS WHIP -> MediaMTX 方案 100% 相容：兩者皆推向 MediaMTX 同一個路徑（預設 /multiview），
  iPad DuetPad MONITOR 分頁統一連線 http://<Mac IP>:8889/multiview 觀看。
- 互動模式會自動探測所選擷取卡／攝影機支援的解析度、幀率（FPS）與像素格式，供直接挑選。
- 使用 Apple VideoToolbox 硬體編碼（無 B-Frames），自動啟動與關閉 MediaMTX。
"""

import argparse
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_CONFIG = SCRIPT_DIR / "mediamtx.yml"
EXTRA_BIN_DIRS = ["/opt/homebrew/bin", "/usr/local/bin", str(SCRIPT_DIR)]
PREFERRED_PIXEL_FORMATS = ["nv12", "uyvy422", "yuyv422", "0rgb", "bgr0"]


@dataclass(frozen=True)
class VideoMode:
    width: int
    height: int
    fps_min: float
    fps_max: float

    @property
    def size(self) -> str:
        return f"{self.width}x{self.height}"

    @property
    def recommended_fps_str(self) -> str:
        # 針對常見 29.97 / 59.94 / 30.00003 / 60.00024 等數值保留合理精度
        target = self.fps_max
        if self.fps_min < 30.0 <= self.fps_max and self.fps_max > 60.5:
            target = 60.0
        rounded = round(target)
        if abs(target - rounded) < 0.05:
            return str(rounded)
        return f"{target:.2f}"

    def label(self) -> str:
        if abs(self.fps_min - self.fps_max) < 0.05:
            return f"{self.size} @ {self.recommended_fps_str} fps"
        return f"{self.size} @ {self.fps_min:.0f}–{self.fps_max:.0f} fps（建議 {self.recommended_fps_str} fps）"


def find_binary(name: str) -> Optional[str]:
    found = shutil.which(name)
    if found:
        return found
    for directory in EXTRA_BIN_DIRS:
        candidate = Path(directory) / name
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    return None


def is_port_open(host: str, port: int, timeout: float = 0.3) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def get_mac_lan_ip() -> str:
    for iface in ("en0", "en1", "en2", "en3", "en4"):
        try:
            out = subprocess.check_output(
                ["ipconfig", "getifaddr", iface],
                stderr=subprocess.DEVNULL,
                text=True,
            ).strip()
            if out:
                return out
        except Exception:
            continue
    return "127.0.0.1"


def list_avfoundation_devices(ffmpeg_bin: str) -> Tuple[List[Tuple[str, str]], List[Tuple[str, str]]]:
    proc = subprocess.run(
        [ffmpeg_bin, "-hide_banner", "-f", "avfoundation", "-list_devices", "true", "-i", ""],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    output = proc.stderr + "\n" + proc.stdout

    video_devices: List[Tuple[str, str]] = []
    audio_devices: List[Tuple[str, str]] = []
    section: Optional[str] = None
    pattern = re.compile(r"\[(\d+)\]\s+(.+)$")

    for raw_line in output.splitlines():
        line = raw_line.strip()
        if "AVFoundation video devices:" in line:
            section = "video"
            continue
        if "AVFoundation audio devices:" in line:
            section = "audio"
            continue
        if section is None:
            continue

        cleaned = re.sub(r"^\[[^\]]+\]\s*", "", line)
        match = pattern.search(cleaned)
        if match:
            idx, name = match.group(1), match.group(2).strip()
            if section == "video":
                video_devices.append((idx, name))
            elif section == "audio":
                audio_devices.append((idx, name))

    return video_devices, audio_devices


def parse_supported_modes(ffmpeg_output: str) -> List[VideoMode]:
    """解析 FFmpeg AVFoundation 輸出的 Supported modes 清單"""
    mode_re = re.compile(r"(\d+)x(\d+)@\[([0-9.]+)\s+([0-9.]+)\]fps")
    seen: Dict[Tuple[int, int, str], VideoMode] = {}

    for match in mode_re.finditer(ffmpeg_output):
        w = int(match.group(1))
        h = int(match.group(2))
        fmin = float(match.group(3))
        fmax = float(match.group(4))
        mode = VideoMode(width=w, height=h, fps_min=fmin, fps_max=fmax)
        key = (w, h, mode.recommended_fps_str)
        if key not in seen or mode.fps_max > seen[key].fps_max:
            seen[key] = mode

    modes = list(seen.values())
    # 依解析度由高到低、幀率由高到低排序
    modes.sort(key=lambda m: (m.width * m.height, m.fps_max), reverse=True)
    return modes


def parse_supported_pixel_formats(ffmpeg_output: str) -> List[str]:
    """解析 FFmpeg 7/8/9 AVFoundation 輸出的 Supported pixel formats 清單"""
    formats: List[str] = []
    in_section = False
    for raw_line in ffmpeg_output.splitlines():
        # FFmpeg 9+ 標頭可能是 [in#0 @ 0x...] 或 [AVFoundation indev @ 0x...]，統一去除
        cleaned = re.sub(r"^\[[^\]]+\]\s*", "", raw_line.strip()).strip()
        if "Supported pixel formats:" in cleaned:
            in_section = True
            continue
        if in_section:
            if not cleaned or ":" in cleaned or "Overriding" in cleaned or "Error" in cleaned:
                break
            for token in cleaned.split():
                if re.match(r"^[a-z0-9_]+$", token) and token not in formats:
                    formats.append(token)
    return formats


def probe_device_capabilities(ffmpeg_bin: str, video_idx: str) -> Tuple[List[VideoMode], List[str]]:
    """透過刻意送出不支援的解析度／像素格式，讓 AVFoundation 回報裝置完整支援規格"""
    mode_proc = subprocess.run(
        [
            ffmpeg_bin, "-hide_banner",
            "-f", "avfoundation",
            "-video_size", "1x1",
            "-framerate", "999",
            "-i", f"{video_idx}:none",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=5,
    )
    modes = parse_supported_modes(mode_proc.stderr + "\n" + mode_proc.stdout)

    pix_proc = subprocess.run(
        [
            ffmpeg_bin, "-hide_banner",
            "-f", "avfoundation",
            "-pixel_format", "yuv444p",
            "-i", f"{video_idx}:none",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        timeout=5,
    )
    pix_formats = parse_supported_pixel_formats(pix_proc.stderr + "\n" + pix_proc.stdout)
    return modes, pix_formats


def pick_best_pixel_format(supported: List[str]) -> Optional[str]:
    for fmt in PREFERRED_PIXEL_FORMATS:
        if fmt in supported:
            return fmt
    return supported[0] if supported else None


def prompt_interactive_setup(
    ffmpeg_bin: str,
    video_devices: List[Tuple[str, str]],
    audio_devices: List[Tuple[str, str]],
    args: argparse.Namespace,
) -> Tuple[str, str, Optional[str], str, Optional[str]]:
    if not video_devices:
        print("錯誤：找不到任何 AVFoundation 影像裝置。", file=sys.stderr)
        print("請確認終端機已取得 macOS「系統設定 → 隱私權與安全性 → 相機」權限。", file=sys.stderr)
        sys.exit(1)

    # 1. 選擇影像裝置
    if args.video is not None:
        selected_video = args.video
    else:
        print("\n可用影像來源（擷取卡 / 攝影機 / 螢幕）：")
        for idx, name in video_devices:
            print(f"  [{idx}] {name}")
        valid_video_ids = {idx for idx, _ in video_devices}
        while True:
            choice = input(f"\n請輸入要廣播的影像裝置編號（預設 {video_devices[0][0]}）: ").strip()
            if choice == "":
                selected_video = video_devices[0][0]
                break
            if choice in valid_video_ids:
                selected_video = choice
                break
            print(f"無效編號，請輸入：{', '.join(sorted(valid_video_ids))}")

    # 2. 自動探測所選影像裝置支援的解析度、幀率與像素格式
    print(f"\n正在探測裝置 [{selected_video}] 支援的解析度與幀率...")
    try:
        modes, pix_formats = probe_device_capabilities(ffmpeg_bin, selected_video)
    except Exception:
        modes, pix_formats = [], []

    selected_pix_fmt = args.pixel_format or pick_best_pixel_format(pix_formats)
    if pix_formats:
        print(f"支援像素格式：{', '.join(pix_formats)}" + (f"（自動選用 {selected_pix_fmt}）" if selected_pix_fmt else ""))

    selected_size: Optional[str] = args.size
    selected_fps: str = str(args.fps) if args.fps is not None else "30"

    if args.size is None and args.fps is None:
        if modes:
            # 過濾出最實用的前 12 個模式供快速選擇
            display_modes = modes[:12]
            # 預設優先選 1920x1080 @ 30fps 或 60fps，否則選第一筆
            default_idx = 0
            for i, m in enumerate(display_modes):
                if m.width == 1920 and m.height == 1080 and 29.0 <= m.fps_max <= 31.0:
                    default_idx = i
                    break
            else:
                for i, m in enumerate(display_modes):
                    if m.width == 1920 and m.height == 1080:
                        default_idx = i
                        break

            print("\n偵測到裝置支援的解析度與幀率：")
            for i, m in enumerate(display_modes, start=1):
                mark = "  <-- 建議" if (i - 1) == default_idx else ""
                print(f"  [{i}] {m.label()}{mark}")
            print("  [0] 自動交由裝置預設（不強制指定解析度，30 fps）")

            while True:
                choice = input(f"\n請選擇模式編號（預設 {default_idx + 1}）: ").strip()
                if choice == "":
                    chosen = display_modes[default_idx]
                    selected_size = chosen.size
                    selected_fps = chosen.recommended_fps_str
                    break
                if choice == "0":
                    selected_size = None
                    selected_fps = "30"
                    break
                if choice.isdigit() and 1 <= int(choice) <= len(display_modes):
                    chosen = display_modes[int(choice) - 1]
                    selected_size = chosen.size
                    selected_fps = chosen.recommended_fps_str
                    break
                print(f"請輸入 0 到 {len(display_modes)} 之間的數字。")
        else:
            print("（此裝置未回報固定模式清單，將使用自動解析度與 30 fps；可用 --size / --fps 手動指定）")
            selected_size = None
            selected_fps = "30"

    # 3. 選擇音訊裝置
    if args.audio is not None:
        selected_audio = args.audio
    else:
        if audio_devices:
            print("\n可用音訊來源（留空直接按 Enter 代表「僅畫面、不含音訊」，延遲最低）：")
            for idx, name in audio_devices:
                print(f"  [{idx}] {name}")
            valid_audio_ids = {idx for idx, _ in audio_devices}
            while True:
                choice = input("請輸入音訊裝置編號（留空略過音訊）: ").strip()
                if choice == "" or choice.lower() == "none":
                    selected_audio = "none"
                    break
                if choice in valid_audio_ids:
                    selected_audio = choice
                    break
                print(f"無效編號，請輸入：{', '.join(sorted(valid_audio_ids))} 或直接按 Enter 略過")
        else:
            selected_audio = "none"

    return selected_video, selected_audio, selected_size, selected_fps, selected_pix_fmt


def start_mediamtx_if_needed(
    mediamtx_bin: Optional[str],
    config_path: Path,
    rtsp_port: int,
    no_mediamtx: bool,
) -> Optional[subprocess.Popen]:
    if no_mediamtx:
        return None
    if is_port_open("127.0.0.1", rtsp_port):
        print(f"偵測到 Port {rtsp_port} 已有 MediaMTX 運行中，將直接推流。")
        return None

    if not mediamtx_bin:
        print("錯誤：找不到 mediamtx 執行檔（請安裝 brew install mediamtx 或放進 tools/ 目錄）。", file=sys.stderr)
        sys.exit(1)

    cmd = [mediamtx_bin, str(config_path)] if config_path.is_file() else [mediamtx_bin]
    print(f"正在背景啟動 MediaMTX：{' '.join(cmd)}")
    proc = subprocess.Popen(
        cmd,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
    )

    for _ in range(30):
        if is_port_open("127.0.0.1", rtsp_port):
            return proc
        if proc.poll() is not None:
            err = proc.stderr.read() if proc.stderr else ""
            print(f"錯誤：MediaMTX 啟動失敗：\n{err}", file=sys.stderr)
            sys.exit(1)
        time.sleep(0.15)

    print(f"警告：等待 MediaMTX 開啟 Port {rtsp_port} 超時，將嘗試繼續推流。", file=sys.stderr)
    return proc


def build_ffmpeg_command(
    ffmpeg_bin: str,
    video_idx: str,
    audio_idx: str,
    fps_str: str,
    size: Optional[str],
    pixel_format: Optional[str],
    bitrate: str,
    encoder: str,
    rtsp_port: int,
    stream_path: str,
) -> List[str]:
    clean_path = stream_path.strip("/") or "multiview"
    rtsp_url = f"rtsp://127.0.0.1:{rtsp_port}/{clean_path}"
    try:
        gop = max(1, int(round(float(fps_str))))
    except ValueError:
        gop = 30

    cmd: List[str] = [
        ffmpeg_bin,
        "-hide_banner",
        "-loglevel", "warning",
        "-stats",
        "-fflags", "nobuffer",
        "-flags", "low_delay",
        "-probesize", "10M",
        "-thread_queue_size", "512",
        "-f", "avfoundation",
        "-framerate", fps_str,
    ]

    if size:
        cmd.extend(["-video_size", size])
    if pixel_format:
        cmd.extend(["-pixel_format", pixel_format])

    cmd.extend(["-i", f"{video_idx}:{audio_idx}"])

    if encoder == "x264":
        cmd.extend([
            "-c:v", "libx264",
            "-preset", "ultrafast",
            "-tune", "zerolatency",
            "-b:v", bitrate,
            "-maxrate", bitrate,
            "-bufsize", bitrate,
            "-g", str(gop),
            "-bf", "0",
            "-pix_fmt", "yuv420p",
        ])
    else:
        cmd.extend([
            "-c:v", "h264_videotoolbox",
            "-realtime", "1",
            "-allow_sw", "1",
            "-b:v", bitrate,
            "-maxrate", bitrate,
            "-g", str(gop),
            "-bf", "0",
            "-pix_fmt", "yuv420p",
        ])

    if audio_idx != "none":
        cmd.extend(["-c:a", "libopus", "-b:a", "128k", "-ar", "48000"])
    else:
        cmd.append("-an")

    cmd.extend([
        "-f", "rtsp",
        "-rtsp_transport", "tcp",
        rtsp_url,
    ])
    return cmd


def main() -> None:
    parser = argparse.ArgumentParser(
        description="免 OBS：直接將 Mac 擷取卡影像透過 FFmpeg + MediaMTX 低延遲廣播至 iPad（與 OBS WHIP 相容）"
    )
    parser.add_argument("--list", action="store_true", help="列出可用影像／音訊裝置及支援解析度後結束")
    parser.add_argument("--video", type=str, default=None, help="影像裝置編號（例如 0）")
    parser.add_argument("--audio", type=str, default=None, help="音訊裝置編號（預設 none 僅畫面）")
    parser.add_argument("--fps", type=str, default=None, help="幀率（例如 30、60、59.94；未指定時由互動選單探測）")
    parser.add_argument("--size", type=str, default=None, help="解析度（例如 1920x1080；未指定時由互動選單探測）")
    parser.add_argument("--pixel-format", type=str, default=None, help="輸入像素格式（例如 nv12、uyvy422；留空自動選擇）")
    parser.add_argument("--bitrate", type=str, default="4M", help="視訊位元率（預設 4M）")
    parser.add_argument("--encoder", choices=["videotoolbox", "x264"], default="videotoolbox", help="編碼器（預設 Apple 硬體 videotoolbox）")
    parser.add_argument("--path", type=str, default="multiview", help="MediaMTX 串流路徑名稱（預設 multiview，與 OBS WHIP 共用）")
    parser.add_argument("--rtsp-port", type=int, default=8554, help="本機 MediaMTX RTSP 埠號（預設 8554）")
    parser.add_argument("--webrtc-port", type=int, default=8889, help="MediaMTX WebRTC 觀看埠號（預設 8889）")
    parser.add_argument("--no-mediamtx", action="store_true", help="不自動啟動 MediaMTX（若已自行啟動）")
    args = parser.parse_args()

    ffmpeg_bin = find_binary("ffmpeg")
    if not ffmpeg_bin:
        print("錯誤：找不到 ffmpeg（請先安裝：brew install ffmpeg）。", file=sys.stderr)
        sys.exit(1)

    video_devices, audio_devices = list_avfoundation_devices(ffmpeg_bin)

    if args.list:
        print("AVFoundation 影像裝置：")
        for idx, name in video_devices:
            print(f"  [{idx}] {name}")
            try:
                modes, pix = probe_device_capabilities(ffmpeg_bin, idx)
                if modes:
                    summary = ", ".join(m.label() for m in modes[:6])
                    print(f"      支援模式：{summary}")
                if pix:
                    print(f"      像素格式：{', '.join(pix)}")
            except Exception:
                pass
        print("\nAVFoundation 音訊裝置：")
        for idx, name in audio_devices:
            print(f"  [{idx}] {name}")
        return

    video_idx, audio_idx, selected_size, selected_fps, selected_pix = prompt_interactive_setup(
        ffmpeg_bin, video_devices, audio_devices, args
    )

    mediamtx_bin = find_binary("mediamtx")
    mediamtx_proc = start_mediamtx_if_needed(
        mediamtx_bin, DEFAULT_CONFIG, args.rtsp_port, args.no_mediamtx
    )

    ffmpeg_cmd = build_ffmpeg_command(
        ffmpeg_bin=ffmpeg_bin,
        video_idx=video_idx,
        audio_idx=audio_idx,
        fps_str=selected_fps,
        size=selected_size,
        pixel_format=selected_pix,
        bitrate=args.bitrate,
        encoder=args.encoder,
        rtsp_port=args.rtsp_port,
        stream_path=args.path,
    )

    lan_ip = get_mac_lan_ip()
    clean_path = args.path.strip("/") or "multiview"
    print("\n" + "=" * 66)
    print("  免 OBS 低延遲擷取廣播已啟動（按 Ctrl+C 停止）")
    print(f"  擷取設定                  : 裝置 [{video_idx}] · {selected_size or '自動'} @ {selected_fps} fps · {selected_pix or 'auto'}")
    print(f"  iPad DuetPad MONITOR IP   : {lan_ip}")
    print(f"  iPad DuetPad MONITOR Port : {args.webrtc_port}")
    print(f"  iPad DuetPad MONITOR Path : /{clean_path}")
    print(f"  WebRTC 觀看網址            : http://{lan_ip}:{args.webrtc_port}/{clean_path}")
    print(f"  相容 OBS WHIP 推流網址     : http://{lan_ip}:{args.webrtc_port}/{clean_path}/whip")
    print("=" * 66 + "\n")

    ffmpeg_proc: Optional[subprocess.Popen] = None

    def cleanup(*_args) -> None:
        if ffmpeg_proc and ffmpeg_proc.poll() is None:
            ffmpeg_proc.terminate()
            try:
                ffmpeg_proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                ffmpeg_proc.kill()
        if mediamtx_proc and mediamtx_proc.poll() is None:
            mediamtx_proc.terminate()
            try:
                mediamtx_proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                mediamtx_proc.kill()

    signal.signal(signal.SIGINT, lambda *a: (cleanup(), sys.exit(0)))
    signal.signal(signal.SIGTERM, lambda *a: (cleanup(), sys.exit(0)))

    try:
        ffmpeg_proc = subprocess.Popen(ffmpeg_cmd)
        ret = ffmpeg_proc.wait()
        if ret != 0:
            print(
                f"\nFFmpeg 結束（代碼 {ret}）。\n"
                "若提示解析度、幀率或像素格式不支援，可嘗試重新選擇其他模式或加上 --size / --fps / --pixel-format。",
                file=sys.stderr,
            )
    finally:
        cleanup()
        print("\n已停止擷取廣播。")


if __name__ == "__main__":
    main()
