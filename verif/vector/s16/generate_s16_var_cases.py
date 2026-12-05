#!/usr/bin/env python3
"""Generate the complete INT16 vector bundle in a new build directory."""
import sys
sys.dont_write_bytecode=True
from generate_vectors import main
if __name__=='__main__':raise SystemExit(main())
