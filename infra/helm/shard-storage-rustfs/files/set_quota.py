"""Sets a bucket's hard quota with RustFS's sharded reservation protocol (v2).

mc can only set the classic protocol, and RustFS reports a bucket's limit but
not its protocol. Every quota write starts a new reservation ledger, whose
first uploads RustFS answers with 503 SlowDown, so this writes only when the
limit differs from the configured one, or when FORCE=1 (the one-time switch
of an existing bucket from the classic protocol; see the README).

Usage: set_quota.py <endpoint URL, http:// or https://> <bucket> <bytes>
Reads ROOT_USER and ROOT_PASSWORD from the environment.
"""

import datetime
import hashlib
import hmac
import http.client
import json
import os
import sys
import time
import urllib.parse


def request(endpoint, method, path, payload=None):
    url = urllib.parse.urlsplit(endpoint)
    body = json.dumps(payload).encode() if payload is not None else b''
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    scope = f'{stamp[:8]}/us-east-1/s3/aws4_request'
    digest = hashlib.sha256(body).hexdigest()
    names = 'host;x-amz-content-sha256;x-amz-date'
    headers = {'host': url.netloc, 'x-amz-content-sha256': digest, 'x-amz-date': stamp}
    canonical = '\n'.join([method, path, '', ''.join(f'{k}:{headers[k]}\n' for k in names.split(';')), names, digest])
    to_sign = '\n'.join(['AWS4-HMAC-SHA256', stamp, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = ('AWS4' + os.environ['ROOT_PASSWORD']).encode()
    for part in (stamp[:8], 'us-east-1', 's3', 'aws4_request'):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    signature = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
    headers['Authorization'] = (f'AWS4-HMAC-SHA256 Credential={os.environ["ROOT_USER"]}/{scope}, '
                                f'SignedHeaders={names}, Signature={signature}')
    headers['Content-Type'] = 'application/json'
    # HTTPS verifies the certificate against the OS store and the URL's host.
    connection = http.client.HTTPSConnection if url.scheme == 'https' else http.client.HTTPConnection
    conn = connection(url.netloc, timeout=30)
    try:
        conn.request(method, path, body, headers)
        response = conn.getresponse()
        return response.status, response.read().decode()
    finally:
        conn.close()


def main(endpoint, bucket, limit):
    path = f'/rustfs/admin/v3/quota/{bucket}'
    # RustFS answers 503 until it has measured a new bucket's usage.
    for attempt in range(10):
        status, body = request(endpoint, 'GET', path)
        if status != 503:
            break
        time.sleep(5)
    if status != 200:
        sys.exit(f'GET {bucket} quota: HTTP {status}')
    current = json.loads(body).get('quota')
    if current == limit and os.environ.get('FORCE') != '1':
        print(f'{bucket}: quota already {limit} bytes')
        return
    status, body = request(endpoint, 'PUT', path, {'quota': limit, 'quota_type': 'hard', 'reservation_protocol': 2})
    if status != 200:
        sys.exit(f'PUT {bucket} quota: HTTP {status}')
    print(f'{bucket}: set sharded quota of {limit} bytes (was {current})')


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2], int(sys.argv[3]))
