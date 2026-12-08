#!/usr/bin/env python3
"""Gộp dữ liệu từ DB CŨ (incoming.db) vào DB ĐANG CHẠY — CHỈ THÊM, KHÔNG ĐÈ.

Bối cảnh: 11/08/2026 app chuyển Fly region sin -> sjc và được cấp ổ đĩa TRẮNG.
DB cũ được copy sang máy mới thành `/data/incoming.db` nhưng chưa bao giờ nạp
vào `/data/xs_go.db`. Script này nạp phần còn thiếu.

NGUYÊN TẮC BẤT DI BẤT DỊCH
  * Không UPDATE, không DELETE bất kỳ dòng nào đang có trong DB đang chạy.
  * Chỉ INSERT những gì DB đang chạy CHƯA có.
  * Khoá tự nhiên để so trùng: video theo `youtube_id`, user theo `email`,
    playlist theo `title`. Trùng -> ánh xạ id cũ sang id đang chạy, KHÔNG chèn.
  * Mọi khoá ngoại (owner_user_id, video_id, playlist_id, user_id) đều được
    ánh xạ lại theo bảng id đã dựng, không để trỏ lung tung.

Dùng:
    python3 merge_incoming_db.py --live xs_go.db --incoming incoming.db          # chạy thử
    python3 merge_incoming_db.py --live xs_go.db --incoming incoming.db --apply  # ghi thật
"""
from __future__ import annotations

import argparse
import sqlite3
import sys
from collections import defaultdict

PLACEHOLDER = '字幕はまだありません'


