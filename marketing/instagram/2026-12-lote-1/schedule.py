"""Schedules the approved batch through Farol's publication API.

  python3 schedule.py            # dry run: validates and prints, sends nothing
  FAROL_TOKEN=... python3 schedule.py --send 1 2 3 4 5

Refuses to send anything whose image or caption differs from what was approved
(approved.json), and refuses post 6 without --claude-tested.
"""
import base64, hashlib, json, os, re, sys, urllib.request
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
API = "https://farol.peixotolabs.com/api/v1/publicacoes"
# Lisbon is UTC+0 in winter, so 17:00 Lisbon is 17:00Z.
POSTS = {
    1: ("2026-12-28T17:00:00Z", {
        "1a": "The meeting's over. Who said they'd do what?",
        "1b": "See who said what. The Ata iPhone app showing a transcript with a name on each line.",
        "1c": "Get the key points. Summaries need a device with Apple Intelligence. The app showing a meeting summary.",
        "1d": "You talk. Ata writes it up. For iPhone and Mac. 300 free minutes a month on each, no account needed. iPhone with iOS 26. Apple Silicon Mac with macOS 14.2 or later. Link in bio."}),
    2: ("2026-12-30T17:00:00Z", {"2": "No bot joins your call. It records your mic and your Mac's own audio. The Ata menu recording a Zoom call. Zoom, Teams, Meet and others. Always ask before you record."}),
    3: ("2027-01-02T17:00:00Z", {"3": "You already own the recorder. Tap record, lock the screen, put your iPhone on the table. The Ata record screen."}),
    4: ("2027-01-05T17:00:00Z", {"6": "Before you hit record, say this: Mind if I record this for my notes? I won't share the audio with anyone. It takes ten seconds. If anyone says no, don't record."}),
    5: ("2027-01-07T17:00:00Z", {"5": "300 free minutes a month. That's five hours of meetings, every month. iPhone and Mac are counted separately. Need more? Ata Pro is $6.99 a month or $44.99 a year in the US."}),
    6: ("2027-01-09T17:00:00Z", {"4": "Ask Claude what was said. An example question and answer about a made-up meeting. Connect it in Settings on Ata for Mac."}),
}
text = open(f"{HERE}/CAPTIONS.md").read()
captions = {int(n): body.strip() for n, body in re.findall(r"^## (\d)\. [^\n]*\n(.*?)(?=^## |\Z)", text, re.S | re.M)}

def digest(n):
    h = hashlib.sha256(captions[n].encode())
    for k in POSTS[n][1]:
        h.update(open(f"{HERE}/ata-{k}.jpg", "rb").read())
    return h.hexdigest()

def payload(n):
    when, media = POSTS[n]
    return {"idempotency_key": f"ata-ig-lote1-{n}", "platforms": ["instagram"],
            "format": "carousel" if len(media) > 1 else "post", "caption": {"instagram": captions[n]},
            "media": [{"data": base64.b64encode(open(f"{HERE}/ata-{k}.jpg", "rb").read()).decode(), "alt": alt}
                      for k, alt in media.items()], "scheduled_at": when}

if __name__ == "__main__":
    args = sys.argv[1:]
    if args == ["--record-approval"]:
        json.dump({"by": "owner", "date": "2026-12-23", "sha256": {n: digest(n) for n in POSTS}},
                  open(f"{HERE}/approved.json", "w"), indent=2)
        sys.exit()
    approved = json.load(open(f"{HERE}/approved.json"))["sha256"]
    send = "--send" in args
    chosen = [int(a) for a in args if a.isdigit()] or ([] if send else list(POSTS))
    if send and not chosen:
        sys.exit("name the posts to send")
    if send and 6 in chosen and "--claude-tested" not in args:
        sys.exit("post 6 waits for the real test with Claude")
    for n in chosen:
        assert digest(n) == approved[str(n)], f"post {n} changed since it was approved"
        p = payload(n); body = json.dumps(p).encode()
        assert len(p["caption"]["instagram"]) <= 2200 and len(body) < 24e6
        assert all(0 < len(m["alt"]) <= 1000 for m in p["media"])
        print(n, p["scheduled_at"], p["format"], len(p["media"]), "img", f"{len(body)/1e6:.1f} MB |", captions[n].split("\n")[0])
        if send:
            assert datetime.fromisoformat(p["scheduled_at"].replace("Z", "+00:00")) > datetime.now(timezone.utc), "date has passed"
            r = urllib.request.Request(API, body, {"Authorization": f"Bearer {os.environ['FAROL_TOKEN']}",
                "Content-Type": "application/json", "User-Agent": "Ata-Social/1.0"})
            print("  ", {k: v for k, v in json.load(urllib.request.urlopen(r, timeout=60)).items() if k in ("id", "state", "waiting_reason", "error")})
