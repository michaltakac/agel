//! Makes and reads Agel OS disks.
//!
//! `agel-os-disk make IMAGE MEGABYTES [--partition] DIR=PATH...` writes a
//! store whose seed holds each directory (or file) under its path.
//! `--partition` puts the store in an MBR partition of type 0xae, after
//! 64 MiB left for the boot files, as a Raspberry Pi card needs.
//! `agel-os-disk list IMAGE` and `agel-os-disk cat IMAGE PATH` read one.

use agel_store::{format, partition, tree_of, Disk, Store, StoreError, PARTITION_TYPE, SECTOR};
use std::fs::{File, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::Path;
use std::process::ExitCode;

const PARTITION_START: u64 = 64 * 2048;

struct Image {
    file: File,
    base: u64,
    sectors: u64,
}

impl Image {
    fn at(&mut self, sector: u64, count: usize) -> Result<&mut File, StoreError> {
        if sector + (count as u64) > self.sectors {
            return Err(StoreError::Device(5));
        }
        self.file
            .seek(SeekFrom::Start((self.base + sector) * SECTOR as u64))
            .map_err(|_| StoreError::Device(3))?;
        Ok(&mut self.file)
    }

    /// The store's partition when the disk has one, else the whole disk.
    fn open(path: &str, write: bool) -> std::io::Result<Self> {
        let mut file = OpenOptions::new().read(true).write(write).open(path)?;
        let sectors = file.metadata()?.len() / SECTOR as u64;
        let mut mbr = [0; SECTOR];
        file.read_exact(&mut mbr)?;
        let (base, sectors) = partition(&mbr).unwrap_or((0, sectors));
        Ok(Self {
            file,
            base,
            sectors,
        })
    }
}

impl Disk for Image {
    fn read(&mut self, sector: u64, into: &mut [u8]) -> Result<(), StoreError> {
        self.at(sector, into.len() / SECTOR)?
            .read_exact(into)
            .map_err(|_| StoreError::Device(3))
    }
    fn write(&mut self, sector: u64, from: &[u8]) -> Result<(), StoreError> {
        self.at(sector, from.len() / SECTOR)?
            .write_all(from)
            .map_err(|_| StoreError::Device(3))
    }
    fn flush(&mut self) -> Result<(), StoreError> {
        self.file.sync_data().map_err(|_| StoreError::Device(3))
    }
}

fn collect(from: &Path, to: &str, into: &mut Vec<(String, Vec<u8>)>) -> std::io::Result<()> {
    if from.is_dir() {
        let mut entries: Vec<_> = std::fs::read_dir(from)?.collect::<Result<_, _>>()?;
        entries.sort_by_key(std::fs::DirEntry::file_name);
        for entry in entries {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') && name != ".ultimate" {
                continue;
            }
            collect(&entry.path(), &format!("{to}/{name}"), into)?;
        }
    } else {
        into.push((to.to_owned(), std::fs::read(from)?));
    }
    Ok(())
}

fn make(arguments: &[String]) -> Result<(), String> {
    let [image, megabytes, rest @ ..] = arguments else {
        return Err("make IMAGE MEGABYTES [--partition] DIR=PATH...".into());
    };
    let megabytes: u64 = megabytes.parse().map_err(|_| "not a size")?;
    let partitioned = rest.iter().any(|argument| argument == "--partition");
    let mut files = Vec::new();
    for argument in rest.iter().filter(|argument| *argument != "--partition") {
        let (from, to) = argument.split_once('=').ok_or("expected DIR=PATH")?;
        collect(Path::new(from), to, &mut files).map_err(|error| format!("{from}: {error}"))?;
    }
    let mut file = OpenOptions::new()
        .create(true)
        .truncate(true)
        .read(true)
        .write(true)
        .open(image)
        .map_err(|error| format!("{image}: {error}"))?;
    let total = megabytes * 2048;
    file.set_len(total * SECTOR as u64)
        .map_err(|error| error.to_string())?;
    let (base, sectors) = if partitioned {
        let sectors = total
            .checked_sub(PARTITION_START)
            .filter(|sectors| *sectors > 2)
            .ok_or("too small for a partition")?;
        let mut mbr = [0; SECTOR];
        // The boot files' own FAT partition, for the person to format.
        for (index, (kind, start, length)) in [
            (0x0c, 2048, PARTITION_START - 2048),
            (PARTITION_TYPE, PARTITION_START, sectors),
        ]
        .into_iter()
        .enumerate()
        {
            let at = 446 + index * 16;
            mbr[at + 4] = kind;
            mbr[at + 8..at + 12].copy_from_slice(&(start as u32).to_le_bytes());
            mbr[at + 12..at + 16].copy_from_slice(&(length as u32).to_le_bytes());
        }
        mbr[510] = 0x55;
        mbr[511] = 0xaa;
        file.write_all(&mbr).map_err(|error| error.to_string())?;
        (PARTITION_START, sectors)
    } else {
        (0, total)
    };
    let mut disk = Image {
        file,
        base,
        sectors,
    };
    let tree = tree_of(
        files
            .iter()
            .map(|(path, data)| (path.as_str(), data.as_slice())),
    );
    let layout = format(&mut disk, sectors, &tree).map_err(|error| error.to_string())?;
    println!(
        "{image}: {} files, seed {} KiB, two halves of {} KiB",
        files.len(),
        layout.seed_sectors / 2,
        layout.half_sectors / 2
    );
    Ok(())
}

fn run(arguments: &[String]) -> Result<(), String> {
    match arguments {
        [command, rest @ ..] if command == "make" => make(rest),
        [command, image] if command == "list" => {
            let disk = Image::open(image, true).map_err(|error| error.to_string())?;
            let store = Store::open(disk).map_err(|error| error.to_string())?;
            for (path, data) in store.tree().files() {
                println!("{:>9}  {path}", data.len());
            }
            Ok(())
        }
        [command, image, path] if command == "cat" => {
            let disk = Image::open(image, true).map_err(|error| error.to_string())?;
            let store = Store::open(disk).map_err(|error| error.to_string())?;
            let data = store
                .tree()
                .read(path)
                .ok_or_else(|| format!("{path}: no such file"))?;
            std::io::stdout()
                .write_all(data)
                .map_err(|error| error.to_string())
        }
        _ => Err("usage: agel-os-disk make|list|cat IMAGE ...".into()),
    }
}

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    match run(&arguments) {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("agel-os-disk: {message}");
            ExitCode::FAILURE
        }
    }
}
