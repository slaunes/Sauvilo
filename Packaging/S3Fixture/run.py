#!/usr/bin/env python3
"""Run: python3 Packaging/S3Fixture/run.py. Uses synthetic credentials on loopback only."""
import json, shutil, signal, subprocess, tempfile
from pathlib import Path
HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
scratch = Path(tempfile.mkdtemp(prefix='sauvilo-s3-tests-'))
server = subprocess.Popen(['python3',str(HERE/'server.py')],stdout=subprocess.PIPE,text=True)
fixture = json.loads(server.stdout.readline())
try:
    source = (REPO/'Sources/Sillage/CloudProviders.swift').read_text()
    source = source.replace('    private struct S3 {','    struct S3 {').replace('        private func signed(','        func signed(')
    testable = scratch/'CloudProviders.swift'; testable.write_text(source)
    executable = scratch/'smoke'
    subprocess.run(['swiftc','-swift-version','5','-warnings-as-errors',str(REPO/'Sources/Sillage/Models.swift'),str(testable),str(HERE/'Smoke.swift'),'-o',str(executable)],check=True)
    subprocess.run([str(executable),str(fixture['port']),fixture['root']],check=True)
finally:
    server.send_signal(signal.SIGINT)
    server.communicate(timeout=10)
    shutil.rmtree(scratch)
logs = json.loads((Path(fixture['root'])/'requests.json').read_text())
ranges = [entry['range'] for entry in logs if entry['method']=='GET' and entry['key'].endswith('/resume')]
assert ranges == ['bytes=0-4194303','bytes=4194304-6291455','bytes=4194304-6291455'], ranges
print('PASS wire log confirms only the failed chunk was retried')
shutil.rmtree(fixture['root'])
