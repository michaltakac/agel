//! The shared conformance corpus in `conformance/`: transactions with the
//! values, step counts and condition kinds every Agel implementation must
//! produce. This test checks the Rust runtime against the expected files;
//! `seeds/nim` checks the Nim seed against the same files.
//!
//! `AGEL_BLESS=1 cargo test -p agel-core --test conformance` rewrites the
//! expected files from this runtime.

use agel_core::{TransactionError, World};
use std::fmt::Write as _;
use std::path::Path;

/// Runs one case file: one fresh world, one transaction per `;---`-separated
/// chunk, in order.
fn run(source: &str) -> String {
    let mut world = World::default();
    let mut out = String::new();
    for (index, chunk) in source.split("\n;---\n").enumerate() {
        writeln!(out, "--- {}", index + 1).unwrap();
        match world.evaluate(chunk) {
            Ok(commit) => {
                for value in commit.values {
                    writeln!(out, "= {value}").unwrap();
                }
                writeln!(out, "steps {}", commit.steps_used).unwrap();
            }
            Err(TransactionError::Eval(error)) => {
                writeln!(out, "! {}", error.condition.kind).unwrap();
            }
            Err(TransactionError::Read(_)) => writeln!(out, "! read").unwrap(),
            Err(other) => writeln!(out, "! {other}").unwrap(),
        }
    }
    out
}

#[test]
fn the_rust_runtime_matches_the_conformance_corpus() {
    let directory = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../conformance/core");
    let bless = std::env::var_os("AGEL_BLESS").is_some();
    let mut cases = std::fs::read_dir(&directory)
        .unwrap()
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| {
            path.extension()
                .is_some_and(|extension| extension == "agel")
        })
        .collect::<Vec<_>>();
    cases.sort();
    assert!(!cases.is_empty());
    let mut failures = Vec::new();
    for case in &cases {
        let actual = run(&std::fs::read_to_string(case).unwrap());
        let expected_path = case.with_extension("out");
        if bless {
            std::fs::write(&expected_path, &actual).unwrap();
            continue;
        }
        let expected = std::fs::read_to_string(&expected_path).unwrap_or_default();
        if actual != expected {
            failures.push(format!(
                "{}\n--- expected\n{expected}--- actual\n{actual}",
                case.display()
            ));
        }
    }
    assert!(failures.is_empty(), "{}", failures.join("\n"));
}
