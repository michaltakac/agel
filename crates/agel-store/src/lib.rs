//! The file store of Agel OS.
//!
//! Files live in memory; every change is first one record appended to a log
//! on a block device and flushed. Opening the store replays the log. A
//! record that was being written when the power went is incomplete, fails
//! its checksum, and is where the log ends: the change it carried never
//! happened, and every change before it did.
//!
//! The device is laid out as a superblock, a **seed** (a log written when
//! the disk image was made, never written again), and two **halves**. One
//! half holds the live log. When it fills, the live files are written to
//! the other half as a fresh log, and that half's header, written last,
//! makes it the live one.
#![cfg_attr(not(feature = "std"), no_std)]

extern crate alloc;

use alloc::collections::{BTreeMap, BTreeSet};
use alloc::string::{String, ToString};
use alloc::vec::Vec;
use core::fmt;

pub const SECTOR: usize = 512;
const SUPER_MAGIC: &[u8; 8] = b"AGELOS01";
const HALF_MAGIC: &[u8; 8] = b"AGELHALF";
const RECORD_MAGIC: u32 = 0x4345_5241;
const HEADER: usize = 32;
/// Sectors moved per device request.
const CHUNK: usize = 128;
/// The longest path a record may name.
const MAX_PATH: usize = 4096;

/// A device of 512-byte sectors. Buffers are whole sectors.
pub trait Disk {
    fn read(&mut self, sector: u64, into: &mut [u8]) -> Result<(), StoreError>;
    fn write(&mut self, sector: u64, from: &[u8]) -> Result<(), StoreError>;
    fn flush(&mut self) -> Result<(), StoreError>;
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StoreError {
    /// The device refused or failed a request, with its status.
    Device(u64),
    /// The device holds no Agel OS superblock.
    NoStore,
    /// The live files do not fit in half the store.
    Full,
    /// The path is empty, too long, or names a directory where a file is
    /// needed (or the other way round).
    Path,
}

impl fmt::Display for StoreError {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Device(status) => write!(out, "the disk failed (status {status})"),
            Self::NoStore => out.write_str("the disk holds no Agel OS store"),
            Self::Full => out.write_str("the store is full"),
            Self::Path => out.write_str("not a usable path"),
        }
    }
}

/// Where things are, in sectors from the start of the store's region.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Layout {
    pub seed: u64,
    pub seed_sectors: u64,
    pub halves: [u64; 2],
    pub half_sectors: u64,
}

impl Layout {
    /// A seed of `seed_sectors` after the superblock, then two equal halves
    /// over the rest of `total` sectors.
    #[must_use]
    pub fn new(total: u64, seed_sectors: u64) -> Option<Self> {
        let first = 1 + seed_sectors;
        let half_sectors = total.checked_sub(first)? / 2;
        (half_sectors > 1).then_some(Self {
            seed: 1,
            seed_sectors,
            halves: [first, first + half_sectors],
            half_sectors,
        })
    }

    /// Whether `count` sectors from `sector` lie inside the two halves, the
    /// only part of the device that changes once the image is made.
    #[must_use]
    pub fn writable(&self, sector: u64, count: u64) -> bool {
        sector >= self.halves[0]
            && sector
                .checked_add(count)
                .is_some_and(|end| end <= self.halves[1] + self.half_sectors)
    }

    #[must_use]
    pub fn encode(&self) -> [u8; SECTOR] {
        let mut out = [0; SECTOR];
        out[..8].copy_from_slice(SUPER_MAGIC);
        for (index, value) in [
            self.seed,
            self.seed_sectors,
            self.halves[0],
            self.halves[1],
            self.half_sectors,
        ]
        .into_iter()
        .enumerate()
        {
            put64(&mut out, 8 + index * 8, value);
        }
        let sum = crc32(&[&out[..56]]);
        put32(&mut out, 56, sum);
        out
    }

    #[must_use]
    pub fn decode(sector: &[u8]) -> Option<Self> {
        if sector.len() < 60 || &sector[..8] != SUPER_MAGIC {
            return None;
        }
        if get32(sector, 56) != crc32(&[&sector[..56]]) {
            return None;
        }
        Some(Self {
            seed: get64(sector, 8),
            seed_sectors: get64(sector, 16),
            halves: [get64(sector, 24), get64(sector, 32)],
            half_sectors: get64(sector, 40),
        })
    }
}

/// The MBR partition type of a store on a disk that also holds boot files.
pub const PARTITION_TYPE: u8 = 0xae;

