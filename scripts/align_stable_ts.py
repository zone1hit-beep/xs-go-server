import argparse
import sys
import json
import os
import subprocess
import requests

def download_audio(youtube_id):
    output_path = f"/tmp/{youtube_id}.m4a"
    if os.path.exists(output_path):
        print(f"Audio already exists at {output_path}")
        return output_path
    
    print(f"Downloading audio for {youtube_id}...")
    try:
        subprocess.run([
            "yt-dlp", "-f", "bestaudio[ext=m4a]/best", 
            "-o", output_path, 
            "--remote-components", "ejs:github",
            f"https://www.youtube.com/watch?v={youtube_id}"
        ], check=True)
    except subprocess.CalledProcessError as e:
        print(f"ERROR: yt-dlp failed to download {youtube_id}.")
        print("This is likely due to YouTube HTTP 403 Forbidden (IP block or bot protection).")
        sys.exit(1)
        
    return output_path

def run_stable_ts(audio_path):
    import stable_whisper
    print("Loading stable-ts model (base)...")
    model = stable_whisper.load_model('base')
    print("Running transcription & forced alignment...")
    result = model.transcribe(audio_path, language="ja")
    return result

def convert_to_json3(stable_ts_result):
    try:
        import MeCab
        import pykakasi
    except ImportError:
        print("ERROR: MeCab or pykakasi not installed. Run 'pip install mecab-python3 unidic-lite pykakasi'")
        sys.exit(1)

    kks = pykakasi.kakasi()
    tagger = MeCab.Tagger()

    def contains_kanji(text):
        return any('\u4e00' <= char <= '\u9faf' for char in text)

    def to_furigana_string(text):
        if not contains_kanji(text):
            return text
        result = kks.convert(text)
        out = ""
        for item in result:
            orig = item['orig']
            hira = item['hira']
            if contains_kanji(orig):
                out += f"[{orig}|{hira}]"
            else:
                out += orig
        return out

    events = []
    
    for segment in stable_ts_result.segments:
        start_ms = int(segment.start * 1000)
        end_ms = int(segment.end * 1000)
        
        # 1. Flatten all words in segment into characters and their timings
        segs = []
        for word in segment.words:
            word_text = word.word.strip()
            if not word_text:
                continue
            segs.append({
                "utf8": word_text,
                "start": int(word.start * 1000),
                "end": int(word.end * 1000)
            })
            
        if not segs:
            continue
            
        # Extract full sentence text
        text = "".join(s["utf8"] for s in segs)
        
        # 2. Parse full sentence with MeCab
        parsed = tagger.parse(text)
        mecab_words = []
        for line in parsed.split('\n'):
            if line == 'EOS' or line.strip() == '':
                continue
            mecab_words.append(line.split('\t')[0])
            
        # 3. Align segs to MeCab words
        grouped_segs = []
        seg_idx = 0
        seg_char_idx = 0
        
        for word in mecab_words:
            if seg_idx >= len(segs):
                break
            word_start_ms = segs[seg_idx]['start']
            word_end_ms = word_start_ms
            
            chars_to_match = list(word)
            while chars_to_match and seg_idx < len(segs):
                seg = segs[seg_idx]
                seg_text = seg["utf8"]
                
                while chars_to_match and seg_char_idx < len(seg_text):
                    if chars_to_match[0] == seg_text[seg_char_idx]:
                        chars_to_match.pop(0)
                        seg_char_idx += 1
                    else:
                        chars_to_match.pop(0)
                
                word_end_ms = seg['end']
                
                if seg_char_idx >= len(seg_text):
                    seg_idx += 1
                    seg_char_idx = 0

            furi_word = to_furigana_string(word)
            t_offset_ms = word_start_ms - start_ms
            t_offset_ms = max(0, t_offset_ms)
            
            grouped_segs.append({
                "utf8": furi_word,
                "tOffsetMs": t_offset_ms,
                "dDurationMs": max(0, word_end_ms - word_start_ms)
            })

        events.append({
            "tStartMs": start_ms,
            "dDurationMs": end_ms - start_ms,
            "segs": grouped_segs
        })
        
    return {"events": events}

def push_to_server(video_id, json3_data, backend_url, dry_run):
    url = f"{backend_url}/admin/videos/{video_id}/captions-json3"
    
    if dry_run:
        print(f"[DRY-RUN] Would push JSON3 to {url}")
        return
        
    print(f"Pushing JSON3 to {url}...")
    payload = {"json3": json3_data, "wordTimings": True, "furigana": "local"}
    
    try:
        resp = requests.post(
            url, 
            json=payload,
            headers={
                "Authorization": "Bearer bypass"
            }
        )
        if resp.status_code == 200:
            print("Successfully pushed!")
        else:
            print(f"Failed to push! Status: {resp.status_code}")
            print(resp.text)
    except Exception as e:
        print(f"Connection error: {e}")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Generate and upload word-level timestamps using stable-ts")
    parser.add_argument("video_id", help="Internal Video ID")
    parser.add_argument("youtube_id", help="YouTube Video ID")
    parser.add_argument("--output", help="Save JSON3 to local file path", default=None)
    parser.add_argument("--backend-url", help="Backend URL to upload the JSON3", default=None)
    parser.add_argument("--dry-run", action="store_true", help="Do not upload, just process")
    
    args = parser.parse_args()
    
    audio_path = download_audio(args.youtube_id)
    result = run_stable_ts(audio_path)
    json3_data = convert_to_json3(result)
    
    if args.output:
        with open(args.output, "w", encoding="utf-8") as f:
            json.dump(json3_data, f, ensure_ascii=False, indent=2)
        print(f"Saved local JSON3 to {args.output}")
        
    if args.backend_url:
        push_to_server(args.video_id, json3_data, args.backend_url, args.dry_run)
    else:
        print("No --backend-url provided. Skipping upload.")
