# Shared verification support

- `rtl_reference.py` locates current RTL modules and reads their historical Git versions.
- `reference_sources.py` reads exact Git content or checked compressed reference archives.
- `driver_test_paths.py` creates build-owned output and temporary directories.

Import these modules through `verif.support` after adding the repository root to the Python search path.
Historical reads try the requested path before the reviewed previous or current support location.
The source archive beside `reference_sources.py` retains its manifest and compressed object checks.
