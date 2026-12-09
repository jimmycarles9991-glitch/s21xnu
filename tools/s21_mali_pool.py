"""Expand a known 2 MiB S21 Mali carveout to 4 MiB in the ADT."""
import struct

import adt

MIB = 1 << 20
OLD_SIZE = 2 * MIB
NEW_SIZE = 4 * MIB
PROPERTY = 's21-mali-pool'


def expand(blob, scratch):
    root, consumed = adt.parse(blob)
    if consumed != len(blob):
        raise ValueError('trailing data in ADT')
    chosen, = [n for n in root.children if n.name == 'chosen']
    pram, = [n for n in root.children if n.name == 'pram']
    dram_base, = struct.unpack('<Q', chosen.prop('dram-base'))
    dram_size, = struct.unpack('<Q', chosen.prop('dram-size'))
    panic_base, panic_size = struct.unpack('<QQ', pram.prop('reg'))
    panic_length, = struct.unpack('<I', chosen.prop('embedded-panic-log-size'))
    shift = NEW_SIZE - OLD_SIZE
    if (chosen.prop(PROPERTY) is not None or scratch % MIB or
            dram_base + dram_size != panic_base or
            panic_size != MIB or panic_size != panic_length or
            panic_base + panic_size != scratch or dram_size <= shift):
        raise ValueError('unexpected S21 DRAM/panic/scratch layout')
    new_scratch = scratch - shift
    chosen.props = [(name, flags, struct.pack('<Q', dram_size - shift)
                     if name == 'dram-size' else value)
                    for name, flags, value in chosen.props]
    chosen.props.append((PROPERTY, 0, struct.pack('<QQ', new_scratch, NEW_SIZE)))
    pram.props = [(name, flags, struct.pack('<QQ', panic_base - shift, panic_size)
                   if name == 'reg' else value)
                  for name, flags, value in pram.props]
    return adt.serialize(root), new_scratch


if __name__ == '__main__':
    import argparse
    from pathlib import Path

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('input', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--scratch', required=True, type=lambda value: int(value, 0))
    args = parser.parse_args()
    try:
        blob, start = expand(args.input.read_bytes(), args.scratch)
    except (ValueError, struct.error, TypeError) as err:
        parser.error(str(err))
    args.output.write_bytes(blob)
    print(f'gpu_scratch={start:#x} mali_pages={NEW_SIZE // 4096}')
