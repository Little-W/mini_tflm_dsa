#!/usr/bin/env python3
"""Run the shared requantization verification manager."""
import sys
sys.dont_write_bytecode=True
try:
    from .run_shared import main
except ImportError:
    from run_shared import main
if __name__=='__main__':raise SystemExit(main())