/// The first sector and length of the store's partition, when `mbr` is a
/// partition table that names one.
#[must_use]
pub fn partition(mbr: &[u8]) -> Option<(u64, u64)> {
    if mbr.len() < SECTOR || mbr[510] != 0x55 || mbr[511] != 0xaa {
        return None;
    }
    (0..4)
        .map(|index| &mbr[446 + index * 16..462 + index * 16])
        .find(|entry| entry[4] == PARTITION_TYPE)
        .map(|entry| (u64::from(get32(entry, 8)), u64::from(get32(entry, 12))))
}

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
enum Kind {
    Write = 1,
    Append = 2,
    Remove = 3,
    Directory = 4,
}

impl Kind {
    const fn from(byte: u8) -> Option<Self> {
        Some(match byte {
            1 => Self::Write,
            2 => Self::Append,
            3 => Self::Remove,
            4 => Self::Directory,
            _ => return None,
        })
    }
}

/// The files and directories, as the log's records leave them. Paths are
/// absolute and normalized; the root is the empty path.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Tree {
    files: BTreeMap<String, Vec<u8>>,
    directories: BTreeSet<String>,
}

impl Tree {
    fn add_parents(&mut self, path: &str) {
        let mut end = path.len();
        while let Some(at) = path[..end].rfind('/') {
            if at == 0 || !self.directories.insert(path[..at].to_string()) {
                break;
            }
            end = at;
        }
    }

    fn apply(&mut self, kind: Kind, path: &str, data: &[u8]) {
        match kind {
            Kind::Write => {
                self.add_parents(path);
                self.files.insert(path.to_string(), data.to_vec());
            }
            Kind::Append => {
                self.add_parents(path);
                self.files
                    .entry(path.to_string())
                    .or_default()
                    .extend_from_slice(data);
            }
            Kind::Remove => {
                self.files.remove(path);
                self.directories.remove(path);
                let under = [path, "/"].concat();
                self.files.retain(|name, _| !name.starts_with(&under));
                self.directories.retain(|name| !name.starts_with(&under));
            }
            Kind::Directory => {
                self.add_parents(path);
                if !path.is_empty() {
                    self.directories.insert(path.to_string());
                }
            }
        }
    }

    #[must_use]
    pub fn read(&self, path: &str) -> Option<&[u8]> {
        self.files.get(path).map(Vec::as_slice)
    }

    #[must_use]
    pub fn is_directory(&self, path: &str) -> bool {
        path.is_empty() || self.directories.contains(path)
    }

    /// The names in a directory, sorted, directories ending in `/`; `None`
    /// when there is no such directory.
    #[must_use]
    pub fn list(&self, path: &str) -> Option<Vec<String>> {
        if !self.is_directory(path) {
            return None;
        }
        let under = [path, "/"].concat();
        let direct = |name: &str| {
            name.strip_prefix(under.as_str())
                .filter(|rest| !rest.contains('/'))
                .map(ToString::to_string)
        };
        let mut names: Vec<String> = self
            .files
            .range(under.clone()..)
            .take_while(|(name, _)| name.starts_with(&under))
            .filter_map(|(name, _)| direct(name))
            .collect();
        names.extend(
            self.directories
                .range(under.clone()..)
                .take_while(|name| name.starts_with(&under))
                .filter_map(|name| direct(name).map(|name| [name.as_str(), "/"].concat())),
        );
        names.sort();
        Some(names)
    }

    pub fn files(&self) -> impl Iterator<Item = (&str, &[u8])> {
        self.files
            .iter()
            .map(|(path, data)| (path.as_str(), data.as_slice()))
    }

    pub fn directories(&self) -> impl Iterator<Item = &str> {
        self.directories.iter().map(String::as_str)
    }
}

/// An absolute path without empty, `.` or `..` components; the root is "".
#[must_use]
pub fn normalize(path: &str) -> String {
    let mut parts: Vec<&str> = Vec::new();
    for part in path.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            part => parts.push(part),
        }
    }
    let mut out = String::new();
    for part in parts {
        out.push('/');
        out.push_str(part);
    }
    out
}

pub struct Store<D> {
    disk: D,
    layout: Layout,
    tree: Tree,
    half: usize,
    generation: u64,
    /// The next free sector of the live half, from its start.
    head: u64,
    sequence: u32,
}

