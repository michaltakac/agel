//! An SD card on an SD Host Controller, by programmed I/O: the research
//! kernel's Raspberry Pi driver (`boot/kernel/src/user.rs`), as a domain
//! on seL4 holds it.

use crate::protocol::disk;
use crate::sys::{read, write};

mod register {
    /// Block size (low half) and block count (high half).
    pub const BLOCK: usize = 0x04;
    pub const ARGUMENT: usize = 0x08;
    /// Transfer mode (low half) and command (high half).
    pub const COMMAND: usize = 0x0c;
    /// Four words of response.
    pub const RESPONSE: usize = 0x10;
    pub const BUFFER: usize = 0x20;
    pub const PRESENT_STATE: usize = 0x24;
    /// Host control 1, power control, block gap and wakeup, one byte each.
    pub const HOST_CONTROL: usize = 0x28;
    /// Clock control (low half), timeout control and software reset.
    pub const CLOCK_CONTROL: usize = 0x2c;
    /// Normal (low half) and error (high half) interrupt status.
    pub const INTERRUPT_STATUS: usize = 0x30;
    pub const INTERRUPT_STATUS_ENABLE: usize = 0x34;
    pub const INTERRUPT_SIGNAL_ENABLE: usize = 0x38;

    pub const STATE_COMMAND_INHIBIT: u32 = 1 << 0;
    pub const STATE_DATA_INHIBIT: u32 = 1 << 1;
    pub const STATE_CARD_INSERTED: u32 = 1 << 16;

    /// Software reset for all, in the byte at 0x2f.
    pub const RESET_ALL: u32 = 1 << 24;
    pub const CLOCK_INTERNAL_ENABLE: u32 = 1 << 0;
    pub const CLOCK_INTERNAL_STABLE: u32 = 1 << 1;
    pub const CLOCK_SD_ENABLE: u32 = 1 << 2;
    /// The largest data timeout, in the byte at 0x2e.
    pub const TIMEOUT_LONGEST: u32 = 0xe << 16;
    /// The clock divider field, base clock over twice this.
    pub const fn divider(value: u32) -> u32 {
        (value & 0xff) << 8
    }
    /// Bus power on at 3.3 V, in the byte at 0x29.
    pub const POWER_ON_3V3: u32 = 0x0f << 8;

    pub const INT_COMMAND_COMPLETE: u32 = 1 << 0;
    pub const INT_TRANSFER_COMPLETE: u32 = 1 << 1;
    pub const INT_BUFFER_WRITE_READY: u32 = 1 << 4;
    pub const INT_BUFFER_READ_READY: u32 = 1 << 5;
    pub const INT_ERROR: u32 = 1 << 15;

    /// Command flags, in the command half-word.
    pub const RESPONSE_NONE: u32 = 0;
    pub const RESPONSE_136: u32 = 1;
    pub const RESPONSE_48: u32 = 2;
    pub const RESPONSE_48_BUSY: u32 = 3;
    pub const CHECK_CRC: u32 = 1 << 3;
    pub const CHECK_INDEX: u32 = 1 << 4;
    pub const DATA_PRESENT: u32 = 1 << 5;
    /// Transfer mode: the card sends.
    pub const TRANSFER_READ: u32 = 1 << 4;

    pub const GO_IDLE_STATE: u32 = 0;
    pub const ALL_SEND_CID: u32 = 2;
    pub const SEND_RELATIVE_ADDR: u32 = 3;
    pub const SELECT_CARD: u32 = 7;
    pub const SEND_IF_COND: u32 = 8;
    pub const SEND_CSD: u32 = 9;
    pub const READ_SINGLE_BLOCK: u32 = 17;
    pub const WRITE_BLOCK: u32 = 24;
    pub const SD_SEND_OP_COND: u32 = 41;
    pub const APP_CMD: u32 = 55;

    /// Register polls before a step is reported as timed out: well inside
    /// the driver's tick budget on an emulated machine.
    pub const POLL_LIMIT: usize = 4_000_000;
}

/// What the card said about itself at initialization.
#[derive(Clone, Copy)]
struct Card {
    /// In 512-byte sectors.
    capacity: u64,
    /// A high-capacity card is addressed by sector, a standard one by byte.
    high_capacity: bool,
}

/// Wait until `mask` is set in the interrupt status, clear it, and say
/// so; an error interrupt or the poll limit is the failure it names.
unsafe fn sd_wait(mmio: usize, mask: u32) -> Result<(), u64> {
    let mut polls = 0;
    loop {
        let status = unsafe { read(mmio, register::INTERRUPT_STATUS) };
        if status & register::INT_ERROR != 0 {
            unsafe { write(mmio, register::INTERRUPT_STATUS, status) };
            return Err(disk::DEVICE_ERROR);
        }
        if status & mask != 0 {
            unsafe { write(mmio, register::INTERRUPT_STATUS, mask) };
            return Ok(());
        }
        polls += 1;
        if polls > register::POLL_LIMIT {
            return Err(disk::TIMEOUT);
        }
    }
}

