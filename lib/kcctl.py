"""Keychain lock control the `security` CLI cannot do without a dialog or a password in argv.

  python3 -I kcctl.py status <keychain>    prints locked or unlocked; exit 2 if it does not exist
  python3 -I kcctl.py unlock <keychain>    password on stdin; exit 1 if it is refused
  python3 -I kcctl.py create <keychain>    password on stdin; creates the keychain, not added to the search list

`security show-keychain-info` cannot tell locked from unlocked, `security find-generic-password` on a
locked keychain opens an unlock dialog that blocks an unattended caller, and `security unlock-keychain -p`
puts the password in the process list. The Security framework calls here do none of that.
"""
import ctypes
import ctypes.util
import os
import sys

UNLOCKED = 1  # kSecUnlockStateStatus
NO_SUCH_KEYCHAIN = -25294  # errSecNoSuchKeychain

sec = ctypes.cdll.LoadLibrary(ctypes.util.find_library('Security') or '/System/Library/Frameworks/Security.framework/Security')


def path_of(name):
    # macOS stores foo.keychain as foo.keychain-db; a bare name lives in ~/Library/Keychains.
    base = '' if '/' in name else os.path.expanduser('~/Library/Keychains/')
    for cand in (name, name + '-db', name + '.keychain-db'):
        if os.path.exists(base + cand):
            return base + cand
    return base + name


def open_kc(name):
    p = path_of(name)
    if not os.path.exists(p):
        sys.exit(2)
    ref = ctypes.c_void_p()
    if sec.SecKeychainOpen(p.encode(), ctypes.byref(ref)):
        sys.exit(2)
    return ref


def password():
    pw = sys.stdin.buffer.read()
    if not pw:
        sys.exit('kcctl: no password on stdin')
    return pw


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ('status', 'unlock', 'create'):
        sys.exit(__doc__)
    cmd, name = sys.argv[1], sys.argv[2]
    if cmd == 'status':
        st = ctypes.c_uint32()
        rc = sec.SecKeychainGetStatus(open_kc(name), ctypes.byref(st))
        if rc == NO_SUCH_KEYCHAIN:
            sys.exit(2)
        if rc:
            sys.exit(f'kcctl: status failed ({rc})')
        print('unlocked' if st.value & UNLOCKED else 'locked')
    elif cmd == 'unlock':
        ref, pw = open_kc(name), password()
        rc = sec.SecKeychainUnlock(ref, ctypes.c_uint32(len(pw)), pw, ctypes.c_bool(True))
        if rc:
            sys.exit(1)
    else:
        p = path_of(name)
        if os.path.exists(p):
            sys.exit(f'kcctl: {p} already exists')
        pw, ref = password(), ctypes.c_void_p()
        rc = sec.SecKeychainCreate(p.encode(), ctypes.c_uint32(len(pw)), pw, ctypes.c_bool(False), None, ctypes.byref(ref))
        if rc:
            sys.exit(f'kcctl: create failed ({rc})')


if __name__ == '__main__':
    main()
