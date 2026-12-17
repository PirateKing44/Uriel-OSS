#!/usr/bin/env python3
"""Test an unpacked macOS host with one disposable account on loopback."""
import http.cookiejar
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

host = Path(sys.argv[1]).resolve(strict=True)
core = host / 'bundled-aioncore/darwin-arm64/aioncore'
assert core.is_file() and (host / 'static/index.html').is_file()
with tempfile.TemporaryDirectory(prefix='uriel-smoke-') as home:
    data = Path(home) / 'data'
    data.mkdir(mode=0o700)
    env = dict(HOME=home, PATH='/usr/bin:/bin:/usr/sbin:/sbin', TMPDIR=home)
    password = secrets.token_urlsafe(30) + 'aA1!'
    subprocess.run([core, '--data-dir', data, 'user', 'set-password', '--password-stdin'],
                   input=password + '\n', text=True, check=True, env=env, stdout=subprocess.DEVNULL)
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    client = subprocess.Popen([host/'aionui-web', 'start', '--no-open', '--data-dir', data, '--port', str(port)],
                              cwd=home, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    cookies = http.cookiejar.CookieJar()
    browser = urllib.request.build_opener(urllib.request.ProxyHandler({}), urllib.request.HTTPCookieProcessor(cookies))
    def request(path, body=None):
        headers = {'Content-Type': 'application/json'}
        for cookie in cookies:
            if cookie.name == 'aionui-csrf-token':
                headers['x-csrf-token'] = cookie.value
        req = urllib.request.Request(f'http://127.0.0.1:{port}' + path,
                                     None if body is None else json.dumps(body).encode(), headers)
        with browser.open(req, timeout=4) as res:
            return res.read()
    def signed_out():
        try:
            request('/api/auth/user')
        except urllib.error.HTTPError as exc:
            if exc.code == 401:
                return
            raise
        raise RuntimeError('Host returned account data without an authenticated session')
    try:
        for _ in range(90):
            if client.poll() is not None:
                raise RuntimeError('Host exited before becoming ready')
            try:
                if b'<html' in request('/') and request('/health'):
                    break
            except OSError:
                pass
            time.sleep(.5)
        else:
            raise RuntimeError('Host startup timeout')
        signed_out()
        if not json.loads(request('/login', {'username':'admin','password':password}))['success']:
            raise RuntimeError('Login failed')
        if json.loads(request('/api/auth/user'))['user']['username'] != 'admin':
            raise RuntimeError('Unexpected account')
        request('/logout', {})
        signed_out()
        print('Host passed anonymous, login, account and logout checks.')
    finally:
        client.terminate()
        try:
            client.wait(timeout=10)
        except subprocess.TimeoutExpired:
            client.kill()
            client.wait()
