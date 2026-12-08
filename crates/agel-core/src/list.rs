//! Persistent lists: shared cons cells, so `cons`, `car`, `cdr` and copying
//! a list are O(1) and a tail is shared, never copied. Each cell records the
//! length of the list it starts, so `count` is O(1) too.

use crate::value::Value;
use alloc::sync::Arc;
use alloc::vec::Vec;
use core::fmt;

struct Cell {
    head: Value,
    tail: Option<Arc<Cell>>,
    len: usize,
}

impl Drop for Cell {
    // Unlink iteratively, so dropping a long list cannot overflow the stack.
    fn drop(&mut self) {
        let mut next = self.tail.take();
        while let Some(cell) = next {
            match Arc::try_unwrap(cell) {
                Ok(mut owned) => next = owned.tail.take(),
                Err(_) => break,
            }
        }
    }
}

#[derive(Clone, Default)]
pub struct List(Option<Arc<Cell>>);

impl List {
    pub const fn new() -> Self {
        Self(None)
    }

    pub fn len(&self) -> usize {
        self.0.as_ref().map_or(0, |cell| cell.len)
    }

    pub fn is_empty(&self) -> bool {
        self.0.is_none()
    }

    /// A new list: `head` in front of this one, which is shared.
    pub fn cons(&self, head: Value) -> Self {
        Self(Some(Arc::new(Cell {
            head,
            tail: self.0.clone(),
            len: self.len() + 1,
        })))
    }

    pub fn first(&self) -> Option<&Value> {
        self.0.as_deref().map(|cell| &cell.head)
    }

    /// Everything after the first element (empty for an empty list).
    pub fn rest(&self) -> Self {
        Self(self.0.as_ref().and_then(|cell| cell.tail.clone()))
    }

    pub fn get(&self, index: usize) -> Option<&Value> {
        self.iter().nth(index)
    }

    pub fn last(&self) -> Option<&Value> {
        self.iter().last()
    }

    pub fn iter(&self) -> Iter<'_> {
        Iter {
            cell: self.0.as_deref(),
            remaining: self.len(),
        }
    }

    pub fn to_vec(&self) -> Vec<Value> {
        self.iter().cloned().collect()
    }

    /// The elements, moved out of cells no other list shares.
    pub fn into_vec(self) -> Vec<Value> {
        let mut out = Vec::with_capacity(self.len());
        let mut next = self.0;
        while let Some(cell) = next {
            match Arc::try_unwrap(cell) {
                Ok(mut owned) => {
                    next = owned.tail.take();
                    out.push(core::mem::replace(&mut owned.head, Value::Nil));
                }
                Err(shared) => {
                    out.extend(Self(Some(shared)).iter().cloned());
                    break;
                }
            }
        }
        out
    }

    /// Builds from the back: `items` in order.
    pub fn from_slice_rev_build(items: impl DoubleEndedIterator<Item = Value>) -> Self {
        let mut list = Self::new();
        for item in items.rev() {
            list = list.cons(item);
        }
        list
    }

    /// `items` in front of `tail`, sharing it.
    pub fn prepend(items: Vec<Value>, tail: Self) -> Self {
        let mut list = tail;
        for item in items.into_iter().rev() {
            list = list.cons(item);
        }
        list
    }
}

pub struct Iter<'a> {
    cell: Option<&'a Cell>,
    remaining: usize,
}

impl<'a> Iterator for Iter<'a> {
    type Item = &'a Value;

    fn next(&mut self) -> Option<Self::Item> {
        let cell = self.cell?;
        self.cell = cell.tail.as_deref();
        self.remaining -= 1;
        Some(&cell.head)
    }

    fn size_hint(&self) -> (usize, Option<usize>) {
        (self.remaining, Some(self.remaining))
    }
}

impl ExactSizeIterator for Iter<'_> {}

impl<'a> IntoIterator for &'a List {
    type Item = &'a Value;
    type IntoIter = Iter<'a>;

    fn into_iter(self) -> Self::IntoIter {
        self.iter()
    }
}

impl IntoIterator for List {
    type Item = Value;
    type IntoIter = alloc::vec::IntoIter<Value>;

    fn into_iter(self) -> Self::IntoIter {
        self.into_vec().into_iter()
    }
}

impl From<Vec<Value>> for List {
    fn from(items: Vec<Value>) -> Self {
        Self::from_slice_rev_build(items.into_iter())
    }
}

impl FromIterator<Value> for List {
    fn from_iter<I: IntoIterator<Item = Value>>(items: I) -> Self {
        Self::from(items.into_iter().collect::<Vec<_>>())
    }
}

impl core::ops::Index<usize> for List {
    type Output = Value;

    fn index(&self, index: usize) -> &Value {
        self.get(index).expect("list index out of range")
    }
}

impl PartialEq for List {
    fn eq(&self, other: &Self) -> bool {
        if self.len() != other.len() {
            return false;
        }
        let (mut left, mut right) = (self.0.as_ref(), other.0.as_ref());
        while let (Some(a), Some(b)) = (left, right) {
            if Arc::ptr_eq(a, b) {
                return true;
            }
            if a.head != b.head {
                return false;
            }
            left = a.tail.as_ref();
            right = b.tail.as_ref();
        }
        true
    }
}

impl Eq for List {}

impl fmt::Debug for List {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_list().entries(self.iter()).finish()
    }
}
