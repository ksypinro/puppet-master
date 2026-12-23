"""OpenRouter host transport and model-visible delivery ledger.

Only synthetic public tasks, explicit skill text, and recorded tool outputs leave
this process. Credentials and private world/oracle dictionaries are never messages.
"""
import base64
import hashlib
import json
import os
import stat
import struct
import zlib
import time
import urllib.error
import urllib.request
from safeio import loads, read

class HostError(RuntimeError):
    def __init__(self, message, receipt=None, http_status=None, category=None):
        super().__init__(message)
        self.receipt=receipt
        self.http_status=http_status
        self.category=category

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise HostError('provider redirect refused')

def validate_png(data):
    if not isinstance(data,bytes) or len(data)>2*1024*1024 or not data.startswith(b'\x89PNG\r\n\x1a\n'):
        raise ValueError('bounded PNG fixture required')
    offset=8;dimensions=None;compressed=[];ended=False
    while offset<len(data):
        if offset+12>len(data):raise ValueError('truncated PNG')
        size=struct.unpack('>I',data[offset:offset+4])[0]
        kind=data[offset+4:offset+8];end=offset+12+size
        if end>len(data):raise ValueError('invalid PNG chunk size')
        chunk=data[offset+8:offset+8+size]
        crc=struct.unpack('>I',data[offset+8+size:end])[0]
        if zlib.crc32(kind+chunk)&0xffffffff!=crc:raise ValueError('PNG CRC mismatch')
        if dimensions is None and kind!=b'IHDR':raise ValueError('PNG header required first')
        if kind==b'IHDR':
            if dimensions is not None or size!=13:raise ValueError('invalid PNG header')
            w,h,depth,color,compression,filtering,interlace=struct.unpack('>IIBBBBB',chunk)
            if not 0<w<=4096 or not 0<h<=4096 or w*h>4194304 or depth!=8 or color not in (2,6) or (compression,filtering,interlace)!=(0,0,0):
                raise ValueError('unsupported fixture PNG format')
            dimensions=(w,h,3 if color==2 else 4)
        elif kind==b'IDAT':compressed.append(chunk)
        elif kind==b'IEND':
            if size or end!=len(data):raise ValueError('invalid PNG end')
            ended=True
        offset=end
    if not ended or not compressed:raise ValueError('incomplete PNG')
    w,h,channels=dimensions;expected=(w*channels+1)*h
    decoder=zlib.decompressobj()
    try:raw=decoder.decompress(b''.join(compressed),expected+1)
    except zlib.error:raise ValueError('corrupt PNG image data') from None
    if len(raw)!=expected or not decoder.eof or decoder.unconsumed_tail or decoder.unused_data:
        raise ValueError('PNG decoded size mismatch')
    if any(raw[y*(w*channels+1)]>4 for y in range(h)):raise ValueError('invalid PNG row filter')
    return {'width':w,'height':h}

class MediaLedger:
    def __init__(self, modalities=('text',)):
        self.modalities = set(modalities)
        self.receipts = []

    def attach_image(self, data, artifact_id, mime='image/png', transform=None):
        if 'image' not in self.modalities:
            return None
        if mime != 'image/png':raise ValueError('PNG fixture required')
        dimensions=validate_png(data)
        digest = hashlib.sha256(data).hexdigest()
        receipt = {'artifact_id':artifact_id, 'sha256':digest, 'bytes':len(data), 'media_type':'image',
                   'dimensions':dimensions, 'transform':transform or {'type':'identity'}, 'delivered':False, 'status':'queued', 'provider_request_id':None}
        self.receipts.append(receipt)
        return {'type':'image_url','image_url':{'url':'data:'+mime+';base64,'+base64.b64encode(data).decode()}}

    def acknowledge(self, request_id):
        for receipt in self.receipts:
            if receipt['status']=='queued':
                receipt.update(delivered=True,status='provider_request_accepted',provider_request_id=request_id)

    def failed(self):
        for receipt in self.receipts:
            if receipt['status']=='queued':receipt['status']='delivery_unknown'


