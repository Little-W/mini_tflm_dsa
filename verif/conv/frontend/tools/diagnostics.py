"""核对具体诊断与经过审核的源码摘要。"""
import hashlib
import json
from pathlib import Path
import re


def _review_entries(warnings, root: Path, contents, *, migrated_monitors=False):
    root = root.resolve()
    entries = list(contents["warnings"])
    for group in contents.get("groups", []):
        for line, column in group["locations"]:
            entries.append({key: group[key] for key in ("code", "file", "message", "source_sha256", "reason")} |
                           {"line": line, "column": column})
    indexed = {}
    for item in entries:
        file = item["file"]
        if migrated_monitors and file.startswith('test/monitors/'):
            file = 'verif/monitors/support/' + file.removeprefix('test/monitors/')
        key = (item["code"], file, item["line"], item["column"], item["message"])
        if key in indexed or not item["reason"].strip():
            raise ValueError(f"invalid reviewed diagnostic: {key}")
        indexed[key] = item
    reviewed, unexpected = {}, []
    for warning in warnings:
        match = re.fullmatch(r"%Warning-([^:]+): (.*?):(\d+):(\d+): (.*)", warning)
        if match is None:
            unexpected.append(warning)
            continue
        code, path, line, column, message = match.groups()
        source = Path(path).resolve()
        if not source.is_relative_to(root) or not source.is_file():
            unexpected.append(warning)
            continue
        key = (code, str(source.relative_to(root)), int(line), int(column), message)
        item = indexed.get(key)
        if item is None or hashlib.sha256(source.read_bytes()).hexdigest() != item["source_sha256"]:
            unexpected.append(warning)
            continue
        reviewed[warning] = item["reason"]
    return reviewed, unexpected


def review_warnings(warnings, root: Path, manifest: Path):
    return _review_entries(warnings, root, json.loads(manifest.read_text()))


def scope_sha256(scope):
    encoded = json.dumps(scope, sort_keys=True, separators=(',', ':'),
                         ensure_ascii=True, allow_nan=False).encode('utf-8')
    return hashlib.sha256(encoded).hexdigest()


def review_profile_warnings(warnings, root: Path, manifest: Path, scope):
    contents = json.loads(manifest.read_text())
    profiles = contents.get('profiles')
    if not isinstance(profiles, list):
        raise ValueError('invalid diagnostic profiles')
    additional = manifest.with_name(manifest.stem + '_additional.json')
    if additional.is_file():
        extra = json.loads(additional.read_text()).get('profiles')
        if not isinstance(extra, list):
            raise ValueError('invalid additional diagnostic profiles')
        profiles = profiles + extra
    digests, names = set(), set()
    for profile in profiles:
        if not isinstance(profile, dict):
            raise ValueError('invalid diagnostic profile')
        digest, name = profile.get('scope_sha256'), profile.get('name')
        if not isinstance(digest, str) or re.fullmatch(r'[0-9a-f]{64}', digest) is None:
            raise ValueError('invalid diagnostic scope digest')
        if not isinstance(name, str) or not name.strip():
            raise ValueError('invalid diagnostic profile name')
        if digest in digests or name in names:
            raise ValueError('duplicate diagnostic profile')
        digests.add(digest); names.add(name)
    digest = scope_sha256(scope)
    matched = [profile for profile in profiles if profile['scope_sha256'] == digest]
    migrated = False
    if not matched:
        migration_path = manifest.with_name('reviewed_frontend_migration.json')
        if migration_path.is_file():
            records = json.loads(migration_path.read_text())['profiles']
            records = [record for record in records if record['scope_sha256'] == digest]
            if len(records) > 1:
                raise ValueError('duplicate migration scope')
            if records:
                record = records[0]
                matched = [profile for profile in profiles if profile['name'] == record['source_profile']
                           and scope_sha256(profile) == record['source_profile_sha256']]
                migrated = True
    if not matched:
        return None, {}, list(warnings)
    profile = matched[0]
    name = profile['name']
    summary = {key: scope[key] for key in ('top', 'simulator_kind', 'simulator_sha256',
                                            'testbench_sha256', 'parameters')}
    if profile.get('scope_summary') != summary:
        raise ValueError('diagnostic profile summary differs from scope')
    reviewed, unexpected = _review_entries(warnings, root, profile, migrated_monitors=migrated)
    return name, reviewed, unexpected
