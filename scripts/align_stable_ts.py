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
    events = []
    
    for segment in stable_ts_result.segments:
        start_ms = int(segment.start * 1000)
        end_ms = int(segment.end * 1000)
        
        segs = []
        for word in segment.words:
            word_text = word.word.strip()
            if not word_text:
                continue
            t_offset_ms = int(word.start * 1000) - start_ms
            t_offset_ms = max(0, t_offset_ms)
            segs.append({
                "utf8": word_text,
                "tOffsetMs": t_offset_ms
            })
            
        if not segs:
            continue
            
        events.append({
            "tStartMs": start_ms,
            "dDurationMs": end_ms - start_ms,
            "segs": segs
        })
        
    return {"events": events}

def push_to_server(video_id, json3_data, backend_url, dry_run):
    url = f"{backend_url}/admin/videos/{video_id}/captions-json3"
    
    if dry_run:
        print(f"[DRY-RUN] Would push JSON3 to {url}")
        return
        
    print(f"Pushing JSON3 to {url}...")
    payload = {"json3": json3_data}
    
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
