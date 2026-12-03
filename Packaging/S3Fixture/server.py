#!/usr/bin/env python3
"""Local-only S3 fixture with independently checked AWS SigV4 and on-disk objects."""
import base64, hashlib, hmac, http.server, json, os, re, tempfile, threading, urllib.parse, uuid
from pathlib import Path
from xml.etree import ElementTree as ET
ROOT = Path(tempfile.mkdtemp(prefix='sauvilo-s3-fixture-'))
BUCKET = 'sauvilo-fixture'
ACCESS = 'SAUVILOFIXTURE'
SECRET = 'fixture-only-secret'
REGION = 'rbx'
objects = {}
uploads = {}
requests = []
failures = set()
lock = threading.Lock()
def xml(value):
    from html import escape
    return escape(str(value), quote=False)
def sha(data): return hashlib.sha256(data).hexdigest()
def mac(key, data): return hmac.new(key, data.encode(), hashlib.sha256).digest()
class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *args): pass
    def send(self, status=200, body=b'', headers=None):
        if isinstance(body, str): body = body.encode()
        self.send_response(status)
        for key,value in (headers or {}).items(): self.send_header(key,str(value))
        if not any(k.lower() == 'content-length' for k in (headers or {})):
            self.send_header('Content-Length',str(len(body)))
        self.end_headers()
        if self.command != 'HEAD': self.wfile.write(body)
    def error(self, status, code):
        self.send(status, '<Error><Code>'+code+'</Code></Error>')
    def read(self):
        length = int(self.headers.get('Content-Length','0'))
        return self.rfile.read(length)
    def authenticate(self, body):
        auth = self.headers.get('Authorization','')
        m = re.fullmatch(r'AWS4-HMAC-SHA256 Credential=([^/]+)/([^,]+), SignedHeaders=([^,]+), Signature=([a-f0-9]{64})',auth)
        if not m: return False
        access,scope,signed,signature = m.groups()
        day,region,service,end = scope.split('/')
        if (access,region,service,end) != (ACCESS,REGION,'s3','aws4_request'): return False
        p = urllib.parse.urlsplit(self.path)
        pairs = urllib.parse.parse_qsl(p.query,keep_blank_values=True)
        quote = lambda s: urllib.parse.quote(s,safe='-_.~')
        query = '&'.join(a+'='+b for a,b in sorted((quote(k),quote(v)) for k,v in pairs))
        headers = ''.join(k+':'+' '.join(self.headers.get(k,'').split())+'\n' for k in signed.split(';'))
        digest = sha(body)
        if digest != self.headers.get('x-amz-content-sha256'):
            print(json.dumps({'error':'payload','length':len(body),'headers':dict(self.headers)}),flush=True); return False
        canonical = '\n'.join([self.command,p.path,query,headers,signed,digest])
        stamp = self.headers.get('x-amz-date','')
        signable = '\n'.join(['AWS4-HMAC-SHA256',stamp,scope,sha(canonical.encode())])
        key = mac(mac(mac(mac(('AWS4'+SECRET).encode(),day),region),'s3'),'aws4_request')
        expected = hmac.new(key,signable.encode(),hashlib.sha256).hexdigest()
        if expected != signature: print(json.dumps({'error':'signature','canonical':canonical,'signable':signable,'expected':expected,'received':signature}),flush=True)
        return hmac.compare_digest(expected,signature)
    def run(self):
        body = self.read()
        if not self.authenticate(body): return self.error(403,'SignatureDoesNotMatch')
        p = urllib.parse.urlsplit(self.path)
        path = urllib.parse.unquote(p.path)
        base = '/gateway path/'+BUCKET+'/'
        if not path.startswith(base): return self.error(404,'NoSuchBucket')
        key = path[len(base):]
        q = dict(urllib.parse.parse_qsl(p.query,keep_blank_values=True))
        with lock: requests.append({'method':self.command,'key':key,'query':q,'range':self.headers.get('Range'),'copyRange':self.headers.get('x-amz-copy-source-range')})
        if self.command == 'GET' and q.get('list-type') == '2':
            prefix = q.get('prefix','')
            keys = sorted(k for k in objects if k.startswith(prefix))
            start = int(q.get('continuation-token','0')); limit = int(q.get('max-keys','1000'))
            selected = keys[start:start+limit]; more = start+limit<len(keys)
            entries = ''.join('<Contents><Key>'+urllib.parse.quote(k,safe='')+'</Key><Size>'+str(objects[k]['size'])+'</Size><ETag>'+xml(objects[k]['etag'])+'</ETag><LastModified>2026-01-01T00:00:00Z</LastModified></Contents>' for k in selected)
            token = '<NextContinuationToken>'+str(start+limit)+'</NextContinuationToken>' if more else ''
            return self.send(body='<ListBucketResult><IsTruncated>'+str(more).lower()+'</IsTruncated>'+entries+token+'</ListBucketResult>')
        if self.command == 'POST' and 'uploads' in q:
            ident=uuid.uuid4().hex; uploads[ident]={'key':key,'parts':{}}
            return self.send(body='<InitiateMultipartUploadResult><UploadId>'+ident+'</UploadId></InitiateMultipartUploadResult>')
        if 'uploadId' in q:
            ident=q['uploadId']; upload=uploads.get(ident)
            if not upload or upload['key'] != key: return self.error(404,'NoSuchUpload')
            if self.command == 'DELETE':
                del uploads[ident]; return self.send(204)
            if self.command == 'PUT':
                number=int(q['partNumber']); source=self.headers.get('x-amz-copy-source')
                if source:
                    obj=objects.get(urllib.parse.unquote(source).split('/',2)[2])
                    if not obj: return self.error(404,'NoSuchKey')
                    if self.headers.get('x-amz-copy-source-if-match') != obj['etag']: return self.error(412,'PreconditionFailed')
                    start,end = map(int,self.headers['x-amz-copy-source-range'][6:].split('-'))
                    length=end-start+1; etag='"'+sha(str((start,end)).encode())+'"'
                    upload['parts'][number]={'size':length,'etag':etag,'virtual':True}
                    return self.send(body='<CopyPartResult><ETag>'+xml(etag)+'</ETag></CopyPartResult>')
                filename=ROOT/(ident+'-'+str(number)); filename.write_bytes(body)
                etag='"'+hashlib.md5(body).hexdigest()+'"'
                upload['parts'][number]={'size':len(body),'etag':etag,'file':filename}
                return self.send(headers={'ETag':etag})
            if self.command == 'POST':
                tree=ET.fromstring(body); selected=[]
                for part in tree.findall('Part'):
                    number=int(part.findtext('PartNumber')); item=upload['parts'].get(number)
                    if not item or item['etag'] != part.findtext('ETag'): return self.error(400,'InvalidPart')
                    selected.append(item)
                if any(item['size']<5*1024*1024 for item in selected[:-1]): return self.error(400,'EntityTooSmall')
                size=sum(item['size'] for item in selected)
                etag='"'+sha(''.join(item['etag'] for item in selected).encode())+'-'+str(len(selected))+'"'
                if selected and selected[0].get('virtual'): obj={'size':size,'etag':etag,'virtual':True}
                else:
                    filename=ROOT/uuid.uuid4().hex; checksum=hashlib.sha256()
                    with filename.open('wb') as out:
                        for item in selected:
                            with item['file'].open('rb') as inp:
                                while chunk := inp.read(1024*1024): out.write(chunk); checksum.update(chunk)
                    obj={'size':size,'etag':etag,'file':filename,'checksum':base64.b64encode(checksum.digest()).decode()}
                objects[key]=obj; del uploads[ident]
                return self.send(body='<CompleteMultipartUploadResult><ETag>'+xml(etag)+'</ETag></CompleteMultipartUploadResult>')
        if self.command == 'PUT':
            source=self.headers.get('x-amz-copy-source')
            if source:
                if 'copy-error' in key: return self.send(body='<Error><Code>AccessDenied</Code></Error>')
                obj=objects.get(urllib.parse.unquote(source).split('/',2)[2])
                if not obj: return self.error(404,'NoSuchKey')
                if self.headers.get('x-amz-copy-source-if-match') != obj['etag']: return self.error(412,'PreconditionFailed')
                objects[key]=obj.copy()
                return self.send(body='<CopyObjectResult><ETag>'+xml(obj['etag'])+'</ETag></CopyObjectResult>')
            digest=base64.b64encode(hashlib.sha256(body).digest()).decode()
            if self.headers.get('x-amz-checksum-sha256') != digest: return self.error(400,'BadDigest')
            filename=ROOT/uuid.uuid4().hex; filename.write_bytes(body)
            etag='"'+hashlib.md5(body).hexdigest()+'"'
            objects[key]={'size':len(body),'etag':etag,'file':filename,'checksum':digest}
            return self.send(headers={'ETag':etag,'x-amz-checksum-sha256':digest})
        if self.command == 'DELETE':
            objects.pop(key,None); return self.send(204)
        obj=objects.get(key)
        if key.endswith('/virtual-large'):
            obj=objects.setdefault(key,{'size':6*1024**3+123,'etag':'"virtual-stable"','virtual':True})
        if not obj: return self.error(404,'NoSuchKey')
        if self.command == 'HEAD':
            headers={'Content-Length':obj['size'],'ETag':obj['etag']}
            if 'checksum' in obj: headers['x-amz-checksum-sha256']=obj['checksum']
            return self.send(headers=headers)
        if self.command == 'GET':
            if self.headers.get('if-match') != obj['etag']: return self.error(412,'PreconditionFailed')
            match=re.fullmatch(r'bytes=(\d+)-(\d+)',self.headers.get('Range',''))
            if not match: return self.error(400,'MissingRange')
            start,end=map(int,match.groups())
            if start >= obj['size'] or end>=obj['size']: return self.error(416,'InvalidRange')
            if key.endswith('/resume') and start>0 and key not in failures:
                failures.add(key); return self.error(503,'SlowDown')
            if obj.get('virtual'): return self.error(400,'VirtualObject')
            if key.endswith('/ignore-range'):
                return self.send(body=obj['file'].read_bytes(),headers={'ETag':obj['etag']})
            with obj['file'].open('rb') as inp: inp.seek(start); chunk=inp.read(end-start+1)
            return self.send(206,chunk,{'Content-Range':f'bytes {start}-{end}/{obj["size"]}','ETag':obj['etag']})
        return self.error(405,'MethodNotAllowed')
    do_GET=do_POST=do_HEAD=do_DELETE=do_PUT=run
server=Server(('127.0.0.1',0),Handler)
print(json.dumps({'port':server.server_port,'root':str(ROOT)}),flush=True)
try: server.serve_forever()
except KeyboardInterrupt: pass
finally:
    (ROOT/'requests.json').write_text(json.dumps(requests,indent=2))
