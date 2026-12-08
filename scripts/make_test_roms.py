#!/usr/bin/env python3
"""Writes tiny homemade test files (no game code from anyone else) for the simulator test:
  Test Game.gba        a GBA ROM that loops forever
  Fake e-Reader.gba    the same loop, with the e-Reader's game code so the e-Reader path is used
  Test Program.sav     a 128 KB flash save shaped like an e-Reader save holding a program
  Test GB.gb           a Game Boy ROM that loops forever
"""
import os
import struct
import sys

out = sys.argv[1] if len(sys.argv) > 1 else "testroms"
os.makedirs(out, exist_ok=True)


def gba(title: bytes, code: bytes, size: int) -> bytes:
    rom = bytearray(b"\xff" * size)
    rom[0:4] = struct.pack("<I", 0xEA00002E)  # b 0xC0 (byte 3 is 0xEA)
    rom[4:0xA0] = bytes(0x9C)                 # logo area (not checked with the built-in BIOS)
    rom[0xA0:0xAC] = title.ljust(12, b"\0")[:12]
    rom[0xAC:0xB0] = code
    rom[0xB0:0xB2] = b"01"
    rom[0xB2] = 0x96
    rom[0xB3:0xBD] = bytes(10)
    rom[0xBD] = (-(sum(rom[0xA0:0xBD]) + 0x19)) & 0xFF
    rom[0xBE:0xC0] = bytes(2)
    # Turn on sound channel 1 with a steady tone, then loop forever
    def ldr(rd, at, lit):
        return 0xE59F0000 | (rd << 12) | (lit - (at + 8))

    def strh(rd, rn, imm):
        return 0xE1C000B0 | (rn << 16) | (rd << 12) | ((imm >> 4) << 8) | (imm & 0xF)

    lit = 0xF0
    literals = [0x04000000, 0x0080, 0xFF77, 0x0002, 0xF080, 0x8600]
    code = [ldr(0, 0xC0, lit)]
    at = 0xC4
    for value_index, reg in zip(range(1, 6), [0x84, 0x80, 0x82, 0x62, 0x64]):
        code.append(ldr(1, at, lit + 4 * value_index))
        code.append(strh(1, 0, reg))
        at += 8
    code.append(0xEAFFFFFE)  # b . (loop forever)
    assert 0xC0 + 4 * len(code) <= lit
    for i, word in enumerate(code):
        rom[0xC0 + 4 * i:0xC4 + 4 * i] = struct.pack("<I", word)
    for i, word in enumerate(literals):
        rom[lit + 4 * i:lit + 4 + 4 * i] = struct.pack("<I", word)
    return bytes(rom)


def gb() -> bytes:
    rom = bytearray(32768)
    rom[0x100:0x104] = bytes([0x00, 0xC3, 0x50, 0x01])  # nop; jp 0x150
    rom[0x134:0x13E] = b"TESTGAME\0\0"
    rom[0x147] = 0x00  # ROM only
    rom[0x150:0x153] = bytes([0x18, 0xFE, 0x00])  # jr -2 (loop forever)
    chk = 0
    for b in rom[0x134:0x14D]:
        chk = (chk - b - 1) & 0xFF
    rom[0x14D] = chk
    return bytes(rom)


def ereader_save() -> bytes:
    data = bytearray(b"\xff" * 0x20000)
    data[0xD000:0xD000 + 18] = b"Card-E Reader 2001"
    data[0xE000:0xE000 + 18] = b"Card-E Reader 2001"
    data[0x10000:0x10004] = bytes(4)
    data[0x10004:0x10004 + 12] = b"Test Program"
    data[0x10004 + 12] = 0
    return bytes(data)


with open(os.path.join(out, "Test Game.gba"), "wb") as f:
    f.write(gba(b"TESTGAME", b"TEST", 0x100000))
with open(os.path.join(out, "Fake e-Reader.gba"), "wb") as f:
    f.write(gba(b"CARDE READER", b"PSAE", 0x800000))
with open(os.path.join(out, "Fake e-Reader Plus.gba"), "wb") as f:
    f.write(gba(b"CARDE READER", b"PEAJ", 0x800000))
with open(os.path.join(out, "Test Program.sav"), "wb") as f:
    f.write(ereader_save())
with open(os.path.join(out, "Test GB.gb"), "wb") as f:
    f.write(gb())
print("wrote test files to", out)
