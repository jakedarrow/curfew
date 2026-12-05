#!/usr/bin/env python3
"""Exercise launchd recovery with /bin/sleep; never launches the Curfew app."""
import os
import pathlib
import plistlib
import re
import signal
import subprocess
import tempfile
import time
import uuid

label = 'com.jakedarrow.curfew.selftest.' + uuid.uuid4().hex
service = f'gui/{os.getuid()}/{label}'
with tempfile.TemporaryDirectory(prefix='curfew-launchd-check-') as directory:
    path = pathlib.Path(directory) / 'agent.plist'
    path.write_bytes(plistlib.dumps({
        'Label': label, 'ProgramArguments': ['/bin/sleep', '600'],
        'RunAtLoad': True, 'KeepAlive': True, 'ThrottleInterval': 1,
        'ProcessType': 'Interactive', 'LimitLoadToSessionType': 'Aqua'
    }))
    def pid(exclude=None):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            state = subprocess.run(['launchctl', 'print', service], capture_output=True, text=True)
            match = re.search(r'^\s*pid = (\d+)', state.stdout, re.MULTILINE)
            if match and int(match[1]) != exclude:
                # xpcproxy can briefly run as root before exec; wait for the actual test process.
                proc = subprocess.run(['ps', '-p', match[1], '-o', 'uid=,comm='], capture_output=True, text=True)
                if proc.stdout.strip() == f'{os.getuid()} /bin/sleep':
                    return int(match[1])
            time.sleep(.2)
        raise AssertionError('launchd did not start/restart the harmless test job')
    try:
        subprocess.run(['launchctl', 'bootstrap', f'gui/{os.getuid()}', str(path)], check=True)
        first = pid()
        os.kill(first, signal.SIGKILL)
        second = pid(first)
        os.kill(second, signal.SIGTERM)
        third = pid(second)
        assert len({first, second, third}) == 3
        print('PASS: login-style launch, crash recovery, and normal-exit recovery (/bin/sleep only)')
    finally:
        subprocess.run(['launchctl', 'bootout', service], capture_output=True)