impl<D: Disk> Store<D> {
    /// Replay the live half, or, on a disk that has never been opened, the
    /// seed, which then becomes the first half's log.
    pub fn open(mut disk: D) -> Result<Self, StoreError> {
        let mut sector = [0; SECTOR];
        disk.read(0, &mut sector)?;
        let layout = Layout::decode(&sector).ok_or(StoreError::NoStore)?;
        let mut live = None;
        for (index, start) in layout.halves.into_iter().enumerate() {
            disk.read(start, &mut sector)?;
            if let Some(generation) = decode_half(&sector) {
                if live.map_or(true, |(_, newest)| generation > newest) {
                    live = Some((index, generation));
                }
            }
        }
        let mut store = Self {
            disk,
            layout,
            tree: Tree::default(),
            half: 1,
            generation: 0,
            head: 1,
            sequence: 0,
        };
        if let Some((half, generation)) = live {
            let (tree, sectors, records) = replay(
                &mut store.disk,
                layout.halves[half] + 1,
                layout.half_sectors - 1,
                generation,
            )?;
            store.tree = tree;
            store.half = half;
            store.generation = generation;
            store.head = 1 + sectors;
            store.sequence = records;
        } else {
            store.tree = store.seed()?;
            store.compact()?;
        }
        Ok(store)
    }

    /// The files the image was made with, read back from the seed.
    pub fn seed(&mut self) -> Result<Tree, StoreError> {
        Ok(replay(
            &mut self.disk,
            self.layout.seed,
            self.layout.seed_sectors,
            0,
        )?
        .0)
    }

    #[must_use]
    pub fn tree(&self) -> &Tree {
        &self.tree
    }

    #[must_use]
    pub fn generation(&self) -> u64 {
        self.generation
    }

    /// Bytes used and available in the live half.
    #[must_use]
    pub fn usage(&self) -> (u64, u64) {
        (
            self.head * SECTOR as u64,
            self.layout.half_sectors * SECTOR as u64,
        )
    }

    pub fn write(&mut self, path: &str, data: &[u8]) -> Result<(), StoreError> {
        self.check_file(path)?;
        self.commit(Kind::Write, path, data)
    }

    pub fn append(&mut self, path: &str, data: &[u8]) -> Result<(), StoreError> {
        self.check_file(path)?;
        self.commit(Kind::Append, path, data)
    }

    pub fn make_directory(&mut self, path: &str) -> Result<(), StoreError> {
        if self.tree.files.contains_key(path) || self.under_a_file(path) {
            return Err(StoreError::Path);
        }
        if self.tree.is_directory(path) {
            return Ok(());
        }
        self.commit(Kind::Directory, path, b"")
    }

    /// Whether there was anything to remove.
    pub fn remove(&mut self, path: &str) -> Result<bool, StoreError> {
        if path.is_empty() {
            return Err(StoreError::Path);
        }
        if !self.tree.files.contains_key(path) && !self.tree.is_directory(path) {
            return Ok(false);
        }
        self.commit(Kind::Remove, path, b"")?;
        Ok(true)
    }

    fn check_file(&self, path: &str) -> Result<(), StoreError> {
        if path.is_empty() || self.tree.is_directory(path) || self.under_a_file(path) {
            Err(StoreError::Path)
        } else {
            Ok(())
        }
    }

    fn under_a_file(&self, path: &str) -> bool {
        path.char_indices()
            .filter(|(at, c)| *c == '/' && *at > 0)
            .any(|(at, _)| self.tree.files.contains_key(&path[..at]))
    }

    /// The record reaches the device before the change reaches memory.
    fn commit(&mut self, kind: Kind, path: &str, data: &[u8]) -> Result<(), StoreError> {
        if path.len() > MAX_PATH {
            return Err(StoreError::Path);
        }
        let record = encode(kind, path, data, self.generation, self.sequence);
        let sectors = (record.len() / SECTOR) as u64;
        if self.head + sectors > self.layout.half_sectors {
            // The change goes into the compacted log with everything else.
            let before = self.tree.clone();
            self.tree.apply(kind, path, data);
            let outcome = self.compact();
            if outcome.is_err() {
                self.tree = before;
            }
            return outcome;
        }
        let at = self.layout.halves[self.half] + self.head;
        write_all(&mut self.disk, at, &record)?;
        self.disk.flush()?;
        self.head += sectors;
        self.sequence += 1;
        self.tree.apply(kind, path, data);
        Ok(())
    }

