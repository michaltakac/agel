//! The surface notation is a view of the canonical forms: every Lisp file
//! in the repository prints to it and reads back to the same forms, and the
//! Lisp printer does the same.

use agel_core::{print_lisp, print_surface, read_all, read_surface};
use std::path::{Path, PathBuf};

fn agel_files(directory: &Path, found: &mut Vec<PathBuf>) {
    let Ok(entries) = std::fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let name = entry.file_name();
        let name = name.to_string_lossy();
        if path.is_dir() {
            if !matches!(name.as_ref(), "target" | ".git" | "node_modules" | "output") {
                agel_files(&path, found);
            }
        } else if name.ends_with(".agel") {
            found.push(path);
        }
    }
}

#[test]
fn every_lisp_file_round_trips_through_the_surface_notation() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let mut files = Vec::new();
    agel_files(&root, &mut files);
    files.sort();
    assert!(files.len() > 30, "found only {} files", files.len());

    let mut forms_checked = 0;
    let mut lisp_bytes = 0;
    let mut surface_bytes = 0;
    for file in &files {
        let source = std::fs::read_to_string(file).unwrap();
        // Fixtures that are deliberately unreadable are not forms.
        let Ok(forms) = read_all(&source) else {
            continue;
        };
        let surface =
            print_surface(&forms).unwrap_or_else(|error| panic!("{}: {error}", file.display()));
        let back = read_surface(&surface).unwrap_or_else(|error| {
            let line = surface[..error.offset.min(surface.len())].lines().count();
            panic!("{}: {error} (surface line {line})", file.display())
        });
        assert_eq!(back, forms, "{}", file.display());

        let lisp = print_lisp(&forms).unwrap();
        assert_eq!(read_all(&lisp).unwrap(), forms, "{}", file.display());

        forms_checked += forms.len();
        lisp_bytes += lisp.len();
        surface_bytes += surface.len();
    }
    eprintln!(
        "{} files, {forms_checked} forms; Lisp {lisp_bytes} bytes, surface {surface_bytes} bytes",
        files.len()
    );
}
