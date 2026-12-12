#!/bin/bash
# YunoHost 4.0.8 asks for the v2 app catalog, which is no longer published.
# Patch the installed code to use the v3 catalog, which is still published.
set -eu

python3 - <<'PY'
import glob

files = glob.glob('/usr/lib/moulinette/yunohost/*.py')
files += glob.glob('/usr/lib/python3/dist-packages/yunohost/*.py')

for f in files:
    with open(f, 'rb') as fh:
        data = fh.read()
    new = data.replace(b'APPS_CATALOG_API_VERSION = 2', b'APPS_CATALOG_API_VERSION = 3')
    new = new.replace(b'https://app.yunohost.org/default', b'https://apps.yunohost.org/default')
    if new != data:
        with open(f, 'wb') as fh:
            fh.write(new)
        print('patched catalog url in ' + f)
PY

rm -f /usr/lib/moulinette/yunohost/app.pyc
rm -f /usr/lib/moulinette/yunohost/app.pyo
grep -n "APPS_CATALOG_API_VERSION\|APPS_CATALOG_DEFAULT_URL" /usr/lib/moulinette/yunohost/app.py
