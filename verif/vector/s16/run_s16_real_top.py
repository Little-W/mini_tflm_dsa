#!/usr/bin/env python3
"""Run the INT16 top-level test with the formal RTL root."""
import sys
sys.dont_write_bytecode=True
from run import main
if __name__=='__main__':raise SystemExit(main(['--mode','formal','--case','real_top',*sys.argv[1:]]))
