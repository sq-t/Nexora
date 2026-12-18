"""Install the verified bundle without modifying files mapped by a running app."""
import ctypes
import os
import sys

stage, target = sys.argv[1:]
if os.path.exists(target):
    lib = ctypes.CDLL(None, use_errno=True)
    RENAME_SWAP = 0x00000002
    if lib.renamex_np(os.fsencode(stage), os.fsencode(target), RENAME_SWAP) != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))
    os.rename(stage, stage + ".previous")
else:
    os.rename(stage, target)