/// Issue one command and return its first response word.
unsafe fn sd_command(
    mmio: usize,
    index: u32,
    argument: u32,
    flags: u32,
    transfer: u32,
) -> Result<u32, u64> {
    let mut polls = 0;
    while unsafe { read(mmio, register::PRESENT_STATE) }
        & (register::STATE_COMMAND_INHIBIT | register::STATE_DATA_INHIBIT)
        != 0
    {
        polls += 1;
        if polls > register::POLL_LIMIT {
            return Err(disk::BUSY);
        }
    }
    unsafe {
        write(mmio, register::INTERRUPT_STATUS, 0xffff_ffff);
        write(mmio, register::ARGUMENT, argument);
        write(
            mmio,
            register::COMMAND,
            (index << 24) | (flags << 16) | transfer,
        );
        sd_wait(mmio, register::INT_COMMAND_COMPLETE)?;
        Ok(read(mmio, register::RESPONSE))
    }
}

/// Set the SD clock divider with the clock stopped, and wait for it.
unsafe fn sd_clock(mmio: usize, divider: u32) -> Result<(), u64> {
    unsafe {
        write(
            mmio,
            register::CLOCK_CONTROL,
            register::TIMEOUT_LONGEST
                | register::divider(divider)
                | register::CLOCK_INTERNAL_ENABLE,
        );
    }
    let mut polls = 0;
    while unsafe { read(mmio, register::CLOCK_CONTROL) } & register::CLOCK_INTERNAL_STABLE == 0 {
        polls += 1;
        if polls > register::POLL_LIMIT {
            return Err(disk::BUSY);
        }
    }
    unsafe {
        let control = read(mmio, register::CLOCK_CONTROL);
        write(
            mmio,
            register::CLOCK_CONTROL,
            control | register::CLOCK_SD_ENABLE,
        );
    }
    Ok(())
}

/// Bring the controller and the card up: reset, power, a slow clock, then
/// the identification sequence, then a faster clock and 512-byte blocks.
unsafe fn sd_initialize(mmio: usize) -> Result<Card, u64> {
    unsafe { write(mmio, register::CLOCK_CONTROL, register::RESET_ALL) };
    let mut polls = 0;
    while unsafe { read(mmio, register::CLOCK_CONTROL) } & register::RESET_ALL != 0 {
        polls += 1;
        if polls > register::POLL_LIMIT {
            return Err(disk::BUSY);
        }
    }
    unsafe {
        write(mmio, register::HOST_CONTROL, register::POWER_ON_3V3);
        sd_clock(mmio, 0x80)?;
        // Every status is recorded and none signals: the driver polls.
        write(mmio, register::INTERRUPT_STATUS_ENABLE, 0xffff_ffff);
        write(mmio, register::INTERRUPT_SIGNAL_ENABLE, 0);
        if read(mmio, register::PRESENT_STATE) & register::STATE_CARD_INSERTED == 0 {
            return Err(disk::ABSENT);
        }
        sd_command(mmio, register::GO_IDLE_STATE, 0, register::RESPONSE_NONE, 0)?;
        // A card that answers CMD8 speaks version 2 and may be high capacity.
        let version_2 = sd_command(
            mmio,
            register::SEND_IF_COND,
            0x1aa,
            register::RESPONSE_48 | register::CHECK_CRC | register::CHECK_INDEX,
            0,
        )
        .is_ok_and(|response| response & 0xfff == 0x1aa);
        let mut tries = 0;
        let ocr = loop {
            sd_command(
                mmio,
                register::APP_CMD,
                0,
                register::RESPONSE_48 | register::CHECK_CRC | register::CHECK_INDEX,
                0,
            )?;
            let ocr = sd_command(
                mmio,
                register::SD_SEND_OP_COND,
                if version_2 { 0x40ff_8000 } else { 0x00ff_8000 },
                register::RESPONSE_48,
                0,
            )?;
            if ocr & (1 << 31) != 0 {
                break ocr;
            }
            tries += 1;
            if tries > 10_000 {
                return Err(disk::TIMEOUT);
            }
        };
        let high_capacity = ocr & (1 << 30) != 0;
        sd_command(
            mmio,
            register::ALL_SEND_CID,
            0,
            register::RESPONSE_136 | register::CHECK_CRC,
            0,
        )?;
        let rca = sd_command(
            mmio,
            register::SEND_RELATIVE_ADDR,
            0,
            register::RESPONSE_48 | register::CHECK_CRC | register::CHECK_INDEX,
            0,
        )? & 0xffff_0000;
        sd_command(
            mmio,
            register::SEND_CSD,
            rca,
            register::RESPONSE_136 | register::CHECK_CRC,
            0,
        )?;
        // The response words hold the CSD less its CRC byte: word 1 is
        // CSD[71:40], word 2 CSD[103:72], word 3 CSD[127:104].
        let word1 = read(mmio, register::RESPONSE + 4);
        let word2 = read(mmio, register::RESPONSE + 8);
        let word3 = read(mmio, register::RESPONSE + 12);
        let capacity = if word3 >> 30 == 1 {
            // Version 2: C_SIZE is CSD[69:48], in 512 KiB units.
            (u64::from((word1 >> 8) & 0x3f_ffff) + 1) * 1024
        } else {
            // Version 1: C_SIZE is CSD[73:62], C_SIZE_MULT CSD[49:47] and
            // READ_BL_LEN CSD[83:80]; bytes are (C_SIZE + 1) << (MULT + 2 + BL_LEN).
            let c_size = ((word2 & 3) << 10) | (word1 >> 22);
            let mult = (word1 >> 7) & 7;
            let block_length = (word2 >> 8) & 0xf;
            (u64::from(c_size) + 1) << (mult + 2 + block_length) >> 9
        };
        sd_command(
            mmio,
            register::SELECT_CARD,
            rca,
            register::RESPONSE_48_BUSY | register::CHECK_CRC | register::CHECK_INDEX,
            0,
        )?;
        // Base clock over eight for transfers: safe on every board.
        sd_clock(mmio, 4)?;
        write(mmio, register::BLOCK, 512 | (1 << 16));
        Ok(Card {
            capacity,
            high_capacity,
        })
    }
}

