"""AUR-shaped RPC and read-only Git HTTP for exactly two local repositories."""
import http.server,json,os,subprocess,urllib.parse
from pathlib import Path
names=("lab-app","lab-lib")
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        url=urllib.parse.urlsplit(self.path)
        if url.path=="/rpc/v5/info":
            requested=urllib.parse.parse_qs(url.query).get("arg[]",[])
            rows=[dict(Name=n,PackageBase=n,Version="2-1",Description="Disposable review fixture",
                       Maintainer="fixture",OutOfDate=None,LastModified=1700000000,License=["MIT"],
                       Depends=["lab-lib=2-1"] if n=="lab-app" else []) for n in names if n in requested]
            body=json.dumps(dict(version=5,type="multiinfo",resultcount=len(rows),results=rows)).encode()
            self.send_response(200)
            self.send_header("Content-Type","application/json")
            self.send_header("Content-Length",str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if url.path not in {f"/{n}.git/{tail}" for n in names for tail in ("info/refs","git-upload-pack")}:
            return self.send_error(404)
        count=int(self.headers.get("Content-Length","0"))
        if count>65536 or count<0:
            return self.send_error(400)
        env=dict(PATH="/usr/bin",GIT_PROJECT_ROOT=os.getcwd(),GIT_HTTP_EXPORT_ALL="1",PATH_INFO=url.path,
                 QUERY_STRING=url.query,REQUEST_METHOD=self.command,CONTENT_TYPE=self.headers.get("Content-Type",""),
                 CONTENT_LENGTH=str(count))
        res=subprocess.run(["git","-c","safe.directory=/opt/fixture/lab-lib.git","-c","safe.directory=/opt/fixture/lab-app.git","http-backend"],input=self.rfile.read(count),env=env,check=True,stdout=subprocess.PIPE)
        self.send_response_only(200)
        self.flush_headers()
        self.log_request(200)
        self.wfile.write(res.stdout)
    do_POST=do_GET
http.server.ThreadingHTTPServer(("127.0.0.1",18888),Handler).serve_forever()
