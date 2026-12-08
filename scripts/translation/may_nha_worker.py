#!/usr/bin/env python3
"""Worker MÁY NHÀ — hút nguồn (caption nhanh) và bóc tiếng (ASR chậm).

Mô hình vận hành sếp đặt 31/8: *sếp chỉ ADD YOUTUBE URL*. Fly bị YouTube chặn
thì việc nằm chờ; Mac bật lên là worker tự online, hút liên tục tới khi hết
backlog rồi ngủ. Mac tắt thì việc GIỮ NGUYÊN (hạn thuê tự hết), Mac bật lại thì
tự tiếp tục. Sếp không phải mở Terminal, không phải bấm retry.

Hai hàng TÁCH NHAU:
  CAPTION — vài giây/video. Hút cạn trước.
  ASR     — vài phút/video. Chỉ chạy khi hàng caption đã rỗng, để một video dài
            không chặn cả loạt video lấy caption nhanh.

Ranh giới quyền: CHỈ token worker. Không token admin, không chạm DB, không SFTP.

    python3 scripts/may_nha_worker.py            # chạy mãi
    python3 scripts/may_nha_worker.py --mot-vong # một vòng rồi thoát (để test)
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from may_nha_asr import doc_ngon_ngu, kiem_ket_qua, sang_json3  # noqa: E402
from phan_loai_nguon import CAPTION, phan_loai  # noqa: E402

MAY_CHU = os.environ.get('XSGO_SERVER_URL', 'https://xs-go-server.fly.dev')
TOKEN = os.environ.get('XSGO_WORKER_TOKEN', '')
MODEL = os.path.expanduser(os.environ.get(
    'XSGO_WHISPER_MODEL', '~/.xsgo_worker/models/ggml-large-v3-turbo-q5_0.bin'))

# Ngủ khi hết việc. Đủ ngắn để sếp thêm link xong là thấy chạy, đủ dài để không
# quấy máy chủ khi backlog rỗng cả đêm.
NGU_RONG = int(os.environ.get('XSGO_NGU_RONG', '60'))
NGU_LOI = 30                    # mất mạng: chờ rồi thử lại, KHÔNG chết
THUE_CAPTION, THUE_ASR = 600, 3600
NHIP_GIAY = 60


def _may_id() -> str:
    """Tên máy ổn định qua các lần khởi động — để nhận ra ai đang giữ việc."""
    d = os.path.expanduser('~/.xsgo_worker/worker_id')
    if os.path.exists(d):
        return open(d, encoding='utf-8').read().strip()
    v = f'{socket.gethostname().split(".")[0]}-{os.getpid()}'
    os.makedirs(os.path.dirname(d), exist_ok=True)
    open(d, 'w', encoding='utf-8').write(v)
    return v


TOI = _may_id()

# Hợp đồng HTTP nằm ở worker_hop_dong.py — DÙNG CHUNG với worker furigana.
# Hai bản logic thử-lại riêng chính là cách lỗi 6/9 nhân đôi: cả hai cùng gộp
# mọi hỏng thành "mất mạng" và cùng lùi cố định 30 s.
from worker_hop_dong import (                                   # noqa: E402
    CHO_THEO_LOP, DAP_SAI, LOI_AUTH, LOI_KHACH, MANG_TAM, MAY_CHU_TAM,
    QUA_NHANH, RONG, THAN_HONG, TRUONG_BAT_BUOC, VIEC, cho_lai, hop_le_viec,
    phan_loai_dap, vi_sao_mang)

__all__ = ['CHO_THEO_LOP', 'DAP_SAI', 'LOI_AUTH', 'LOI_KHACH', 'MANG_TAM',
           'MAY_CHU_TAM', 'QUA_NHANH', 'RONG', 'THAN_HONG', 'TRUONG_BAT_BUOC',
           'VIEC', 'cho_lai', 'hop_le_viec', 'phan_loai_dap', 'vi_sao_mang']


# Nộp phụ đề của một video DÀI mất lâu hơn nhiều một lượt gọi thường: máy chủ
# còn ngắt câu theo nhịp đọc, tính Stable-ID và vân nguồn cho hàng trăm câu.
CHO_THUONG, CHO_NOP = 120, 900


def _api(duong: str, method: str = 'GET', than: dict | None = None,
         cho: int | None = None):
    """Gọi máy chủ. Trả `(mã, dữ liệu)`. KHÔNG ném.

    Mã 0 = không tới được máy chủ, và `dữ liệu` khi đó là LÝ DO đọc được —
    "DNS không phân giải được" khác "TLS đứt" khác "quá hạn chờ". Bản trước
    gộp cả ba thành mã 0 không lý do, nên nhật ký chỉ biết nói "mất mạng".
    """
    r = urllib.request.Request(
        MAY_CHU + duong,
        data=json.dumps(than).encode() if than is not None else None,
        method=method,
        headers={'x-worker-token': TOKEN, 'content-type': 'application/json'})
    try:
        with urllib.request.urlopen(r, timeout=cho or CHO_THUONG) as f:
            raw = f.read()
            if not raw:
                return f.status, None
            try:
                return f.status, json.loads(raw)
            except ValueError:
                # Máy chủ ĐÃ trả lời, chỉ là thân không đọc được. KHÔNG phải
                # lỗi mạng — để nó rơi vào nhánh mạng là lại nói sai chuyện.
                return f.status, THAN_HONG
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b'{}')
        except Exception:                                    # noqa: BLE001
            return e.code, None
    except urllib.error.URLError as e:
        return 0, vi_sao_mang(e.reason)
    except socket.timeout:
        return 0, 'quá hạn chờ'
    except Exception as e:                                   # noqa: BLE001
        return 0, f'{type(e).__name__}'


# ---- Quan sát được ------------------------------------------------------------
#
# ZT-04 trượt một phần vì không ai nói được worker đang ở đâu: nhật ký chỉ có
# "mất mạng" lặp lại. Tệp trạng thái này để Guardian và lần chứng nhận sau đọc
# được sự thật thay vì đoán từ log.
TEP_TRANG_THAI = os.path.expanduser(
    os.environ.get('XSGO_MAY_NHA_TRANG_THAI', '~/.xsgo_worker/may_nha_status.json'))


def ghi_trang_thai(**moi) -> dict:
    """Cập nhật tệp trạng thái. Không bao giờ ném — quan sát không được làm
    hỏng việc chính."""
    try:
        cu = {}
        if os.path.exists(TEP_TRANG_THAI):
            with open(TEP_TRANG_THAI, encoding='utf-8') as f:
                cu = json.load(f)
    except Exception:                                        # noqa: BLE001
        cu = {}
    gio = time.strftime('%Y-%m-%dT%H:%M:%S%z')
    lop = moi.get('lop')
    d = dict(cu)
    d.update({k: v for k, v in moi.items() if v is not None})
    d['workerId'] = TOI
    d['luc'] = gio
    if lop is not None:
        d['lop_hien_tai'] = lop
        if lop in (VIEC, RONG):
            d['hoi_thanh_cong_cuoi'] = gio
            d['hong_lien_tiep'] = 0
            d['cho_lai_giay'] = 0
            if lop == VIEC:
                d['viec_thanh_cong_cuoi'] = gio
        else:
            d['hong_lien_tiep'] = int(cu.get('hong_lien_tiep', 0)) + 1
            d['cho_lai_giay'] = cho_lai(lop, d['hong_lien_tiep'])
    try:
        os.makedirs(os.path.dirname(TEP_TRANG_THAI), exist_ok=True)
        tam = TEP_TRANG_THAI + '.tmp'
        with open(tam, 'w', encoding='utf-8') as f:
            json.dump(d, f, ensure_ascii=False, indent=1)
        os.replace(tam, TEP_TRANG_THAI)                      # ghi nguyên tử
    except Exception:                                        # noqa: BLE001
        pass
    return d


class NhipTim:
    """Giữ hạn thuê trong lúc làm việc dài. Dừng đúng cách khi xong."""

    def __init__(self, vid: int, giay: int):
        self.vid, self.giay, self._thoi = vid, giay, threading.Event()
        self._t = threading.Thread(target=self._chay, daemon=True)

    def _chay(self):
        while not self._thoi.wait(NHIP_GIAY):
            _api(f'/worker/source/{self.vid}/heartbeat', 'POST',
                 {'workerId': TOI, 'leaseSeconds': self.giay})

    def __enter__(self):
        self._t.start()
        return self

    def __exit__(self, *a):
        self._thoi.set()


def _chay(cmd: list[str], giay: int) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, timeout=giay)


# ---- chặng CAPTION (nhanh) --------------------------------------------------

def lam_caption(v: dict) -> str:
    vid, yt = v['videoId'], v['youtubeId']
    with tempfile.TemporaryDirectory(prefix='xsgo_cap_') as d:
        r = _chay(['yt-dlp', '--skip-download', '--write-subs',
                   '--write-auto-subs', '--sub-langs', 'ja',
                   '--sub-format', 'json3', '--no-playlist', '--no-warnings',
                   '--quiet', '-o', f'{d}/s',
                   f'https://www.youtube.com/watch?v={yt}'], 300)
        tep = [f for f in os.listdir(d) if f.endswith('.json3')]
        if tep:
            with open(os.path.join(d, tep[0]), encoding='utf-8') as f:
                data = json.load(f)
            ma, _ = _api(f'/admin/videos/{vid}/captions-json3', 'POST',
                         {'json3': data, 'furigana': 'local',
                          'translate': 'none'}, cho=CHO_NOP)
            if ma == 200:
                return f'CAPTION XONG ({len(data.get("events") or [])} sự kiện)'
            return f'NOP_TU_CHOI {ma}'
        loi = (r.stderr or '').strip() or f'yt-dlp exit {r.returncode}'

    # Không có caption ja ⇒ KẾT LUẬN HỮU HẠN, không "thử lại sau" vô hạn.
    try:
        that, tu, meta = kham_track(yt)
    except Exception as e:                                   # noqa: BLE001
        _api(f'/worker/source/{vid}/release', 'POST', {'workerId': TOI})
        return f'THU_LAI_SAU: không khám được track ({str(e)[:40]})'
    kl, vi_sao = phan_loai(that, tu, meta)
    if kl == CAPTION:
        _api(f'/worker/source/{vid}/release', 'POST', {'workerId': TOI})
        return f'THU_LAI_SAU: {loi[:50]} (có track ja, lỗi nhất thời)'
    _api(f'/worker/source/{vid}/phan-loai', 'POST',
         {'ketLuan': kl, 'lyDo': vi_sao[:300]})
    return f'{kl}: {vi_sao[:70]}'


def kham_track(yt_id: str) -> tuple[list[str], list[str], str | None]:
    """Liệt kê track + ngôn ngữ. Dùng chung một bản với source_worker."""
    from source_worker import kham_track as k
    return k(yt_id)


# ---- chặng ASR (chậm) -------------------------------------------------------

def lam_asr(v: dict) -> str:
    vid, yt = v['videoId'], v['youtubeId']
    if not os.path.exists(MODEL):
        _api(f'/worker/source/{vid}/release', 'POST', {'workerId': TOI})
        return f'THIEU_MODEL: {MODEL}'
    with tempfile.TemporaryDirectory(prefix='xsgo_asr_') as d:
        a = _chay(['yt-dlp', '-f', 'bestaudio/140/251/best', '--no-playlist',
                   '--no-warnings', '--quiet', '-o', f'{d}/a.%(ext)s',
                   f'https://www.youtube.com/watch?v={yt}'], 1800)
        am = [f for f in os.listdir(d) if f.startswith('a.')]
        if not am:
            _api(f'/worker/source/{vid}/release', 'POST', {'workerId': TOI})
            return f'THU_LAI_SAU: không tải được âm thanh ({(a.stderr or "")[:50]})'
        wav = os.path.join(d, 'x.wav')
        _chay(['ffmpeg', '-nostdin', '-loglevel', 'error', '-i',
               os.path.join(d, am[0]), '-ar', '16000', '-ac', '1',
               '-c:a', 'pcm_s16le', wav, '-y'], 1800)
        if not os.path.exists(wav):
            _api(f'/worker/source/{vid}/release', 'POST', {'workerId': TOI})
            return 'THU_LAI_SAU: ffmpeg không đổi được sang wav'
        giay = os.path.getsize(wav) / 32000.0          # 16kHz mono 16-bit

        # `-l auto`: whisper TỰ nhận ngôn ngữ. Ép `ja` thì nó luôn trả về ja và
        # ta mất chính cái bằng chứng cần để loại video không phải tiếng Nhật.
        w = _chay(['whisper-cli', '-m', MODEL, '-l', 'auto', '-t',
                   str(max(4, (os.cpu_count() or 8) - 2)),
                   '-oj', '-of', os.path.join(d, 'out'), wav], 7200)
        tieng, tin = doc_ngon_ngu(w.stderr or '')
        jf = os.path.join(d, 'out.json')
        doan = (json.load(open(jf, encoding='utf-8')).get('transcription') or []
                if os.path.exists(jf) else [])

        dat, ly = kiem_ket_qua(doan, tieng, tin, giay)
        if not dat:
            if 'NON_JAPANESE_SOURCE' in ly:
                _api(f'/worker/source/{vid}/phan-loai', 'POST',
                     {'ketLuan': 'SOURCE_PERMANENT', 'lyDo': ly[:300]})
                return f'SOURCE_PERMANENT: {ly[:70]}'
            _api(f'/worker/source/{vid}/release', 'POST', {'workerId': TOI})
            return f'ASR_TRUOT: {ly[:70]}'

        ma, _ = _api(f'/admin/videos/{vid}/captions-json3', 'POST',
                     {'json3': sang_json3(doan), 'furigana': 'local',
                      'translate': 'none'}, cho=CHO_NOP)
        # Thư mục tạm (âm thanh + wav) tự xoá khi ra khỏi `with` — §4.
        if ma == 200:
            return f'ASR XONG · {ly}'
        _api(f'/worker/source/{vid}/release', 'POST', {'workerId': TOI})
        return f'NOP_TU_CHOI {ma}'


# ---- vòng chính -------------------------------------------------------------

def mot_viec() -> str | None:
    """Làm ĐÚNG một việc. Trả mô tả, hoặc None nếu hai hàng đều rỗng.

    Caption trước, ASR sau — và chỉ hỏi ASR khi caption đã rỗng.
    """
    for loai, thue, lam in (('CAPTION', THUE_CAPTION, lam_caption),
                            ('ASR', THUE_ASR, lam_asr)):
        ma, v = _api('/worker/source/claim', 'POST',
                     {'workerId': TOI, 'loai': loai, 'leaseSeconds': thue})
        lop, chi_tiet = phan_loai_dap(ma, v)
        ghi_trang_thai(lop=lop, ma=ma, chi_tiet=chi_tiet,
                       duong='/worker/source/claim')
        if lop == RONG:
            continue
        if lop != VIEC:
            # KHÔNG chạm v[...] ở đây. Đây đúng là chỗ bản trước ném KeyError.
            return f'{lop}: {chi_tiet}' if chi_tiet else lop
        _api('/worker/home/heartbeat', 'POST',
             {'workerId': TOI, 'trangThai': 'BUSY',
              'ghiChu': f'{loai} video {v["videoId"]}'})
        with NhipTim(v['videoId'], thue):
            try:
                return f'[{loai}] {v["videoId"]} → {lam(v)}'
            except Exception as e:                           # noqa: BLE001
                # Worker KHÔNG được chết vì một video. Trả việc, đi tiếp.
                _api(f'/worker/source/{v["videoId"]}/release', 'POST',
                     {'workerId': TOI})
                return f'[{loai}] {v["videoId"]} → LOI: {str(e)[:70]}'
    return None


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--mot-vong', action='store_true')
    a = ap.parse_args()
    if not TOKEN:
        print('THIẾU XSGO_WORKER_TOKEN'); return 2
    for c in ('yt-dlp', 'ffmpeg'):
        if not shutil.which(c):
            print(f'THIẾU {c}'); return 2
    print(f'máy nhà: {TOI} → {MAY_CHU}')
    while True:
        try:
            ra = mot_viec()
        except KeyboardInterrupt:
            _api('/worker/home/heartbeat', 'POST',
                 {'workerId': TOI, 'trangThai': 'OFFLINE', 'ghiChu': 'dừng tay'})
            print('dừng.'); return 0
        # Mọi lớp hỏng đều đi qua đây với TÊN THẬT của nó và giãn cách
        # riêng. Bản trước in "mất mạng" cho mọi thứ, kể cả khi /health trả
        # 200 — nhật ký nói sai chuyện thì người đọc đi sửa nhầm nơi.
        if ra and ra.split(':')[0] in CHO_THEO_LOP:
            lop = ra.split(':')[0]
            tt = ghi_trang_thai()
            cho = tt.get('cho_lai_giay') or cho_lai(lop, 1)
            print(f'  {ra} — chờ {cho}s (hỏng liên tiếp '
                  f'{tt.get("hong_lien_tiep", 1)})', flush=True)
            if a.mot_vong:
                return 1
            time.sleep(cho); continue
        if ra is None:
            ghi_trang_thai(lop=RONG, ma=204, chi_tiet='')
            _api('/worker/home/heartbeat', 'POST',
                 {'workerId': TOI, 'trangThai': 'IDLE', 'ghiChu': 'hết việc'})
            if a.mot_vong:
                print('  hàng chờ rỗng'); return 0
            time.sleep(NGU_RONG); continue
        print(f'  {ra}', flush=True)
        if a.mot_vong:
            return 0


if __name__ == '__main__':
    raise SystemExit(main())
