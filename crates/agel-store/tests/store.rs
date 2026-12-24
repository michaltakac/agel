use agel_store::{format, normalize, tree_of, Disk, Layout, Store, StoreError, SECTOR};
use std::cell::RefCell;
use std::rc::Rc;

/// A disk that can lose power after a number of sector writes; a flush is
/// what makes writes outlive the loss, so unflushed ones may be dropped.
#[derive(Clone)]
struct Memory(Rc<RefCell<State>>);

struct State {
    sectors: Vec<u8>,
    writes_left: Option<usize>,
}

impl Memory {
    fn new(sectors: usize) -> Self {
        Self(Rc::new(RefCell::new(State {
            sectors: vec![0; sectors * SECTOR],
            writes_left: None,
        })))
    }
    fn total(&self) -> u64 {
        (self.0.borrow().sectors.len() / SECTOR) as u64
    }
    fn fail_after(&self, writes: Option<usize>) {
        self.0.borrow_mut().writes_left = writes;
    }
}

impl Disk for Memory {
    fn read(&mut self, sector: u64, into: &mut [u8]) -> Result<(), StoreError> {
        let at = sector as usize * SECTOR;
        let state = self.0.borrow();
        into.copy_from_slice(
            state
                .sectors
                .get(at..at + into.len())
                .ok_or(StoreError::Device(5))?,
        );
        Ok(())
    }
    fn write(&mut self, sector: u64, from: &[u8]) -> Result<(), StoreError> {
        let mut state = self.0.borrow_mut();
        for (index, chunk) in from.chunks(SECTOR).enumerate() {
            if let Some(left) = &mut state.writes_left {
                if *left == 0 {
                    return Err(StoreError::Device(3));
                }
                *left -= 1;
            }
            let at = (sector as usize + index) * SECTOR;
            state
                .sectors
                .get_mut(at..at + SECTOR)
                .ok_or(StoreError::Device(5))?
                .copy_from_slice(chunk);
        }
        Ok(())
    }
    fn flush(&mut self) -> Result<(), StoreError> {
        Ok(())
    }
}

fn disk(sectors: usize) -> Memory {
    let mut disk = Memory::new(sectors);
    let total = disk.total();
    let seed = tree_of([
        ("/ultimate/manifest", &b"a.agel\n"[..]),
        ("/ultimate/web/ui.css", &b"body {}"[..]),
    ]);
    format(&mut disk, total, &seed).unwrap();
    disk
}

#[test]
fn a_fresh_disk_opens_on_its_seed_and_keeps_changes() {
    let disk = disk(400);
    let mut store = Store::open(disk.clone()).unwrap();
    assert_eq!(
        store.tree().read("/ultimate/manifest"),
        Some(&b"a.agel\n"[..])
    );
    assert_eq!(
        store.tree().list("/ultimate").unwrap(),
        ["manifest", "web/"]
    );
    assert_eq!(store.tree().list("").unwrap(), ["ultimate/"]);
    assert_eq!(store.tree().list("/none"), None);
    store.write("/home/x/journal", b"one\n").unwrap();
    store.append("/home/x/journal", b"two\n").unwrap();
    store.write("/ultimate/manifest", b"b.agel\n").unwrap();
    assert!(store.remove("/ultimate/web").unwrap());
    assert!(!store.remove("/ultimate/web").unwrap());
    store.make_directory("/empty/one").unwrap();
    let kept = store.tree().clone();
    let mut again = Store::open(disk).unwrap();
    assert_eq!(*again.tree(), kept);
    assert_eq!(
        again.tree().read("/home/x/journal"),
        Some(&b"one\ntwo\n"[..])
    );
    assert_eq!(again.tree().list("/empty").unwrap(), ["one/"]);
    // The seed is what the image was made with, whatever happened since.
    let seed = again.seed().unwrap();
    assert_eq!(seed.read("/ultimate/manifest"), Some(&b"a.agel\n"[..]));
    assert_eq!(seed.read("/ultimate/web/ui.css"), Some(&b"body {}"[..]));
}

