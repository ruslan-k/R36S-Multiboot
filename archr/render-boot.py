#!/usr/bin/env python3
"""Render only validated values; partition number in U-Boot is hexadecimal."""
import argparse
import re
from pathlib import Path


def render(template, partition, boot, root, storage, hwid):
    if not 5 <= partition <= 255:
        raise ValueError('expected a logical MBR partition number (5..255)')
    if not re.fullmatch(r'[0-9a-fA-F]{4}-[0-9a-fA-F]{4}', boot):
        raise ValueError('invalid FAT UUID')
    for val in (root, storage):
        if not re.fullmatch(r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}', val):
            raise ValueError('invalid ext4 UUID')
    if len({boot.lower(), root.lower(), storage.lower()}) != 3:
        raise ValueError('UUID collision')
    if not re.fullmatch(r'[0-9]{1,5}|v10|v11|v10-go3|r33s|rg351v|xu10|chi', hwid):
        raise ValueError('invalid hardware ID')
    values = {'bootPartNum': format(partition, 'x'), 'bootUUID': boot,
              'rootUUID': root, 'storageUUID': storage, 'hwid': hwid}
    for key, value in values.items():
        token = '###' + key + '###'
        if token not in template:
            raise ValueError('missing template token ' + token)
        template = template.replace(token, value)
    if '###' in template:
        raise ValueError('unresolved token')
    return template


def main():
    p = argparse.ArgumentParser()
    p.add_argument('template', type=Path)
    p.add_argument('output', type=Path)
    p.add_argument('partition', type=int)
    p.add_argument('boot')
    p.add_argument('root')
    p.add_argument('storage')
    p.add_argument('hwid')
    a = p.parse_args()
    a.output.write_text(render(a.template.read_text(), a.partition, a.boot, a.root, a.storage, a.hwid))

if __name__ == '__main__':
    main()