/// Move one sector between the card and the block area, a word at a time
/// through the controller's buffer.
unsafe fn sd_transfer(mmio: usize, card: Card, lba: u64, block: *mut u8, reading: bool) -> u64 {
    let address = if card.high_capacity {
        lba as u32
    } else {
        (lba * 512) as u32
    };
    let (index, transfer, ready) = if reading {
        (
            register::READ_SINGLE_BLOCK,
            register::TRANSFER_READ,
            register::INT_BUFFER_READ_READY,
        )
    } else {
        (register::WRITE_BLOCK, 0, register::INT_BUFFER_WRITE_READY)
    };
    unsafe {
        write(mmio, register::BLOCK, 512 | (1 << 16));
        if let Err(status) = sd_command(
            mmio,
            index,
            address,
            register::RESPONSE_48
                | register::CHECK_CRC
                | register::CHECK_INDEX
                | register::DATA_PRESENT,
            transfer,
        ) {
            return status;
        }
        if let Err(status) = sd_wait(mmio, ready) {
            return status;
        }
        for word in 0..512 / 4 {
            let at = block.add(word * 4);
            if reading {
                let value = read(mmio, register::BUFFER);
                for (offset, byte) in value.to_le_bytes().iter().enumerate() {
                    at.add(offset).write_volatile(*byte);
                }
            } else {
                let mut bytes = [0_u8; 4];
                for (offset, byte) in bytes.iter_mut().enumerate() {
                    *byte = at.add(offset).read_volatile();
                }
                write(mmio, register::BUFFER, u32::from_le_bytes(bytes));
            }
        }
        match sd_wait(mmio, register::INT_TRANSFER_COMPLETE) {
            Ok(()) => disk::OK,
            Err(status) => status,
        }
    }
}

/// The card in whichever controller has one.
pub struct Sd {
    mmio: usize,
    card: Card,
}

impl Sd {
    /// # Safety
    /// Each of `controllers` must be a mapped SD host controller.
    pub unsafe fn new(controllers: &[usize]) -> Result<Self, u64> {
        let mut outcome = Err(disk::ABSENT);
        for mmio in controllers.iter().copied() {
            // Safety: the caller's.
            match unsafe { sd_initialize(mmio) } {
                Ok(card) => return Ok(Self { mmio, card }),
                Err(status) => outcome = Err(status),
            }
        }
        outcome
    }

    #[must_use]
    pub fn sectors(&self) -> u64 {
        self.card.capacity
    }

    pub fn read(&mut self, sector: u64, into: &mut [u8]) -> u64 {
        for (index, block) in into.as_chunks_mut::<512>().0.iter_mut().enumerate() {
            let at = sector + index as u64;
            // Safety: a whole block, in a controller `new` was given.
            let status = unsafe { sd_transfer(self.mmio, self.card, at, block.as_mut_ptr(), true) };
            if status != disk::OK {
                return status;
            }
        }
        disk::OK
    }

    pub fn write(&mut self, sector: u64, from: &[u8]) -> u64 {
        for (index, block) in from.as_chunks::<512>().0.iter().enumerate() {
            let at = sector + index as u64;
            // Safety: as `read`; a write only reads the block.
            let status =
                unsafe { sd_transfer(self.mmio, self.card, at, block.as_ptr().cast_mut(), false) };
            if status != disk::OK {
                return status;
            }
        }
        disk::OK
    }

    /// A write has completed before it is answered.
    pub fn flush(&mut self) -> u64 {
        disk::OK
    }
}
