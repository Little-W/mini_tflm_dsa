#!/usr/bin/env python3
"""Prepare isolated attribute variants of both kernel group-step implementations."""
import argparse
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'veri/sim'))
from build_paths import resolve_build_directory


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    out = resolve_build_directory(args.out)
    if out == (ROOT / 'build').resolve() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        parser.error('output directory must be empty and below build')
    inputs = {
        'reference': ROOT / 'rtl/npu/loaders/kernel/kernel_group_step.sv',
        'candidate': Path(__file__).resolve().parent / 'kernel_group_step_candidate.sv',
    }
    out.mkdir(parents=True, exist_ok=True)
    manifest = {'inputs': {}, 'variants': {}}
    for label, path in inputs.items():
        text = path.read_text()
        manifest['inputs'][str(path)] = hashlib.sha256(path.read_bytes()).hexdigest()
        module_name = 'kernel_group_step' if label == 'reference' else 'kernel_group_step_candidate'
        module = 'module ' + module_name + ' #('
        hierarchy = '(* keep_hierarchy = "yes" *)\n'
        dsp = '(* use_dsp = "yes" *) '
        if text.count(module) != 1 or text.count(hierarchy) != (label == 'reference') or text.count(dsp) != (label == 'reference'):
            raise RuntimeError(f'unexpected attribute or module declaration in {path}')
        neutral = text.replace(hierarchy, '').replace(dsp, '')
        for keep in (0, 1):
            for use_dsp in (0, 1):
                name = f'{label}_k{keep}_d{use_dsp}'
                content = neutral.replace(module, ('(* keep_hierarchy = "yes" *)\n' if keep else '') +
                                          'module ' + name + ' #(', 1)
                if use_dsp:
                    port = 'output logic [p_width-1:0] o_product'
                    if content.count(port) != 1:
                        raise RuntimeError(f'unexpected output declaration in {path}')
                    content = content.replace(port, dsp + port, 1)
                target = out / (name + '.sv')
                target.write_text(content)
                manifest['variants'][name] = {'keep_hierarchy': bool(keep), 'use_dsp': bool(use_dsp),
                                              'sha256': hashlib.sha256(target.read_bytes()).hexdigest()}
    (out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print(json.dumps({'directory': str(out), 'variants': len(manifest['variants'])}))


if __name__ == '__main__':
    main()
