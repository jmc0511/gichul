#!/usr/bin/env python3
"""강의 영상 받아쓰기가 이 컴퓨터에서 쓸 만한 속도인지 재 본다.

왜 필요한가:
  "Whisper 돌릴 수 있나"는 이미 답이 나와 있다(AVX2 CPU면 된다). 정작 모르는 건
  **1시간짜리 강의에 몇 분 걸리고, 한국어를 얼마나 알아듣느냐**다. 그 답에 따라
  기추리에 영상 요약을 넣을지, 그래픽카드를 살지가 갈린다. 그래서 추측 대신 잰다.

쓰는 법:
  pip install faster-whisper
  python whisper-bench.py 강의.mp4                     # 앞 5분만, 기본 모델 3종
  python whisper-bench.py 강의.mp4 --minutes 10
  python whisper-bench.py 강의.mp4 --models medium large-v3
  python whisper-bench.py 강의.mp4 --device cuda --compute int8_float16

영상을 주면 ffmpeg 으로 소리만 뽑아 쓴다 (없으면 음성 파일을 직접 주면 된다).
받아쓴 글은 파일로 남으니, 속도표만 보지 말고 **직접 읽어서** 쓸 만한지 판단할 것.
작은 모델은 한국어 전문용어를 통째로 지어내는 일이 잦다.
"""
import argparse, os, shutil, subprocess, sys, time, wave
from pathlib import Path

DEFAULT_MODELS = ["small", "medium", "large-v3-turbo"]


def audio_from(src: Path, minutes: float, out: Path) -> Path:
    """영상이든 음성이든 16kHz 모노 wav 로 맞춘다 (Whisper 가 어차피 이렇게 쓴다)"""
    if not shutil.which("ffmpeg"):
        sys.exit("ffmpeg 가 없습니다. 설치하거나, 이미 wav 인 파일을 주세요.")
    cmd = ["ffmpeg", "-y", "-v", "error", "-i", str(src)]
    if minutes:
        cmd += ["-t", str(int(minutes * 60))]
    cmd += ["-vn", "-ac", "1", "-ar", "16000", str(out)]
    subprocess.run(cmd, check=True)
    return out


def seconds_of(wav: Path) -> float:
    with wave.open(str(wav)) as w:
        return w.getnframes() / w.getframerate()


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("source", help="강의 영상 또는 음성 파일")
    p.add_argument("--minutes", type=float, default=5, help="앞에서 몇 분만 쓸지 (0 = 전체)")
    p.add_argument("--models", nargs="+", default=DEFAULT_MODELS)
    p.add_argument("--device", default="cpu", choices=["cpu", "cuda"])
    p.add_argument("--compute", default=None, help="기본: cpu 는 int8, cuda 는 int8_float16")
    p.add_argument("--threads", type=int, default=0, help="0 = 모든 코어")
    p.add_argument("--out", default="bench-out", help="받아쓴 글을 남길 폴더")
    a = p.parse_args()

    try:
        from faster_whisper import WhisperModel
    except ImportError:
        sys.exit("pip install faster-whisper 를 먼저 해 주세요.")

    out_dir = Path(a.out); out_dir.mkdir(exist_ok=True)
    wav = audio_from(Path(a.source), a.minutes, out_dir / "audio.wav")
    length = seconds_of(wav)
    compute = a.compute or ("int8_float16" if a.device == "cuda" else "int8")
    print(f"\n소리 {length / 60:.1f}분 · {a.device} · {compute}"
          f" · 코어 {a.threads or os.cpu_count()}\n")

    rows = []
    for name in a.models:
        try:
            t0 = time.perf_counter()
            model = WhisperModel(name, device=a.device, compute_type=compute,
                                 cpu_threads=a.threads or 0)
            load = time.perf_counter() - t0

            t0 = time.perf_counter()
            segments, info = model.transcribe(str(wav), language="ko", beam_size=5)
            text = "".join(s.text for s in segments)   # 여기서 실제로 돌아간다
            took = time.perf_counter() - t0
        except Exception as e:                          # 메모리 부족 등은 건너뛰고 계속
            print(f"  {name:<18} 실패: {str(e)[:70]}")
            rows.append((name, None, None, None))
            continue

        (out_dir / f"{name}.txt").write_text(text.strip(), encoding="utf-8")
        rows.append((name, load, took, length / took))
        print(f"  {name:<18} 불러오기 {load:5.1f}초 · 받아쓰기 {took:6.1f}초"
              f" · 실시간 대비 {length / took:4.1f}배")

    print(f"\n{'모델':<18}{'받아쓰기':>10}{'실시간 대비':>12}{'1시간 강의 예상':>16}")
    for name, load, took, rtf in rows:
        if took is None:
            print(f"{name:<18}{'실패':>10}"); continue
        print(f"{name:<18}{took:9.1f}초{rtf:11.1f}배{3600 / rtf / 60:14.0f}분")
    print(f"\n받아쓴 글: {out_dir}/  ← 속도만 보지 말고 열어서 읽어 보세요.")


if __name__ == "__main__":
    main()
