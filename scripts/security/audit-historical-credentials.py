#!/usr/bin/env python3
"""Read-only historical credential audit. Never emit blob contents or secret values."""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path


SECRET_NAME = re.compile(r'(?:secret|password|passwd|pwd|token|api[_-]?key|private|privkey|psk|credential|client[_-]?secret|access[_-]?key|signing[_-]?key)', re.I)
ASSIGN = re.compile(r'^\s*(?:export\s+)?["\']?([A-Za-z_][\w.-]*)["\']?\s*[:=]\s*(.*?)\s*,?\s*$')
PEM = re.compile(r'-----BEGIN ([A-Z0-9 ]*PRIVATE KEY)-----')
JWT = re.compile(r'\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{8,}\b')
TOKEN = re.compile(r'\b(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{16,}|sk-[A-Za-z0-9_-]{20,})\b')
URL_CRED = re.compile(r'(?i)\b[a-z][a-z0-9+.-]*://[^\s/@:]+:[^\s/@]+@')
WG_PATH = re.compile(r'(?i)(?:^|/)(?:wireguard-clients|wireguard)/.*\.key$')
SKIP_EXT = {'.png','.jpg','.jpeg','.gif','.webp','.zip','.gz','.xz','.zst','.pdf','.mp4','.sqlite','.db','.woff','.woff2','.ico','.jar','.exe','.so','.pyc'}

def git(*args, input=None):
    return subprocess.run(['git', *args], input=input, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout

def classify_value(v):
    v = v.strip().strip(',').strip('"\'')
    if not v or v.lower() in ('null','none','~'): return 'empty'
    if v.startswith(('ENC[','sops:')) or re.search(r'(?i)\bENC\[AES256_GCM,',v): return 'encrypted_candidate'
    if v.startswith(('$','{{','${')): return 'reference'
    if re.fullmatch(r'(?i)(?:changeme|example|placeholder|redacted|dummy|your[_-].*|xxx+|<[^>]+>)',v): return 'placeholder'
    return 'plaintext_candidate'

def scan(data, path):
    try: text = data.decode('utf-8')
    except UnicodeDecodeError: return []
    if '\x00' in text: return []
    found=[]
    for n,line in enumerate(text.splitlines(),1):
        stripped=line.lstrip()
        if not stripped or stripped.startswith(('#','//',';','*')): continue
        if match := PEM.search(line):
            marker = match.group(1)
            end_marker = f"-----END {marker}-----"
            category = 'pem_private_key' if end_marker in text else 'pem_header_only'
            confidence = 'confirmed_format' if category == 'pem_private_key' else 'needs_review'
            found.append((n,category,confidence,None))
        if JWT.search(line): found.append((n,'jwt','confirmed_format',None))
        if TOKEN.search(line): found.append((n,'token_pattern','confirmed_format',None))
        if URL_CRED.search(line): found.append((n,'url_embedded_credentials','suspected',None))
        m=ASSIGN.match(line)
        if m:
            key,value=m.groups()
            if SECRET_NAME.search(key):
                state=classify_value(value)
                if state not in ('empty','reference','placeholder','encrypted_candidate'):
                    found.append((n,'sensitive_assignment','suspected',key))
        if WG_PATH.search(path) and re.fullmatch(r'[A-Za-z0-9+/]{43}=',stripped):
            found.append((n,'wireguard_key_file','confirmed_format',None))
    return sorted(set(found))

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--report',default='/tmp/homelab-credential-audit.json')
    ap.add_argument('--max-blob-bytes',type=int,default=2_000_000)
    args=ap.parse_args()
    root=Path(git('rev-parse','--show-toplevel').decode().strip())
    report=Path(args.report).resolve()
    if report.is_relative_to(root): ap.error('Report must be outside repository')
    os.umask(0o077)
    commits=git('rev-list','--all').decode().splitlines()
    blob_paths={}
    for commit in commits:
        raw=git('ls-tree','-r','-z',commit)
        for entry in raw.split(b'\0'):
            if not entry: continue
            meta,_,path=entry.partition(b'\t')
            fields=meta.split()
            if len(fields)!=3 or fields[1]!=b'blob': continue
            name=path.decode('utf-8','replace')
            if Path(name).suffix.lower() in SKIP_EXT: continue
            blob_paths.setdefault(fields[2].decode(),set()).add(name)
    findings=[]; skipped=0
    for oid,paths in blob_paths.items():
        size=int(git('cat-file','-s',oid).strip())
        if size>args.max_blob_bytes: skipped+=1; continue
        data=git('cat-file','blob',oid)
        for path in sorted(paths):
            for line,category,confidence,key in scan(data,path):
                findings.append({'path':path,'line':line,'category':category,'confidence':confidence,'variable':key,'blob':oid[:12]})
    findings.sort(key=lambda x:(x['path'],x['line'],x['category'],x['blob']))
    payload={'scope':'all locally reachable refs','commits_scanned':len(commits),'unique_blobs_considered':len(blob_paths),'oversized_blobs_skipped':skipped,'findings':findings}
    tmp = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=report.parent,
            prefix=".credential-audit-",
            suffix=".tmp",
            delete=False,
        ) as f:
            tmp = Path(f.name)
            os.chmod(tmp, 0o600)
            json.dump(payload, f, indent=2)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, report)
    finally:
        if tmp is not None:
            tmp.unlink(missing_ok=True)

    print('Commits:', len(commits), 'Unique blobs:', len(blob_paths), 'Oversized skipped:', skipped)
    print('Findings:', len(findings), 'Categories:', dict(Counter(x['category'] for x in findings)))
    print('Redacted report:', report)
    print('No secret values were printed or written to the report.')

if __name__=='__main__':
    try: main()
    except subprocess.CalledProcessError as e:
        print('Git command failed (details suppressed)',file=sys.stderr); sys.exit(2)
