#!/usr/bin/env python3
"""Stdio MCP bridge. Receives public schemas and an episode capability, never an oracle."""
import json
import os
import sys
import urllib.request

LIMIT = 1024 * 1024


def serve():
    catalog = json.loads(os.environ['FIXTURE_TOOLS'])
    names = {tool['name']: tool for tool in catalog}
    endpoint = os.environ['FIXTURE_ENDPOINT']
    token = os.environ['FIXTURE_CAPABILITY']
    for raw in iter(lambda: sys.stdin.buffer.readline(LIMIT + 1), b''):
        request = {}
        if len(raw) > LIMIT:
            return
        try:
            request = json.loads(raw)
            if not isinstance(request, dict):
                return
            if 'id' not in request:
                continue
            method = request.get('method')
            if method == 'initialize':
                result = {'protocolVersion': request.get('params', {}).get('protocolVersion', '2024-11-05'),
                          'capabilities': {'tools': {}},
                          'serverInfo': {'name': 'fixture', 'version': '1'}}
            elif method == 'ping':
                result = {}
            elif method == 'tools/list':
                result = {'tools': catalog}
            elif method == 'tools/call':
                params = request.get('params', {})
                if params.get('name') not in names:
                    raise ValueError('unknown tool')
                body = json.dumps({'id': request['id'], 'name': params['name'],
                                   'arguments': params.get('arguments', {})}).encode()
                call = urllib.request.Request(endpoint, data=body,
                    headers={'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'})
                # Do not honor inherited HTTP proxy settings for the local broker.
                opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
                with opener.open(call, timeout=120) as response:
                    data = response.read(LIMIT + 1)
                if len(data) > LIMIT:
                    raise ValueError('response too large')
                result = {'content': [{'type': 'text', 'text': data.decode()}]}
            else:
                raise ValueError('unsupported method')
            answer = {'jsonrpc': '2.0', 'id': request['id'], 'result': result}
        except Exception:
            # Local paths, capability tokens and provider diagnostics stay private.
            answer = {'jsonrpc': '2.0', 'id': request.get('id'),
                      'error': {'code': -32602, 'message': 'Fixture request refused'}}
        sys.stdout.write(json.dumps(answer) + '\n')
        sys.stdout.flush()


if __name__ == '__main__':
    serve()