    /// Write the live files to the other half and switch to it.
    fn compact(&mut self) -> Result<(), StoreError> {
        let half = 1 - self.half;
        let generation = self.generation + 1;
        let start = self.layout.halves[half];
        // The other half's old header must not outlive its old records.
        self.disk.write(start, &[0; SECTOR])?;
        self.disk.flush()?;
        let (sectors, records) = write_tree(
            &mut self.disk,
            &self.tree,
            start + 1,
            self.layout.half_sectors - 1,
            generation,
        )?;
        self.disk.flush()?;
        self.disk.write(start, &encode_half(generation))?;
        self.disk.flush()?;
        self.half = half;
        self.generation = generation;
        self.head = 1 + sectors;
        self.sequence = records;
        Ok(())
    }
}

/// Write `tree` as a log; the sectors and records it took.
fn write_tree(
    disk: &mut impl Disk,
    tree: &Tree,
    start: u64,
    room: u64,
    generation: u64,
) -> Result<(u64, u32), StoreError> {
    let mut at = 0;
    let mut sequence = 0;
    let directories = tree
        .directories
        .iter()
        .map(|path| (Kind::Directory, path.as_str(), &b""[..]));
    let files = tree
        .files
        .iter()
        .map(|(path, data)| (Kind::Write, path.as_str(), data.as_slice()));
    let mut pending: Vec<u8> = Vec::new();
    for (kind, path, data) in directories.chain(files) {
        let record = encode(kind, path, data, generation, sequence);
        let sectors = ((pending.len() + record.len()) / SECTOR) as u64;
        if at + sectors > room {
            return Err(StoreError::Full);
        }
        pending.extend_from_slice(&record);
        sequence += 1;
        if pending.len() >= CHUNK * SECTOR {
            write_all(disk, start + at, &pending)?;
            at += (pending.len() / SECTOR) as u64;
            pending.clear();
        }
    }
    write_all(disk, start + at, &pending)?;
    at += (pending.len() / SECTOR) as u64;
    Ok((at, sequence))
}

/// Make a store on a device of `total` sectors whose seed is `tree`.
pub fn format(disk: &mut impl Disk, total: u64, tree: &Tree) -> Result<Layout, StoreError> {
    let mut need = 1;
    for (path, data) in tree.files() {
        need += record_sectors(path, data);
    }
    need += tree.directories().count() as u64;
    let layout = Layout::new(total, need).ok_or(StoreError::Full)?;
    write_tree(disk, tree, layout.seed, layout.seed_sectors, 0)?;
    for half in layout.halves {
        disk.write(half, &[0; SECTOR])?;
    }
    disk.flush()?;
    disk.write(0, &layout.encode())?;
    disk.flush()?;
    Ok(layout)
}

/// A tree to be written as a seed.
#[must_use]
pub fn tree_of<'a>(files: impl IntoIterator<Item = (&'a str, &'a [u8])>) -> Tree {
    let mut tree = Tree::default();
    for (path, data) in files {
        tree.apply(Kind::Write, &normalize(path), data);
    }
    tree
}

fn record_sectors(path: &str, data: &[u8]) -> u64 {
    (HEADER + path.len() + data.len()).div_ceil(SECTOR) as u64
}

fn encode(kind: Kind, path: &str, data: &[u8], generation: u64, sequence: u32) -> Vec<u8> {
    let mut out = Vec::with_capacity(record_sectors(path, data) as usize * SECTOR);
    out.resize(HEADER, 0);
    put32(&mut out, 0, RECORD_MAGIC);
    out[4] = kind as u8;
    put32(&mut out, 8, path.len() as u32);
    put32(&mut out, 12, data.len() as u32);
    put64(&mut out, 16, generation);
    put32(&mut out, 24, sequence);
    let sum = crc32(&[&out[..28], path.as_bytes(), data]);
    put32(&mut out, 28, sum);
    out.extend_from_slice(path.as_bytes());
    out.extend_from_slice(data);
    out.resize(out.len().next_multiple_of(SECTOR), 0);
    out
}

fn encode_half(generation: u64) -> [u8; SECTOR] {
    let mut out = [0; SECTOR];
    out[..8].copy_from_slice(HALF_MAGIC);
    put64(&mut out, 8, generation);
    let sum = crc32(&[&out[..16]]);
    put32(&mut out, 16, sum);
    out
}

fn decode_half(sector: &[u8]) -> Option<u64> {
    (&sector[..8] == HALF_MAGIC && get32(sector, 16) == crc32(&[&sector[..16]]))
        .then(|| get64(sector, 8))
}

