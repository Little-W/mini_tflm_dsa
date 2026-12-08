#!/usr/bin/env python3
"""Exhaustively check the three-bit stage-valid transition relation."""
import json


def step(bits, start, fire):
    current = [(bits >> i) & 1 for i in range(3)]
    nxt = current[:]
    if fire:
        nxt[2] = 0
    if current[1] and not current[2]:
        nxt[2], nxt[1] = 1, 0
    if current[0] and not current[1]:
        nxt[1], nxt[0] = 1, 0
    if start:
        nxt[0] = 1
    return sum(bit << i for i, bit in enumerate(nxt))


def main():
    reachable = {0}
    transitions = set()
    while True:
        updated = set(reachable)
        for bits in reachable:
            assert bits.bit_count() <= 1
            for start in (0, 1):
                for fire in (0, 1):
                    if (start and bits != 0) or (fire and not bits & 4):
                        continue
                    nxt = step(bits, start, fire)
                    assert nxt.bit_count() <= 1
                    transitions.add((bits, start, fire, nxt))
                    updated.add(nxt)
        if updated == reachable:
            break
        reachable = updated
    # The top-level ready register clears at acceptance and otherwise captures
    # conditions which include all three valid bits being clear.
    top_reachable = {(0, 0)}
    top_transitions = set()
    while True:
        updated = set(top_reachable)
        for bits, ready in top_reachable:
            assert bits.bit_count() <= 1
            assert not (ready and bits)
            for request in (0, 1):
                for other_conditions in (0, 1):
                    for fire in (0, 1):
                        if fire and not bits & 4:
                            continue
                        accept = ready and request
                        next_bits = step(bits, accept, fire)
                        next_ready = 0 if accept else int(bits == 0 and other_conditions)
                        assert next_bits.bit_count() <= 1
                        assert not (next_ready and next_bits)
                        updated.add((next_bits, next_ready))
                        top_transitions.add((bits, ready, request, other_conditions, fire, next_bits, next_ready))
        if updated == top_reachable:
            break
        top_reachable = updated
    print(json.dumps({'passed': True, 'reset_state': 0, 'reachable_states': sorted(reachable),
                      'transition_count': len(transitions),
                      'top_reachable_valid_and_ready': sorted(top_reachable),
                      'top_transition_count': len(top_transitions),
                      'assumptions': ['stage2 fire requires valid[2]',
                                      'task_accept_conditions implies all valid bits are zero',
                                      'accepted start clears the registered ready']}))


if __name__ == '__main__':
    main()