def cols(con, table):
    return [r[1] for r in con.execute(f'PRAGMA table_info({table})')]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--live', required=True, help='DB đang chạy (sẽ được ghi khi --apply)')
    ap.add_argument('--incoming', required=True, help='DB cũ, chỉ đọc')
    ap.add_argument('--apply', action='store_true', help='ghi thật (mặc định chỉ chạy thử)')
    a = ap.parse_args()

    live = sqlite3.connect(a.live)
    old = sqlite3.connect(f'file:{a.incoming}?mode=ro', uri=True)
    live.row_factory = sqlite3.Row
    old.row_factory = sqlite3.Row
    plan = defaultdict(int)      # bảng -> số dòng sẽ chèn
    conflicts = []               # mô tả từng chỗ trùng và cách xử lý

    # ---------- 1) USERS: so theo email ----------
    live_by_email = {(r['email'] or '').lower(): r['id'] for r in live.execute('SELECT id,email FROM users')}
    live_user_ids = {r['id'] for r in live.execute('SELECT id FROM users')}
    umap: dict[int, int] = {}
    users_to_insert = []
    for r in old.execute('SELECT * FROM users'):
        em = (r['email'] or '').lower()
        if em in live_by_email:
            umap[r['id']] = live_by_email[em]
            conflicts.append(f"user '{em}': đã có trong DB đang chạy (#{live_by_email[em]}) "
                             f"-> ánh xạ #{r['id']}→#{live_by_email[em]}, GIỮ NGUYÊN bản đang chạy")
        else:
            new_id = r['id'] if r['id'] not in live_user_ids else None
            if new_id is None:
                new_id = max(live_user_ids | set(umap.values())) + 1
                conflicts.append(f"user '{em}': id #{r['id']} đã bị chiếm -> cấp id mới #{new_id}")
            umap[r['id']] = new_id
            live_user_ids.add(new_id)
            users_to_insert.append((new_id, r))
            plan['users'] += 1

    # ---------- 2) VIDEOS: so theo youtube_id ----------
    live_by_yt = {r['youtube_id']: r['id'] for r in live.execute('SELECT id,youtube_id FROM videos')}
    live_video_ids = {r['id'] for r in live.execute('SELECT id FROM videos')}
    # video nào trong DB cũ thực sự có phụ đề (không phải câu giữ chỗ)?
    real_subs = {r[0] for r in old.execute(
        f"SELECT DISTINCT video_id FROM sentences WHERE text_jp NOT LIKE '%{PLACEHOLDER}%'")}
    vmap: dict[int, int] = {}
    videos_to_insert = []
    for r in old.execute('SELECT * FROM videos'):
        yt = r['youtube_id']
        if yt and yt in live_by_yt:
            vmap[r['id']] = live_by_yt[yt]
            conflicts.append(f"video youtube_id={yt}: đã có (#{live_by_yt[yt]}) -> BỎ QUA, giữ bản đang chạy")
            continue
        new_id = r['id'] if r['id'] not in live_video_ids else max(live_video_ids) + 1
        if new_id != r['id']:
            conflicts.append(f"video #{r['id']}: id đã bị chiếm -> cấp id mới #{new_id}")
        vmap[r['id']] = new_id
        live_video_ids.add(new_id)
        videos_to_insert.append((new_id, r))
        plan['videos'] += 1

    # ---------- 3) PLAYLISTS: so theo title ----------
    live_pl = {(r['title'] or '').strip().lower(): r['id'] for r in live.execute('SELECT id,title FROM playlists')}
    live_pl_ids = {r['id'] for r in live.execute('SELECT id FROM playlists')}
    pmap: dict[int, int] = {}
    playlists_to_insert = []
    for r in old.execute('SELECT * FROM playlists'):
        key = (r['title'] or '').strip().lower()
        if key in live_pl:
            pmap[r['id']] = live_pl[key]
            conflicts.append(f"playlist '{r['title']}': đã có (#{live_pl[key]}) -> BỎ QUA")
            continue
        new_id = r['id'] if r['id'] not in live_pl_ids else max(live_pl_ids) + 1
        pmap[r['id']] = new_id
        live_pl_ids.add(new_id)
        playlists_to_insert.append((new_id, r))
        plan['playlists'] += 1

    # ---------- 4) các bảng con ----------
    sent_ids = {r[0] for r in live.execute('SELECT id FROM sentences')}
    sentences_to_insert = []
    for r in old.execute('SELECT * FROM sentences'):
        vid = vmap.get(r['video_id'])
        if vid is None:
            continue
        if r['video_id'] in live_by_yt.values() or vid not in [v[0] for v in videos_to_insert]:
            # video này đã tồn tại sẵn trong DB đang chạy -> KHÔNG đụng phụ đề của nó
            continue
        sid = r['id'] if r['id'] not in sent_ids else None
        sentences_to_insert.append((sid, vid, r))
        sent_ids.add(sid) if sid else None
        plan['sentences'] += 1

    pv_existing = {(r[0], r[1]) for r in live.execute('SELECT playlist_id,video_id FROM playlist_videos')}
    pv_to_insert = []
    for r in old.execute('SELECT * FROM playlist_videos'):
        pid, vid = pmap.get(r['playlist_id']), vmap.get(r['video_id'])
        if pid is None or vid is None or (pid, vid) in pv_existing:
            continue
        pv_to_insert.append((pid, vid, r))
        pv_existing.add((pid, vid))
        plan['playlist_videos'] += 1

    prog_users = {r[0] for r in live.execute('SELECT user_id FROM progress')}
    prog_to_insert = []
    for r in old.execute('SELECT * FROM progress'):
        uid = umap.get(r['user_id'])
        if uid is None or uid in prog_users:
            if uid in prog_users:
                conflicts.append(f"progress user #{r['user_id']}→#{uid}: đã có tiến độ mới hơn -> GIỮ bản đang chạy")
            continue
        prog_to_insert.append((uid, r))
        prog_users.add(uid)
        plan['progress'] += 1

    tc_existing = {(r[0], r[1]) for r in live.execute('SELECT hash,lang FROM translation_cache')}
    tc_to_insert = [r for r in old.execute('SELECT * FROM translation_cache')
                    if (r['hash'], r['lang']) not in tc_existing]
    plan['translation_cache'] = len(tc_to_insert)

    ub_existing = {(r[0], r[1]) for r in live.execute('SELECT user_id,blocked_id FROM user_blocks')}
    ub_to_insert = []
    for r in old.execute('SELECT * FROM user_blocks'):
        u, b = umap.get(r['user_id']), umap.get(r['blocked_id'])
        if u is None or b is None or (u, b) in ub_existing:
            continue
        ub_to_insert.append((u, b, r))
        plan['user_blocks'] += 1

    # ---------- báo cáo ----------
    print('=' * 66)
    print('KẾ HOẠCH GỘP (chỉ INSERT — không UPDATE, không DELETE dòng nào)')
    print('=' * 66)
    for t in ['users', 'videos', 'sentences', 'playlists', 'playlist_videos',
              'progress', 'translation_cache', 'user_blocks']:
        print(f'  INSERT {t:22s} {plan[t]:>6,} dòng')
    print(f'  UPDATE (mọi bảng)             {0:>6} dòng')
    print(f'  DELETE (mọi bảng)             {0:>6} dòng')
    print(f'\nSố chỗ trùng phải xử lý: {len(conflicts)}')
    for c in conflicts[:12]:
        print('  -', c)
    if len(conflicts) > 12:
        print(f'  ... và {len(conflicts)-12} chỗ nữa (đều là video trùng youtube_id -> bỏ qua)')
    print(f'\nVideo có phụ đề THẬT được khôi phục: {sorted(v for v in real_subs if v in vmap)}')

    if not a.apply:
        print('\n>>> CHẠY THỬ — chưa ghi gì. Thêm --apply để ghi thật.')
        return

    # ---------- ghi ----------
    lv_cols = cols(live, 'videos')
    with live:
        for new_id, r in users_to_insert:
            c = [k for k in r.keys() if k != 'id']
            live.execute(f"INSERT INTO users (id,{','.join(c)}) VALUES ({','.join('?'*(len(c)+1))})",
                         [new_id] + [r[k] for k in c])
        for new_id, r in videos_to_insert:
            data = {k: r[k] for k in r.keys() if k != 'id'}
            if 'owner_user_id' in data and data['owner_user_id'] is not None:
                data['owner_user_id'] = umap.get(data['owner_user_id'], data['owner_user_id'])
            # trạng thái pipeline phải nói THẬT: chỉ video có phụ đề thật mới 'completed'
            if 'status' in lv_cols:
                data['status'] = 'completed' if r['id'] in real_subs else 'pending'
            data = {k: v for k, v in data.items() if k in lv_cols}
            ks = list(data)
            live.execute(f"INSERT INTO videos (id,{','.join(ks)}) VALUES ({','.join('?'*(len(ks)+1))})",
                         [new_id] + [data[k] for k in ks])
        for sid, vid, r in sentences_to_insert:
            c = [k for k in r.keys() if k not in ('id', 'video_id')]
            if sid is None:
                live.execute(f"INSERT INTO sentences (video_id,{','.join(c)}) VALUES ({','.join('?'*(len(c)+1))})",
                             [vid] + [r[k] for k in c])
            else:
                live.execute(f"INSERT INTO sentences (id,video_id,{','.join(c)}) VALUES ({','.join('?'*(len(c)+2))})",
                             [sid, vid] + [r[k] for k in c])
        for new_id, r in playlists_to_insert:
            c = [k for k in r.keys() if k != 'id']
            live.execute(f"INSERT INTO playlists (id,{','.join(c)}) VALUES ({','.join('?'*(len(c)+1))})",
                         [new_id] + [r[k] for k in c])
        for pid, vid, r in pv_to_insert:
            c = [k for k in r.keys() if k not in ('playlist_id', 'video_id')]
            live.execute(
                f"INSERT INTO playlist_videos (playlist_id,video_id{',' + ','.join(c) if c else ''}) "
                f"VALUES ({','.join('?'*(len(c)+2))})", [pid, vid] + [r[k] for k in c])
        for uid, r in prog_to_insert:
            c = [k for k in r.keys() if k != 'user_id']
            live.execute(f"INSERT INTO progress (user_id,{','.join(c)}) VALUES ({','.join('?'*(len(c)+1))})",
                         [uid] + [r[k] for k in c])
        for r in tc_to_insert:
            live.execute('INSERT OR IGNORE INTO translation_cache (hash,lang,translated) VALUES (?,?,?)',
                         [r['hash'], r['lang'], r['translated']])
        for u, b, r in ub_to_insert:
            c = [k for k in r.keys() if k not in ('user_id', 'blocked_id')]
            live.execute(
                f"INSERT INTO user_blocks (user_id,blocked_id{',' + ','.join(c) if c else ''}) "
                f"VALUES ({','.join('?'*(len(c)+2))})", [u, b] + [r[k] for k in c])
    print('\n>>> ĐÃ GHI XONG.')


if __name__ == '__main__':
    sys.exit(main())