/// Replay records until the first that is not one: its tree, the sectors
/// it covers, and how many records it held.
fn replay(
    disk: &mut impl Disk,
    start: u64,
    sectors: u64,
    generation: u64,
) -> Result<(Tree, u64, u32), StoreError> {
    let mut tree = Tree::default();
    let mut window = Window {
        start,
        sectors,
        at: 0,
        bytes: Vec::new(),
    };
    let mut head = 0;
    let mut sequence = 0;
    while head < sectors {
        let header = window.get(disk, head, 1)?;
        if get32(header, 0) != RECORD_MAGIC
            || get64(header, 16) != generation
            || get32(header, 24) != sequence
        {
            break;
        }
        let path_len = get32(header, 8) as usize;
        let data_len = get32(header, 12) as usize;
        let (Some(kind), true) = (Kind::from(header[4]), path_len <= MAX_PATH) else {
            break;
        };
        let length = (HEADER + path_len + data_len).div_ceil(SECTOR) as u64;
        if head + length > sectors {
            break;
        }
        let record = window.get(disk, head, length)?;
        let body = &record[HEADER..HEADER + path_len + data_len];
        if get32(record, 28) != crc32(&[&record[..28], body]) {
            break;
        }
        let Ok(path) = core::str::from_utf8(&body[..path_len]) else {
            break;
        };
        tree.apply(kind, path, &body[path_len..]);
        head += length;
        sequence += 1;
    }
    Ok((tree, head, sequence))
}

/// Sectors already read, so replay asks the device for runs, not sectors.
struct Window {
    start: u64,
    sectors: u64,
    at: u64,
    bytes: Vec<u8>,
}

impl Window {
    fn get(&mut self, disk: &mut impl Disk, from: u64, count: u64) -> Result<&[u8], StoreError> {
        let held = (self.bytes.len() / SECTOR) as u64;
        if from < self.at || from + count > self.at + held {
            if from >= self.at && from < self.at + held {
                self.bytes.drain(..(from - self.at) as usize * SECTOR);
            } else {
                self.bytes.clear();
            }
            self.at = from;
            let mut held = (self.bytes.len() / SECTOR) as u64;
            while held < count {
                let run = (CHUNK as u64).min(self.sectors - from - held);
                let old = self.bytes.len();
                self.bytes.resize(old + run as usize * SECTOR, 0);
                disk.read(self.start + from + held, &mut self.bytes[old..])?;
                held += run;
            }
        }
        let offset = (from - self.at) as usize * SECTOR;
        Ok(&self.bytes[offset..offset + count as usize * SECTOR])
    }
}

fn write_all(disk: &mut impl Disk, start: u64, bytes: &[u8]) -> Result<(), StoreError> {
    for (index, chunk) in bytes.chunks(CHUNK * SECTOR).enumerate() {
        disk.write(start + (index * CHUNK) as u64, chunk)?;
    }
    Ok(())
}

fn put32(out: &mut [u8], at: usize, value: u32) {
    out[at..at + 4].copy_from_slice(&value.to_le_bytes());
}

fn put64(out: &mut [u8], at: usize, value: u64) {
    out[at..at + 8].copy_from_slice(&value.to_le_bytes());
}

fn get32(from: &[u8], at: usize) -> u32 {
    let mut bytes = [0; 4];
    bytes.copy_from_slice(&from[at..at + 4]);
    u32::from_le_bytes(bytes)
}

fn get64(from: &[u8], at: usize) -> u64 {
    let mut bytes = [0; 8];
    bytes.copy_from_slice(&from[at..at + 8]);
    u64::from_le_bytes(bytes)
}

const CRC_TABLE: [u32; 256] = {
    let mut table = [0; 256];
    let mut index = 0;
    while index < 256 {
        let mut value = index as u32;
        let mut bit = 0;
        while bit < 8 {
            value = if value & 1 == 1 {
                (value >> 1) ^ 0xedb8_8320
            } else {
                value >> 1
            };
            bit += 1;
        }
        table[index] = value;
        index += 1;
    }
    table
};

fn crc32(parts: &[&[u8]]) -> u32 {
    let mut value = !0;
    for part in parts {
        for byte in *part {
            value = (value >> 8) ^ CRC_TABLE[((value ^ u32::from(*byte)) & 0xff) as usize];
        }
    }
    !value
}
