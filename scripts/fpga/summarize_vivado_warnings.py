#!/usr/bin/env python3
"""Summarize warning messages printed in Vivado logs without loading whole files."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re


MESSAGE = re.compile(r'^\s*(CRITICAL WARNING|WARNING):\s*\[([^]]+)\]\s*(.*)$')
SUPPRESSED = re.compile(r"Message '([^']+)' appears .*further instances .*disabled", re.I)


def summarize(path, sample_limit=3):
    counts = Counter()
    samples = {}
    suppressed = set()
    with Path(path).open(encoding='utf-8', errors='replace') as stream:
        for line_number, line in enumerate(stream, 1):
            match = MESSAGE.match(line)
            if match:
                severity, code, text = match.groups()
                key = (severity, code)
                counts[key] += 1
                entries = samples.setdefault(key, [])
                if len(entries) < sample_limit:
                    entries.append({'line': line_number, 'message': text.rstrip()})
            suppressed_match = SUPPRESSED.search(line)
            if suppressed_match:
                suppressed.add(suppressed_match.group(1))
    return {'log': str(Path(path).resolve()), 'messages': [
        {'severity': severity, 'code': code, 'printed_count': count,
         'further_messages_suppressed': code in suppressed, 'samples': samples[(severity, code)]}
        for (severity, code), count in sorted(counts.items(), key=lambda item: (-item[1], item[0]))
    ]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('logs', nargs='+', type=Path)
    parser.add_argument('--samples', type=int, default=3)
    parser.add_argument('--out', type=Path)
    args = parser.parse_args()
    if args.samples < 0:
        parser.error('--samples must be nonnegative')
    try:
        result = [summarize(path, args.samples) for path in args.logs]
    except OSError as error:
        parser.error(str(error))
    text = json.dumps(result, indent=2, ensure_ascii=False) + '\n'
    if args.out:
        args.out.write_text(text, encoding='utf-8')
    print(text, end='')


if __name__ == '__main__':
    main()
