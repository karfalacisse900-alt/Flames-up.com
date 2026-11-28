"""Read-only sample data for the store review simulator. Never writes to Captro."""
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit
import json
import ssl
import sys

root = Path(__file__).parent
now = datetime.now(timezone.utc)
def ago(minutes):
    return (now - timedelta(minutes=minutes)).isoformat(timespec="seconds").replace("+00:00", "Z")

def uid(n):
    return f"239fc311-20e6-4100-9000-{n:012d}"

host = "https://localhost:18443"
authors = [
    dict(id=uid(1), name="June Park", username="junewalks"),
    dict(id=uid(2), name="Nico Reyes", username="nicomakes"),
    dict(id=uid(3), name="Liv Sun", username="livsun"),
]
def post(n, author, caption, picture, width, height):
    url = host + "/assets/" + picture
    return dict(id=uid(n), userId=author["id"], userUsername=author["username"],
                userFullName=author["name"], caption=caption, content=caption,
                image=url, images=[url], feedMediaUrls=[url], thumbnailUrls=[url], mediaTypes=["image"],
                mediaDimensions=[dict(width=width, height=height)], postType="general",
                creationIntent="post", visibility="public", createdAt=ago(n * 3))
posts = [post(10, authors[0], "A quiet start to Saturday.", "coffee.png", 600, 400),
         post(11, authors[1], "Finished this print today. Three colors and a windowsill.", "still-life.jpg", 900, 1100)]
old=post(10,authors[0],"Portrait study","portrait.jpg",540,960)
old["mediaDimensions"][0]["framing"]=dict(version=2,sourceAspectRatio=0.5625,displayAspectRatio=0.5625,cropX=0.5,cropY=0.5)
clip=post(12,authors[1],"Portrait in motion","portrait.mp4",540,960)
clip["mediaTypes"]=["video"]
clip["thumbnailUrls"]=[host+"/assets/portrait.jpg"]
clip["posterUrls"]=clip["thumbnailUrls"]
clip["mediaDimensions"][0].update(mediaType="video",framing=dict(version=1,sourceAspectRatio=0.5625,displayAspectRatio=0.8,cropX=0.5,cropY=1.0))
posts=[old,clip,*posts[1:]]
note = dict(id=uid(20), title="A sketch walk on Sunday?", body="Anyone up for an hour of drawing in the park? Meet by the library steps at ten. Bring whatever you like to draw with.",
            links=[], author=authors[0], createdAt=ago(48), version=1, isAuthor=False, following=False, replyCount=2, engagementCount=2)
replies=[dict(id=uid(30),body="Count me in. I can bring extra pencils.",author=authors[1],createdAt=ago(26)),
         dict(id=uid(31),body="Ten works for me. See you at the steps!",author=authors[2],createdAt=ago(19))]

notes = [note,
    dict(note, id=uid(21), title="What are you working on?", body="I just finished a three-color print. I’d love to see what everyone else has been making.", author=authors[1], createdAt=ago(100), replyCount=0, engagementCount=0),
    dict(note, id=uid(22), title="A little photo challenge", body="Try taking a picture of the same corner at three different times of day. What changes?", author=authors[2], createdAt=ago(155), replyCount=0, engagementCount=0),
]

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        p=urlsplit(self.path).path
        if p in ("/assets/coffee.png","/assets/still-life.jpg","/assets/portrait.jpg","/assets/portrait.mp4"):
            file=root/p.split("/")[-1]
            if file.suffix==".mp4":
                data=file.read_bytes()
                ranged=self.headers.get("Range","")
                if ranged.startswith("bytes="):
                    a,b=ranged[6:].split("-",1)
                    start=int(a or 0);end=min(len(data)-1,int(b or len(data)-1))
                    self.send_response(206);self.send_header("Content-Type","video/mp4");self.send_header("Accept-Ranges","bytes")
                    self.send_header("Content-Range",f"bytes {start}-{end}/{len(data)}");self.send_header("Content-Length",str(end-start+1))
                    self.end_headers();self.wfile.write(data[start:end+1]);return
                return self.reply(data,"video/mp4")
            return self.reply(file.read_bytes(), "image/png" if file.suffix==".png" else "image/jpeg")
        if p in ("/api/posts/feed","/api/posts/world-board"): result=dict(posts=posts,hasMore=False)
        elif p=="/api/tea/conversations": result=dict(items=notes)
        elif p=="/api/tea/conversations/"+note["id"]: result=note
        elif p=="/api/tea/conversations/"+note["id"]+"/replies": result=dict(items=replies)
        elif p.startswith("/api/users/"):
            a=next((a for a in authors if a["id"]==p.split("/")[-1]), authors[0])
            result=dict(id=a["id"],username=a["username"],fullName=a["name"],isFollowing=False)
        elif p in ("/api/posts/"+post["id"] for post in posts): result=next(post for post in posts if p.endswith(post["id"]))
        elif p=="/api/tea": result=dict(items=[],cities=[])
        elif p=="/api/auth/me": return self.reply(b'{"detail":"Sign in required"}',status=401)
        else: result=[]
        self.reply(json.dumps(result).encode())
    def reply(self,data,kind="application/json",status=200):
        self.send_response(status); self.send_header("Content-Type",kind)
        self.send_header("Content-Length",str(len(data))); self.end_headers(); self.wfile.write(data)

server=ThreadingHTTPServer(("127.0.0.1",18443),Handler)
tls=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(sys.argv[1],sys.argv[2])
server.socket=tls.wrap_socket(server.socket,server_side=True)
server.serve_forever()
