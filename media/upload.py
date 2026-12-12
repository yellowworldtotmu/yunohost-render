import cgi
import subprocess
from http.server import BaseHTTPRequestHandler, HTTPServer

STREAMS = ('gtv', 'obs')
proc = None

class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        global proc
        if self.path != '/upload':
            self.send_error(404)
            return
        form = cgi.FieldStorage(fp=self.rfile, headers=self.headers, environ={'REQUEST_METHOD': 'POST'})
        channel = form.getvalue('channel', '')
        if channel not in STREAMS or 'file' not in form:
            self.send_error(400, 'Bad channel or missing file')
            return
        with open('/tmp/obs-upload.bin', 'wb') as f:
            while True:
                chunk = form['file'].file.read(65536)
                if not chunk:
                    break
                f.write(chunk)
        if proc is not None and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(5)
            except Exception:
                proc.kill()
        proc = subprocess.Popen([
            'ffmpeg', '-hide_banner', '-loglevel', 'error', '-re',
            '-stream_loop', '-1', '-i', '/tmp/obs-upload.bin',
            '-c:v', 'libx264', '-preset', 'ultrafast', '-tune', 'zerolatency',
            '-c:a', 'aac', '-f', 'rtsp', 'rtsp://127.0.0.1:8554/' + channel
        ], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        body = ('Uploaded for ' + channel + '. The stream starts in a few seconds.').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):
        pass

HTTPServer(('127.0.0.1', 9996), Handler).serve_forever()
