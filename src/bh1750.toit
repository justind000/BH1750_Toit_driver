// Copyright (C) 2021 Toitware ApS. All rights reserved.
// Use of this source code is governed by a MIT-style license that can be found
// in the LICENSE file.
// This is a derived work from work Copyright (C) 2021 Justin Decker. All rights
// reserved.  Use of that source code is governed by the same MIT-style license
// which can be found in the LICENSE file.

import log
import binary
import serial.device as serial
import serial.registers as registers

// Datasheet: https://www.mouser.com/datasheet/2/348/bh1750fvi-e-186247.pdf

/**
Driver for the BH1750 ambient light sensor.
*/
class Bh1750:
  // Public
  static I2C-ADDRESS                 ::= 0x23
  static I2C-ADDRESS-ALT             ::= 0x5C

  static POWER-DOWN                  ::= 0b0000_0000
  static POWER-ON                    ::= 0b0000_0001

  /** $RESET: Reset data register value - not accepted in POWER_DOWN mode */
  static RESET                       ::= 0b0000_0111

  /** $CONTINUOUS-HIGH-RES-MODE-2: 0.5 lx resolution - typically 120ms. */
  static CONTINUOUS-HIGH-RES-MODE-2  ::= 0b0001_0001

  /** $CONTINUOUS-HIGH-RES-MODE:   1.0 lx resolution - typically 120ms. */
  static CONTINUOUS-HIGH-RES-MODE    ::= 0b0001_0000

  /** $CONTINUOUS-LOW-RES-MODE:    4.0 lx resolution - typicaly 16ms */
  static CONTINUOUS-LOW-RES-MODE     ::= 0b0001_0011

  /** $ONE-TIME-HIGH-RES-MODE-2:   0.5 lx resolution - typically 120ms - then power down. */
  static ONE-TIME-HIGH-RES-MODE-2    ::= 0b0010_0001

  /** $ONE-TIME-HIGH-RES-MODE:     1.0 lx resolution - typically 120ms - then power down. */
  static ONE-TIME-HIGH-RES-MODE      ::= 0b0010_0000

  /** $ONE-TIME-LOW-RES-MODE:      4.0 lx resolution - typically 16ms - then power down. */
  static ONE-TIME-LOW-RES-MODE       ::= 0b0010_0011

  static MTREG-DEFAULT               ::= 69.0
  static MTREG-MIN                   ::= 31.0
  static MTREG-MAX                   ::= 254.0

  static CORRECTION-FACTOR-DEFAULT   ::= 1.2
  static CORRECTION-FACTOR-MIN       ::= 0.96
  static CORRECTION-FACTOR-MAX       ::= 1.44


  // Private Variables
  dev_/serial.Device       := ?
  reg_/registers.Registers := ?
  logger_/log.Logger       := ?
  mode_/int                := 0
  mtreg_/float             := 0.0
  wait-time-ms_/int        := 0
  stale_/bool              := false
  correction-factor_/float := 0.0

  constructor device/serial.Device --logger/log.Logger=(log.default.with-name "bh1750"):
    logger_       = logger
    dev_          = device
    reg_          = device.registers
    recalculate-wait-time-ms_
    power-on
    reset
    set-correction-factor CORRECTION-FACTOR-DEFAULT
    set-mode CONTINUOUS-HIGH-RES-MODE
    set-mtreg MTREG-DEFAULT

  /**
    $power-on: Powers on the device
  */
  power-on -> none:
    dev_.write #[POWER-ON]

  /**
    $power-off: Powers off the device
  */
  power-off -> none:
    dev_.write #[POWER-DOWN]

  /**
    $reset: Resets the device and clears values
  */
  reset -> none:
    dev_.write #[RESET]

  /**
    $set-correction-factor: sets correction factor for reads.

    Typical value is 1.2 but can range from 0.96 to 1.44. See the data sheet (p.2,
    Measurement Accuracy) for more information.
  */
  set-correction-factor factor/float -> none:
    assert: CORRECTION-FACTOR-MIN <= factor <= CORRECTION-FACTOR-MAX
    correction-factor_ = factor

  /**
    $get-correction-factor: gets correction factor. See $set-correction-factor.
  */
  get-correction-factor -> float:
    return correction-factor_

  /**
    $set-mtreg: set the Measurement/Time (integration-time/sensitivity) register.
    See README.md.
  */
  set-mtreg mtreg/float -> none:
    assert: MTREG-MIN <= mtreg <= MTREG-MAX
    mtreg_ = mtreg
    dev_.write #[(0b01000_000 | (mtreg_.to-int >> 5))]   // high bits
    dev_.write #[(0b011_00000 | (mtreg_.to-int & 0x1F))] // low bits
    recalculate-wait-time-ms_
    dev_.write #[mode_]                                  // Ensures effective immediately
    stale_ = true

  /**
    $get-mtreg: gets the Measurement/Time (integration-time/sensitivity) register.
    See README.md.
  */
  get-mtreg -> float:
    return mtreg_

  /**
    $set-mode: set the mode (select from the constants).
  */
  set-mode mode/int -> none:
    mode_ = mode
    dev_.write #[mode_]
    recalculate-wait-time-ms_
    stale_ = true

  /**
    $read-lux: return ambient light level

    Takes care of issues such as priming and the specific mode requiring / 2
  */
  read-lux -> float:
    // If config changed (stale_=true) prime by reading once
    if stale_:
      if mode_ == ONE-TIME-HIGH-RES-MODE
          or mode_ == ONE-TIME-HIGH-RES-MODE-2
          or mode_ == ONE-TIME-LOW-RES-MODE:
        dev_.write #[mode_]
      sleep --ms=wait-time-ms_
      throw-away := dev_.read 2   // discard
      stale_ = false

    // If using ONE-TIME modes, mode must be re-issued before each read:
    if mode_ == ONE-TIME-HIGH-RES-MODE
        or mode_ == ONE-TIME-HIGH-RES-MODE-2
        or mode_ == ONE-TIME-LOW-RES-MODE:
      dev_.write #[mode_]

    sleep --ms=wait-time-ms_

    data := dev_.read 2
    level := (data[0] << 8) | data[1]
    lux/float := (level.to-float / correction-factor_) * (MTREG-DEFAULT / mtreg_)

    if (mode_ == CONTINUOUS-HIGH-RES-MODE-2) or (mode_ == ONE-TIME-HIGH-RES-MODE-2):
      lux /= 2.0

    //logger_.debug "read-lux: measured $(lux) lux"
    return lux

  /**
    $recalculate-wait-time-ms_: recalculate the wait time for a read
  */
  recalculate-wait-time-ms_ -> none:
    // Wait for integration to complete.
    base-ms := (mode_ == CONTINUOUS-LOW-RES-MODE or mode_ == ONE-TIME-LOW-RES-MODE) ? 16 : 120

    // Scale time by mtreg_/69.0 (DEFAULT)
    scale/float := mtreg_ / MTREG-DEFAULT
    time-ms/int := (base-ms * scale).ceil.to-int

    // Enforce minimums
    if time-ms < 16: time-ms = 16
    // Hi-res modes can take up to ~180 ms per datasheet; give them headroom
    if (base-ms >= 120) and (time-ms < 180): time-ms = 180

    // Store the value
    wait-time-ms_ = time-ms