#[test]
fn files_and_directories_do_not_replace_each_other() {
    let mut store = Store::open(disk(400)).unwrap();
    assert_eq!(store.write("/ultimate", b"x"), Err(StoreError::Path));
    assert_eq!(
        store.write("/ultimate/manifest/x", b"x"),
        Err(StoreError::Path)
    );
    assert_eq!(
        store.make_directory("/ultimate/manifest"),
        Err(StoreError::Path)
    );
    assert_eq!(store.write("", b"x"), Err(StoreError::Path));
    assert_eq!(store.remove(""), Err(StoreError::Path));
}

/// Twelve rounds of appends and rewrites, enough to fill a half of the
/// 60-sector disk several times. Answers the tree after each change made.
fn rounds(store: &mut Store<Memory>) -> (Vec<agel_store::Tree>, bool) {
    let mut trees = vec![store.tree().clone()];
    for round in 0..36_usize {
        let data = vec![b'a' + (round % 26) as u8; 700 + round * 31];
        let outcome = match round % 6 {
            0 => store.remove("/log").map(|_| ()),
            1 | 3 => store.append("/log", &data[..600]),
            _ => store.write(["/x", "/y"][round % 2], &data),
        };
        if outcome.is_err() {
            return (trees, true);
        }
        trees.push(store.tree().clone());
    }
    (trees, false)
}

#[test]
fn power_lost_at_every_write_leaves_a_whole_change_or_none() {
    let whole = disk(60);
    let mut store = Store::open(whole).unwrap();
    let (expected, failed) = rounds(&mut store);
    assert!(!failed);
    assert!(store.generation() > 3, "the test must cross compactions");
    let mut cuts = 0;
    loop {
        let disk = disk(60);
        let mut store = Store::open(disk.clone()).unwrap();
        disk.fail_after(Some(cuts));
        let (made, failed) = rounds(&mut store);
        disk.fail_after(None);
        assert_eq!(made[..], expected[..made.len()]);
        let again = Store::open(disk).unwrap();
        // The change under way is there whole or not at all; the ones
        // before it are all there.
        let whole = again.tree() == &expected[made.len() - 1]
            || expected.get(made.len()) == Some(again.tree());
        assert!(whole, "cut after {cuts} sector writes");
        if !failed {
            break;
        }
        cuts += 1;
    }
    assert!(cuts > 100);
}

#[test]
fn a_full_half_is_compacted_and_a_full_store_refuses() {
    let disk = disk(120);
    let mut store = Store::open(disk.clone()).unwrap();
    for round in 0..500_u32 {
        store
            .write("/counter", round.to_string().repeat(300).as_bytes())
            .unwrap();
    }
    assert!(store.generation() > 5);
    let kept = store.tree().clone();
    assert_eq!(*Store::open(disk.clone()).unwrap().tree(), kept);
    assert_eq!(
        store.write("/big", &vec![1; 60 * SECTOR]),
        Err(StoreError::Full)
    );
    assert_eq!(*store.tree(), kept);
    store.write("/after", b"still works").unwrap();
    let again = Store::open(disk).unwrap();
    assert_eq!(again.tree().read("/after"), Some(&b"still works"[..]));
    assert_eq!(again.tree().read("/counter"), kept.read("/counter"));
}

#[test]
fn the_layout_bounds_what_may_be_written() {
    let layout = Layout::new(1000, 99).unwrap();
    assert_eq!(Layout::decode(&layout.encode()), Some(layout));
    assert!(!layout.writable(0, 1));
    assert!(!layout.writable(99, 1));
    assert!(!layout.writable(99, 2));
    assert!(layout.writable(100, 900));
    assert!(!layout.writable(100, 901));
    assert!(!layout.writable(u64::MAX, 2));
    let mut broken = layout.encode();
    broken[9] ^= 1;
    assert_eq!(Layout::decode(&broken), None);
}

#[test]
fn paths_are_normalized() {
    assert_eq!(normalize("/a//b/./c/../d/"), "/a/b/d");
    assert_eq!(normalize("a/b"), "/a/b");
    assert_eq!(normalize("/../.."), "");
}
