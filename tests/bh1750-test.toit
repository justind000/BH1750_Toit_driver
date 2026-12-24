// Copyright (C) 2026 Toit contributors.
// Use of this source code is governed by an MIT-style license that can be found
// in the LICENSE file.

import expect show *
import serial

import ..src.bh1750

class FakeSensor implements serial.Device:
  value/int := 0
  registers -> serial.Registers: throw "UNIMPLEMENTED"
  read amount/int -> ByteArray: return #[value >> 8, value & 0xff]
  write bytes/ByteArray -> none:

main:
  sensor := FakeSensor
  driver := Driver sensor BH1750-CONTINUOUS-HIGH-RES-MODE
  // The second value is the example of the data sheet: 0x8390 are 28067 lux.
  [[0x00ff, 212.5], [0x8390, 28067.0], [0xffff, 54612.5]].do:
    sensor.value = it[0]
    lux := driver.lux
    expect (lux - it[1]).abs < 1.0 --message="expected $it[1], got $lux"
