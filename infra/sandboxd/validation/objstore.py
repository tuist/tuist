# A local object store for archive validations: UploadPart PUTs
# (?partNumber=N, answering an ETag) and GETs of the parts joined, ranged or
# whole. Not S3: no signatures, listings or multipart completion.
#
#   python3 -I objstore.py DIR PORT
import http.server, os, re, sys
root, port = sys.argv[1], int(sys.argv[2])
os.makedirs(root, exist_ok=True)

def parts():
    names = sorted(n for n in os.listdir(root) if not n.startswith('.'))
    return [(os.path.join(root, n), os.path.getsize(os.path.join(root, n))) for n in names]

class Store(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def do_PUT(self):
        number = int(re.search(r'partNumber=(\d+)', self.path).group(1))
        left = int(self.headers['Content-Length'])
        tmp = os.path.join(root, '.%d.tmp' % number)
        with open(tmp, 'wb') as f:
            while left:
                chunk = self.rfile.read(min(left, 1 << 20))
                if not chunk:
                    raise ConnectionError('short part')
                f.write(chunk)
                left -= len(chunk)
        os.replace(tmp, os.path.join(root, '%05d' % number))
        self.send_response(200)
        self.send_header('ETag', '"etag-%d"' % number)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def do_GET(self):
        files = parts()
        total = sum(size for _, size in files)
        start, end, status = 0, total - 1, 200
        ranged = re.fullmatch(r'bytes=(\d+)-(\d+)', self.headers.get('Range', ''))
        if ranged:
            start, end, status = int(ranged.group(1)), min(int(ranged.group(2)), total - 1), 206
        self.send_response(status)
        self.send_header('Content-Length', str(max(end - start + 1, 0)))
        if ranged:
            self.send_header('Content-Range', 'bytes %d-%d/%d' % (start, end, total))
        self.end_headers()
        offset = 0
        for path, size in files:
            lo, hi = max(start, offset), min(end + 1, offset + size)
            if lo < hi:
                with open(path, 'rb') as f:
                    f.seek(lo - offset)
                    left = hi - lo
                    while left:
                        chunk = f.read(min(left, 1 << 20))
                        self.wfile.write(chunk)
                        left -= len(chunk)
            offset += size

http.server.ThreadingHTTPServer(('0.0.0.0', port), Store).serve_forever()