def credential(path=None):
    if path:
        info=os.lstat(path)
        if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.getuid() or info.st_mode & 0o077:
            raise HostError('credential file must be private and owned by the current user')
        value=read(path,16384).decode().strip()
        if '\n' in value or value.startswith('OPENROUTER_API_KEY='):
            values=[line.split('=',1)[1].strip().strip('\"\'') for line in value.splitlines() if line.startswith('OPENROUTER_API_KEY=')]
            if len(values)!=1:raise HostError('credential file must contain one OPENROUTER_API_KEY assignment')
            value=values[0]
    else:value=os.environ.get('OPENROUTER_API_KEY','').strip()
    if not value or any(c.isspace() for c in value):
        raise HostError('OPENROUTER_API_KEY is unavailable or malformed')
    return value

class OpenRouter:
    endpoint='https://openrouter.ai/api/v1/chat/completions'
    integration='openrouter-json-turns@1'

    def __init__(self, model='deepseek/deepseek-v4-flash', key_file=None, max_tokens=4096, provider=None):
        self.model=model
        self.provider=provider
        self.key=credential(key_file)
        self.max_tokens=max_tokens
        self.opener=urllib.request.build_opener(NoRedirect())
        self.receipts=[]
        self.catalog=self.model_info()
        self.modalities=self.catalog.get('architecture',{}).get('input_modalities',['text'])

    def model_info(self):
        try:
            with self.opener.open('https://openrouter.ai/api/v1/models',timeout=20) as response:
                data=response.read(8*1024*1024+1)
            if len(data)>8*1024*1024:raise HostError('provider model catalog too large')
            found=[x for x in loads(data)['data'] if x.get('id')==self.model]
            if len(found)!=1:raise HostError('requested model is not in the current provider catalog')
            return {k:found[0].get(k) for k in ('id','name','architecture','pricing','supported_parameters','context_length')}
        except (OSError,ValueError,KeyError) as error:
            raise HostError('provider model discovery failed: '+type(error).__name__) from None

    def turn(self, messages, timeout, media):
        body={'model':self.model,'messages':messages,'max_tokens':self.max_tokens,
              'temperature':0,'reasoning':{'exclude':True},'stream':False,
              'provider':{'require_parameters':True}}
        if getattr(self,'provider',None):
            body['provider'].update(only=[self.provider],allow_fallbacks=False)
        # JSON mode is used only when the catalog advertises support.
        if 'response_format' in (self.catalog.get('supported_parameters') or []):
            body['response_format']={'type':'json_object'}
        payload=json.dumps(body,allow_nan=False).encode()
        if len(payload)>512*1024:raise HostError('model input byte budget exceeded')
        request=urllib.request.Request(self.endpoint,data=payload,headers={
            'Authorization':'Bearer '+self.key,'Content-Type':'application/json'},method='POST')
        start=time.monotonic()
        receipt=None
        try:
            with self.opener.open(request,timeout=max(.1,min(timeout,60))) as response:
                raw=response.read(2*1024*1024+1)
            if len(raw)>2*1024*1024:raise HostError('provider response byte budget exceeded')
            value=loads(raw)
            if 'error' in value:raise HostError('provider returned an error envelope')
            item=value['choices'][0]
            content=item['message'].get('content')
            usage=value.get('usage',{})
            receipt={'request_id':value.get('id'), 'model':value.get('model','unknown'),
                     'provider':value.get('provider','unknown'),'finish_reason':item.get('finish_reason'),
                     'input_sha256':hashlib.sha256(payload).hexdigest(),
                     'elapsed_ms':round((time.monotonic()-start)*1000),
                     'tokens':usage.get('total_tokens'),'cost_usd':usage.get('cost'),
                     'input_tokens':usage.get('prompt_tokens'),'output_tokens':usage.get('completion_tokens'),
                     'observable_output':content[:65536] if isinstance(content,str) else None,
                     'observable_output_truncated':isinstance(content,str) and len(content)>65536,
                     'modality':list(media.modalities),'sampling_seed':'not_requested'}
            self.receipts.append(receipt)
            media.acknowledge(value.get('id'))
            if not isinstance(content,str) or item.get('finish_reason') not in ('stop',):
                raise HostError('provider output missing or truncated',receipt)
            # Never retain provider reasoning fields. Observable JSON action/final only.
            return loads(content), receipt
        except urllib.error.HTTPError as error:
            media.failed()
            raise HostError('provider HTTP '+str(error.code),receipt,http_status=error.code) from None
        except HostError:
            media.failed()
            raise
        except (OSError,ValueError,KeyError,IndexError,TypeError) as error:
            media.failed()
            # Do not echo provider bodies, headers, or secrets into reports.
            raise HostError('provider request failed: '+type(error).__name__,receipt) from None
