//! The surface syntax: an indented, Nim-like notation that reads into the
//! same forms as the Lisp reader, and a printer back to it.
//!
//! S-expressions stay the canonical form. They are what the evaluator, the
//! image, the judged gate and replay see. The surface notation is a view
//! of those forms. The printer emits it, the reader reads it, and
//! `read_surface(print_surface(forms)) == forms` holds for every form.
//!
//! One generic rule covers every form: `head(a, b)` is `(head a b)`. The
//! friendlier notations are printed only when a form matches them exactly:
//!
//! ```text
//! def name = value              (def name value)
//! def name(x, y): body          (def name (fn (x y) body…))
//! defmacro name(x): template    (defmacro name (x) template…)
//! fn(x, y): body                (fn (x y) body…)
//! let x = 1, y = 2: body        (let ((x 1) (y 2)) body…)
//! if c: a elif d: b else: e     (if c a (if d b e))
//! a + b   a - b   a * b         (+ a b) (- a b) (* a b)
//! a / b   a = b   a < b         (/ a b) (= a b) (< a b)
//! head(args): statements        (head args… statements…)
//! 'datum                        (quote datum), datum in Lisp notation
//! ```
//!
//! A body after `:` is either statements separated by `;` on the same line,
//! or an indented block on the following lines. A branch with several
//! statements is a `begin`. Operators need spaces around them, because
//! `-`, `?` and `/` are ordinary characters in names (`has-key?`,
//! `agel/meta`). A name that is not a plain identifier, or is a keyword, is
//! written between backticks: `` `+`(a, b, c) ``. Comments start with `#`.
//! Newlines inside parentheses are ignored.

use crate::reader::ReadError;
use crate::Expr;
use alloc::{
    borrow::ToOwned,
    format,
    string::{String, ToString},
    vec,
    vec::Vec,
};

const MAX_DEPTH: usize = 256;
const MAX_SOURCE_BYTES: usize = 1_048_576;
const WIDTH: usize = 100;
const KEYWORDS: &[&str] = &["def", "defmacro", "fn", "if", "elif", "else", "let", "nil"];

/// Reads surface source into the forms the Lisp reader would produce.
pub fn read_surface(source: &str) -> Result<Vec<Expr>, ReadError> {
    if source.len() > MAX_SOURCE_BYTES {
        return Err(err(
            MAX_SOURCE_BYTES,
            format!("source exceeds limit of {MAX_SOURCE_BYTES} bytes"),
        ));
    }
    let tokens = Lexer::new(source).run()?;
    let mut parser = Parser {
        tokens,
        position: 0,
        depth: 0,
    };
    parser.program()
}

/// Prints forms in the surface notation.
pub fn print_surface(forms: &[Expr]) -> Result<String, ReadError> {
    let mut out = String::new();
    for (index, form) in forms.iter().enumerate() {
        if index > 0 && (is_definition(form) || is_definition(&forms[index - 1])) {
            out.push('\n');
        }
        statement(form, 0, &mut out)?;
    }
    Ok(out)
}

/// Prints forms in Lisp notation, one top-level form per line.
pub fn print_lisp(forms: &[Expr]) -> Result<String, ReadError> {
    let mut out = String::new();
    for form in forms {
        lisp(form, &mut out)?;
        out.push('\n');
    }
    Ok(out)
}

fn err(offset: usize, message: impl Into<String>) -> ReadError {
    ReadError {
        offset,
        message: message.into(),
    }
}

// ---------------------------------------------------------------- lexing

#[derive(Clone, Debug, PartialEq)]
enum Tok {
    Ident(String),
    Keyword(&'static str),
    Op(&'static str),
    Int(i64),
    Str(String),
    Nil,
    Bool(bool),
    Quote(Expr),
    LParen,
    RParen,
    Comma,
    Colon,
    Semi,
    Newline,
    Indent,
    Dedent,
    Eof,
}

impl Tok {
    fn is_operand_end(&self) -> bool {
        matches!(
            self,
            Tok::Ident(_)
                | Tok::Int(_)
                | Tok::Str(_)
                | Tok::Nil
                | Tok::Bool(_)
                | Tok::Quote(_)
                | Tok::RParen
        )
    }
}

fn ident_start(c: char) -> bool {
    c.is_ascii_alphabetic() || c == '_' || c == '?' || (!c.is_ascii() && c.is_alphabetic())
}

fn ident_continue(c: char) -> bool {
    c.is_ascii_alphanumeric()
        || matches!(
            c,
            '-' | '_'
                | '/'
                | '?'
                | '!'
                | '*'
                | '.'
                | '<'
                | '>'
                | '='
                | '+'
                | '%'
                | '&'
                | '$'
                | '^'
                | '~'
                | '@'
        )
        || (!c.is_ascii() && c.is_alphanumeric())
}

fn operator(c: char) -> Option<&'static str> {
    Some(match c {
        '+' => "+",
        '-' => "-",
        '*' => "*",
        '/' => "/",
        '=' => "=",
        '<' => "<",
        _ => return None,
    })
}

struct Lexer<'a> {
    source: &'a str,
    offset: usize,
    depth: usize,
    indents: Vec<usize>,
    tokens: Vec<(Tok, usize)>,
}

impl<'a> Lexer<'a> {
    fn new(source: &'a str) -> Self {
        Self {
            source,
            offset: 0,
            depth: 0,
            indents: vec![0],
            tokens: Vec::new(),
        }
    }

    fn peek(&self) -> Option<char> {
        self.source[self.offset..].chars().next()
    }

    fn peek_at(&self, ahead: usize) -> Option<char> {
        self.source[self.offset..].chars().nth(ahead)
    }

    fn bump(&mut self) -> Option<char> {
        let c = self.peek()?;
        self.offset += c.len_utf8();
        Some(c)
    }

    fn push(&mut self, token: Tok, at: usize) {
        self.tokens.push((token, at));
    }

    fn last(&self) -> Option<&Tok> {
        self.tokens.last().map(|(token, _)| token)
    }

    fn newline(&mut self) {
        if !matches!(
            self.last(),
            None | Some(Tok::Newline | Tok::Indent | Tok::Dedent)
        ) {
            self.push(Tok::Newline, self.offset);
        }
    }

    fn run(mut self) -> Result<Vec<(Tok, usize)>, ReadError> {
        self.line_start()?;
        while let Some(c) = self.peek() {
            let start = self.offset;
            match c {
                '\n' => {
                    self.bump();
                    if self.depth == 0 {
                        self.newline();
                        self.line_start()?;
                    }
                }
                ' ' | '\t' | '\r' => {
                    self.bump();
                }
                '#' if matches!(self.peek_at(1), Some('t' | 'f'))
                    && !self.peek_at(2).is_some_and(ident_continue) =>
                {
                    self.bump();
                    let value = self.bump() == Some('t');
                    self.push(Tok::Bool(value), start);
                }
                '#' => {
                    while self.peek().is_some_and(|c| c != '\n') {
                        self.bump();
                    }
                }
                '(' => {
                    self.bump();
                    self.depth += 1;
                    if self.depth > MAX_DEPTH {
                        return Err(err(start, "syntax nesting exceeds limit of 256"));
                    }
                    self.push(Tok::LParen, start);
                }
                ')' => {
                    self.bump();
                    if self.depth == 0 {
                        return Err(err(start, "unexpected ')'"));
                    }
                    self.depth -= 1;
                    self.push(Tok::RParen, start);
                }
                ',' => {
                    self.bump();
                    self.push(Tok::Comma, start);
                }
                ':' => {
                    self.bump();
                    self.push(Tok::Colon, start);
                }
                ';' => {
                    self.bump();
                    self.push(Tok::Semi, start);
                }
                '"' => {
                    self.bump();
                    let value = self.string(start)?;
                    self.push(Tok::Str(value), start);
                }
                '`' => {
                    self.bump();
                    let name = self.backtick(start)?;
                    self.push(Tok::Ident(name), start);
                }
                '\'' => {
                    self.bump();
                    let datum = self.datum(0, true)?;
                    self.push(Tok::Quote(datum), start);
                }
                c if c.is_ascii_digit()
                    || (c == '-'
                        && self.peek_at(1).is_some_and(|d| d.is_ascii_digit())
                        && !self.last().is_some_and(Tok::is_operand_end)) =>
                {
                    self.bump();
                    while self.peek().is_some_and(|d| d.is_ascii_digit()) {
                        self.bump();
                    }
                    if self.peek().is_some_and(ident_continue) {
                        return Err(err(
                            start,
                            "a name cannot start with a digit; write it in backticks",
                        ));
                    }
                    let text = &self.source[start..self.offset];
                    let value = text
                        .parse::<i64>()
                        .map_err(|_| err(start, format!("integer out of range: {text}")))?;
                    self.push(Tok::Int(value), start);
                }
                c if ident_start(c) => {
                    while self.peek().is_some_and(ident_continue) {
                        self.bump();
                    }
                    let name = &self.source[start..self.offset];
                    let token = match name {
                        "nil" => Tok::Nil,
                        _ => match KEYWORDS.iter().find(|keyword| **keyword == name) {
                            Some(keyword) => Tok::Keyword(keyword),
                            None => Tok::Ident(name.to_owned()),
                        },
                    };
                    self.push(token, start);
                }
                c => {
                    if let Some(op) = operator(c) {
                        self.bump();
                        if self.peek().is_some_and(|n| n != '(' && !n.is_whitespace()) {
                            return Err(err(start, format!("put spaces around the operator {op}")));
                        }
                        self.push(Tok::Op(op), start);
                    } else {
                        return Err(err(start, format!("unexpected character {c:?}")));
                    }
                }
            }
        }
        self.newline();
        while self.indents.len() > 1 {
            self.indents.pop();
            self.push(Tok::Dedent, self.offset);
        }
        self.push(Tok::Eof, self.offset);
        Ok(self.tokens)
    }

    /// Measures the indentation of the next line that holds a token, and
    /// emits indent or dedent tokens for it.
    fn line_start(&mut self) -> Result<(), ReadError> {
        loop {
            let start = self.offset;
            let mut width = 0;
            while let Some(c) = self.peek() {
                match c {
                    ' ' => width += 1,
                    '\t' => return Err(err(self.offset, "indent with spaces, not tabs")),
                    '\r' => {}
                    _ => break,
                }
                self.bump();
            }
            match self.peek() {
                None => return Ok(()),
                Some('\n') => {
                    self.bump();
                }
                Some('#')
                    if !(matches!(self.peek_at(1), Some('t' | 'f'))
                        && !self.peek_at(2).is_some_and(ident_continue)) =>
                {
                    while self.peek().is_some_and(|c| c != '\n') {
                        self.bump();
                    }
                }
                Some(_) => {
                    let current = *self.indents.last().expect("indent stack is never empty");
                    if width > current {
                        self.indents.push(width);
                        self.push(Tok::Indent, start);
                    } else {
                        while width < *self.indents.last().expect("indent stack is never empty") {
                            self.indents.pop();
                            self.push(Tok::Dedent, start);
                        }
                        if width != *self.indents.last().expect("indent stack is never empty") {
                            return Err(err(self.offset, "indentation does not match any block"));
                        }
                    }
                    return Ok(());
                }
            }
        }
    }

    fn string(&mut self, start: usize) -> Result<String, ReadError> {
        let mut value = String::new();
        loop {
            match self.bump() {
                Some('"') => return Ok(value),
                Some('\\') => match self.bump() {
                    Some('n') => value.push('\n'),
                    Some('r') => value.push('\r'),
                    Some('t') => value.push('\t'),
                    Some('"') => value.push('"'),
                    Some('\\') => value.push('\\'),
                    Some(other) => {
                        return Err(err(self.offset, format!("unknown escape: \\{other}")));
                    }
                    None => return Err(err(start, "unterminated string")),
                },
                Some(c) => value.push(c),
                None => return Err(err(start, "unterminated string")),
            }
        }
    }

    fn backtick(&mut self, start: usize) -> Result<String, ReadError> {
        let mut value = String::new();
        loop {
            match self.bump() {
                Some('`') if !value.is_empty() => return Ok(value),
                Some('`') => return Err(err(start, "empty name")),
                Some('\\') => match self.bump() {
                    Some(c @ ('`' | '\\')) => value.push(c),
                    _ => return Err(err(self.offset, "only \\` and \\\\ escape in a name")),
                },
                Some(c) => value.push(c),
                None => return Err(err(start, "unterminated name")),
            }
        }
    }

    /// Reads one Lisp datum after a quote. The outermost atom also ends at
    /// `,` and `:`, so `'ok, x` quotes `ok`.
    fn datum(&mut self, depth: usize, outermost: bool) -> Result<Expr, ReadError> {
        if depth > MAX_DEPTH {
            return Err(err(self.offset, "syntax nesting exceeds limit of 256"));
        }
        let start = self.offset;
        match self.peek() {
            Some('(') => {
                self.bump();
                let mut items = Vec::new();
                loop {
                    self.lisp_trivia();
                    match self.peek() {
                        Some(')') => {
                            self.bump();
                            return Ok(Expr::List(items));
                        }
                        None => return Err(err(start, "unterminated quoted list")),
                        _ => items.push(self.datum(depth + 1, false)?),
                    }
                }
            }
            Some('"') => {
                self.bump();
                Ok(Expr::String(self.string(start)?))
            }
            Some('\'') => {
                self.bump();
                let quoted = self.datum(depth + 1, outermost)?;
                Ok(Expr::List(vec![Expr::Symbol("quote".into()), quoted]))
            }
            Some(c) if !c.is_whitespace() && c != ')' && c != ';' => {
                while self.peek().is_some_and(|c| {
                    !c.is_whitespace()
                        && !matches!(c, '(' | ')' | ';')
                        && !(outermost && matches!(c, ',' | ':'))
                }) {
                    self.bump();
                }
                Ok(lisp_atom(&self.source[start..self.offset]))
            }
            _ => Err(err(start, "expected a datum after the quote")),
        }
    }

    fn lisp_trivia(&mut self) {
        loop {
            while self.peek().is_some_and(char::is_whitespace) {
                self.bump();
            }
            if self.peek() == Some(';') {
                while self.peek().is_some_and(|c| c != '\n') {
                    self.bump();
                }
            } else {
                return;
            }
        }
    }
}

fn lisp_atom(atom: &str) -> Expr {
    match atom {
        "nil" => Expr::Nil,
        "#t" => Expr::Bool(true),
        "#f" => Expr::Bool(false),
        _ => atom
            .parse::<i64>()
            .map(Expr::Int)
            .unwrap_or_else(|_| Expr::Symbol(atom.to_owned())),
    }
}

// --------------------------------------------------------------- parsing

struct Parser {
    tokens: Vec<(Tok, usize)>,
    position: usize,
    depth: usize,
}

fn sym(name: &str) -> Expr {
    Expr::Symbol(name.into())
}

fn precedence(op: &str) -> u8 {
    match op {
        "=" | "<" => 1,
        "+" | "-" => 2,
        _ => 3,
    }
}

impl Parser {
    fn peek(&self) -> &Tok {
        &self.tokens[self.position].0
    }

    fn peek_ahead(&self, ahead: usize) -> &Tok {
        let index = (self.position + ahead).min(self.tokens.len() - 1);
        &self.tokens[index].0
    }

    fn offset(&self) -> usize {
        self.tokens[self.position].1
    }

    fn previous(&self) -> Option<&Tok> {
        self.position
            .checked_sub(1)
            .map(|index| &self.tokens[index].0)
    }

    fn next(&mut self) -> Tok {
        let token = self.tokens[self.position].0.clone();
        if self.position + 1 < self.tokens.len() {
            self.position += 1;
        }
        token
    }

    fn expect(&mut self, token: &Tok, what: &str) -> Result<(), ReadError> {
        if self.peek() == token {
            self.next();
            Ok(())
        } else {
            Err(err(self.offset(), format!("expected {what}")))
        }
    }

    fn enter(&mut self) -> Result<(), ReadError> {
        self.depth += 1;
        if self.depth > MAX_DEPTH {
            Err(err(self.offset(), "syntax nesting exceeds limit of 256"))
        } else {
            Ok(())
        }
    }

    fn program(&mut self) -> Result<Vec<Expr>, ReadError> {
        let forms = self.statements(&Tok::Eof)?;
        self.expect(&Tok::Eof, "the end of the source")?;
        Ok(forms)
    }

    fn statements(&mut self, end: &Tok) -> Result<Vec<Expr>, ReadError> {
        let mut forms = Vec::new();
        loop {
            while self.peek() == &Tok::Newline {
                self.next();
            }
            if self.peek() == end || self.peek() == &Tok::Eof {
                return Ok(forms);
            }
            forms.push(self.statement()?);
            match self.peek() {
                Tok::Newline => {
                    self.next();
                }
                Tok::Dedent | Tok::Eof => {}
                _ if self.previous() == Some(&Tok::Dedent) => {}
                _ => return Err(err(self.offset(), "expected the end of the statement")),
            }
        }
    }

    fn statement(&mut self) -> Result<Expr, ReadError> {
        if matches!(self.peek(), Tok::Keyword(_)) {
            return self.expression();
        }
        let (head, callable) = self.postfix()?;
        let head = self.infix(head, 0)?;
        if self.peek() == &Tok::Colon && callable {
            self.next();
            let body = self.body()?;
            let mut items = match head {
                Expr::List(items) if !items.is_empty() => items,
                symbol => vec![symbol],
            };
            items.extend(body);
            return Ok(Expr::List(items));
        }
        Ok(head)
    }

    /// The statements after a `:`: an indented block, or statements
    /// separated by `;` on the same line.
    fn body(&mut self) -> Result<Vec<Expr>, ReadError> {
        if self.peek() == &Tok::Newline {
            self.next();
            self.expect(&Tok::Indent, "an indented block")?;
            let forms = self.statements(&Tok::Dedent)?;
            self.expect(&Tok::Dedent, "the end of the block")?;
            if forms.is_empty() {
                return Err(err(self.offset(), "a block needs a statement"));
            }
            Ok(forms)
        } else {
            let mut forms = vec![self.expression()?];
            while self.peek() == &Tok::Semi {
                self.next();
                forms.push(self.expression()?);
            }
            Ok(forms)
        }
    }

    fn expression(&mut self) -> Result<Expr, ReadError> {
        self.enter()?;
        let value = match self.peek() {
            Tok::Keyword(_) => self.open_form(),
            _ => {
                let (head, _) = self.postfix()?;
                self.infix(head, 0)
            }
        };
        self.depth -= 1;
        value
    }

    fn infix(&mut self, mut left: Expr, minimum: u8) -> Result<Expr, ReadError> {
        while let Tok::Op(op) = self.peek() {
            let op = *op;
            let level = precedence(op);
            if level < minimum {
                break;
            }
            self.next();
            let right = self.operand()?;
            let right = self.infix(right, level + 1)?;
            left = Expr::List(vec![sym(op), left, right]);
        }
        Ok(left)
    }

    fn operand(&mut self) -> Result<Expr, ReadError> {
        if matches!(self.peek(), Tok::Keyword(_)) {
            self.open_form()
        } else {
            Ok(self.postfix()?.0)
        }
    }

    /// A primary followed by calls. The flag says whether a block may
    /// follow it: a name or a call.
    fn postfix(&mut self) -> Result<(Expr, bool), ReadError> {
        self.enter()?;
        let offset = self.offset();
        let (mut value, mut callable) = match self.next() {
            Tok::Ident(name) => (Expr::Symbol(name), true),
            Tok::Int(value) => (Expr::Int(value), false),
            Tok::Str(value) => (Expr::String(value), false),
            Tok::Nil => (Expr::Nil, false),
            Tok::Bool(value) => (Expr::Bool(value), false),
            Tok::Quote(datum) => (Expr::List(vec![sym("quote"), datum]), false),
            Tok::LParen => {
                if self.peek() == &Tok::RParen {
                    self.next();
                    (Expr::List(Vec::new()), false)
                } else {
                    let inner = self.expression()?;
                    self.expect(&Tok::RParen, "')'")?;
                    (inner, false)
                }
            }
            _ => return Err(err(offset, "expected an expression")),
        };
        while self.peek() == &Tok::LParen {
            self.next();
            let mut items = vec![value];
            items.extend(self.arguments()?);
            value = Expr::List(items);
            callable = true;
        }
        self.depth -= 1;
        Ok((value, callable))
    }

    fn arguments(&mut self) -> Result<Vec<Expr>, ReadError> {
        let mut items = Vec::new();
        if self.peek() == &Tok::RParen {
            self.next();
            return Ok(items);
        }
        loop {
            items.push(self.expression()?);
            match self.next() {
                Tok::Comma => {}
                Tok::RParen => return Ok(items),
                _ => return Err(err(self.offset(), "expected ',' or ')'")),
            }
        }
    }

    fn name(&mut self) -> Result<Expr, ReadError> {
        match self.next() {
            Tok::Ident(name) => Ok(Expr::Symbol(name)),
            _ => Err(err(self.offset(), "expected a name")),
        }
    }

    fn parameters(&mut self) -> Result<Expr, ReadError> {
        self.expect(&Tok::LParen, "'('")?;
        let mut names = Vec::new();
        if self.peek() == &Tok::RParen {
            self.next();
            return Ok(Expr::List(names));
        }
        loop {
            names.push(self.name()?);
            match self.next() {
                Tok::Comma => {}
                Tok::RParen => return Ok(Expr::List(names)),
                _ => return Err(err(self.offset(), "expected ',' or ')'")),
            }
        }
    }

    fn open_form(&mut self) -> Result<Expr, ReadError> {
        let offset = self.offset();
        let Tok::Keyword(keyword) = self.next() else {
            return Err(err(offset, "expected a keyword"));
        };
        match keyword {
            "def" => {
                let name = self.name()?;
                if self.peek() == &Tok::LParen {
                    let parameters = self.parameters()?;
                    self.expect(&Tok::Colon, "':'")?;
                    let mut function = vec![sym("fn"), parameters];
                    function.extend(self.body()?);
                    Ok(Expr::List(vec![sym("def"), name, Expr::List(function)]))
                } else {
                    self.expect(&Tok::Op("="), "'=' or '('")?;
                    let value = self.expression()?;
                    Ok(Expr::List(vec![sym("def"), name, value]))
                }
            }
            "defmacro" => {
                let name = self.name()?;
                let parameters = self.parameters()?;
                self.expect(&Tok::Colon, "':'")?;
                let mut items = vec![sym("defmacro"), name, parameters];
                items.extend(self.body()?);
                Ok(Expr::List(items))
            }
            "fn" => {
                let parameters = self.parameters()?;
                self.expect(&Tok::Colon, "':'")?;
                let mut items = vec![sym("fn"), parameters];
                items.extend(self.body()?);
                Ok(Expr::List(items))
            }
            "let" => {
                let mut bindings = Vec::new();
                if self.peek() != &Tok::Colon {
                    loop {
                        let name = self.name()?;
                        self.expect(&Tok::Op("="), "'='")?;
                        let value = self.expression()?;
                        bindings.push(Expr::List(vec![name, value]));
                        if self.peek() == &Tok::Comma {
                            self.next();
                        } else {
                            break;
                        }
                    }
                }
                self.expect(&Tok::Colon, "':'")?;
                let mut items = vec![sym("let"), Expr::List(bindings)];
                items.extend(self.body()?);
                Ok(Expr::List(items))
            }
            "if" => self.conditional(),
            other => Err(err(offset, format!("unexpected keyword {other}"))),
        }
    }

    /// `if` with its `elif` and `else` branches, after the keyword.
    fn conditional(&mut self) -> Result<Expr, ReadError> {
        let condition = self.expression()?;
        self.expect(&Tok::Colon, "':'")?;
        let then = branch(self.body()?);
        let mut items = vec![sym("if"), condition, then];
        // A branch on the next line continues this `if`.
        if self.peek() == &Tok::Newline
            && matches!(self.peek_ahead(1), Tok::Keyword("elif" | "else"))
            && self.previous() != Some(&Tok::Dedent)
        {
            self.next();
        }
        match self.peek() {
            Tok::Keyword("elif") => {
                self.next();
                items.push(self.conditional()?);
            }
            Tok::Keyword("else") => {
                self.next();
                self.expect(&Tok::Colon, "':'")?;
                items.push(branch(self.body()?));
            }
            _ => {}
        }
        Ok(Expr::List(items))
    }
}

fn branch(mut forms: Vec<Expr>) -> Expr {
    if forms.len() == 1 {
        forms.pop().expect("one form")
    } else {
        let mut items = vec![sym("begin")];
        items.extend(forms);
        Expr::List(items)
    }
}

// -------------------------------------------------------------- printing

fn is_definition(form: &Expr) -> bool {
    matches!(form, Expr::List(items) if matches!(
        items.first(),
        Some(Expr::Symbol(head)) if matches!(head.as_str(), "def" | "defmacro" | "module" | "defprotocol")
    ))
}

fn plain_name(name: &str) -> bool {
    let mut chars = name.chars();
    chars.next().is_some_and(ident_start) && chars.all(ident_continue) && !KEYWORDS.contains(&name)
}

fn name(name: &str) -> String {
    if plain_name(name) {
        name.to_owned()
    } else {
        let mut out = String::from("`");
        for c in name.chars() {
            if matches!(c, '`' | '\\') {
                out.push('\\');
            }
            out.push(c);
        }
        out.push('`');
        out
    }
}

fn string_literal(value: &str, out: &mut String) {
    out.push('"');
    for c in value.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
}

fn symbol_of(expr: &Expr) -> Option<&str> {
    match expr {
        Expr::Symbol(name) => Some(name),
        _ => None,
    }
}

fn names(list: &Expr) -> Option<Vec<&str>> {
    match list {
        Expr::List(items) => items.iter().map(symbol_of).collect(),
        _ => None,
    }
}

/// The friendlier shapes a form can take, recognised only when exact.
enum Shape<'a> {
    DefValue(&'a str, &'a Expr),
    DefFn(&'a str, Vec<&'a str>, &'a [Expr]),
    Defmacro(&'a str, Vec<&'a str>, &'a [Expr]),
    Fn(Vec<&'a str>, &'a [Expr]),
    Let(Vec<(&'a str, &'a Expr)>, &'a [Expr]),
    If(&'a Expr, &'a Expr, Option<&'a Expr>),
    Binary(&'static str, &'a Expr, &'a Expr),
    Quote(&'a Expr),
    Call(&'a Expr, &'a [Expr]),
    Atom,
}

fn shape(expr: &Expr) -> Shape<'_> {
    let Expr::List(items) = expr else {
        return Shape::Atom;
    };
    let Some((head, rest)) = items.split_first() else {
        return Shape::Atom;
    };
    let call = Shape::Call(head, rest);
    let Some(head_name) = symbol_of(head) else {
        return call;
    };
    match (head_name, rest) {
        ("def", [target, value]) if symbol_of(target).is_some_and(plain_name) => {
            let target = symbol_of(target).expect("checked");
            if let Shape::Fn(parameters, body) = shape(value) {
                Shape::DefFn(target, parameters, body)
            } else {
                Shape::DefValue(target, value)
            }
        }
        ("defmacro", [target, parameters, body @ ..])
            if !body.is_empty() && symbol_of(target).is_some_and(plain_name) =>
        {
            match names(parameters) {
                Some(list) if list.iter().all(|n| plain_name(n)) => {
                    Shape::Defmacro(symbol_of(target).expect("checked"), list, body)
                }
                _ => call,
            }
        }
        ("fn", [parameters, body @ ..]) if !body.is_empty() => match names(parameters) {
            Some(list) if list.iter().all(|n| plain_name(n)) => Shape::Fn(list, body),
            _ => call,
        },
        ("let", [Expr::List(bindings), body @ ..]) if !body.is_empty() => {
            let mut pairs = Vec::new();
            for binding in bindings {
                match binding {
                    Expr::List(pair) if pair.len() == 2 => match symbol_of(&pair[0]) {
                        Some(n) if plain_name(n) => pairs.push((n, &pair[1])),
                        _ => return call,
                    },
                    _ => return call,
                }
            }
            Shape::Let(pairs, body)
        }
        ("if", [condition, then]) => Shape::If(condition, then, None),
        ("if", [condition, then, otherwise]) => Shape::If(condition, then, Some(otherwise)),
        ("quote", [datum]) => Shape::Quote(datum),
        (op, [left, right]) => match operator_name(op) {
            Some(op) => Shape::Binary(op, left, right),
            None => call,
        },
        _ => call,
    }
}

fn operator_name(name: &str) -> Option<&'static str> {
    let mut chars = name.chars();
    let first = chars.next()?;
    if chars.next().is_some() {
        return None;
    }
    operator(first)
}

fn is_open(expr: &Expr) -> bool {
    matches!(
        shape(expr),
        Shape::DefValue(..)
            | Shape::DefFn(..)
            | Shape::Defmacro(..)
            | Shape::Fn(..)
            | Shape::Let(..)
            | Shape::If(..)
    )
}

/// The statements a branch stands for: a `begin` of two or more is its
/// statements, anything else is one.
fn branch_forms(expr: &Expr) -> &[Expr] {
    match expr {
        Expr::List(items) if items.len() > 2 && symbol_of(&items[0]) == Some("begin") => {
            &items[1..]
        }
        _ => core::slice::from_ref(expr),
    }
}

/// An expression on one line.
fn inline(expr: &Expr, out: &mut String) -> Result<(), ReadError> {
    match expr {
        Expr::Nil => out.push_str("nil"),
        Expr::Bool(true) => out.push_str("#t"),
        Expr::Bool(false) => out.push_str("#f"),
        Expr::Int(value) => out.push_str(&value.to_string()),
        Expr::String(value) => string_literal(value, out),
        Expr::Symbol(value) => out.push_str(&name(value)),
        Expr::ScopedSymbol { .. } => {
            return Err(err(0, "a scoped symbol has no surface notation"));
        }
        Expr::List(items) if items.is_empty() => out.push_str("()"),
        Expr::List(_) => match shape(expr) {
            Shape::DefValue(target, value) => {
                out.push_str("def ");
                out.push_str(target);
                out.push_str(" = ");
                inline(value, out)?;
            }
            Shape::DefFn(target, parameters, body) => {
                out.push_str("def ");
                out.push_str(target);
                parameter_list(&parameters, out);
                out.push_str(": ");
                inline_body(body, out)?;
            }
            Shape::Defmacro(target, parameters, body) => {
                out.push_str("defmacro ");
                out.push_str(target);
                parameter_list(&parameters, out);
                out.push_str(": ");
                inline_body(body, out)?;
            }
            Shape::Fn(parameters, body) => {
                out.push_str("fn");
                parameter_list(&parameters, out);
                out.push_str(": ");
                inline_body(body, out)?;
            }
            Shape::Let(bindings, body) => {
                out.push_str("let");
                for (index, (target, value)) in bindings.iter().enumerate() {
                    out.push_str(if index == 0 { " " } else { ", " });
                    out.push_str(target);
                    out.push_str(" = ");
                    wrapped(value, out)?;
                }
                out.push_str(": ");
                inline_body(body, out)?;
            }
            Shape::If(condition, then, otherwise) => {
                out.push_str("if ");
                wrapped(condition, out)?;
                out.push_str(": ");
                inline_body(branch_forms(then), out)?;
                let mut rest = otherwise;
                while let Some(next) = rest {
                    match shape(next) {
                        Shape::If(condition, then, otherwise) => {
                            out.push_str(" elif ");
                            wrapped(condition, out)?;
                            out.push_str(": ");
                            inline_body(branch_forms(then), out)?;
                            rest = otherwise;
                        }
                        _ => {
                            out.push_str(" else: ");
                            inline_body(branch_forms(next), out)?;
                            rest = None;
                        }
                    }
                }
            }
            Shape::Binary(op, left, right) => {
                let level = precedence(op);
                operand(left, level, false, out)?;
                out.push(' ');
                out.push_str(op);
                out.push(' ');
                operand(right, level, true, out)?;
            }
            Shape::Quote(datum) => quoted(datum, out)?,
            Shape::Call(head, arguments) => {
                call_head(head, out)?;
                out.push('(');
                for (index, argument) in arguments.iter().enumerate() {
                    if index > 0 {
                        out.push_str(", ");
                    }
                    inline(argument, out)?;
                }
                out.push(')');
            }
            Shape::Atom => unreachable!("lists have a shape"),
        },
    }
    Ok(())
}

fn parameter_list(parameters: &[&str], out: &mut String) {
    out.push('(');
    out.push_str(&parameters.join(", "));
    out.push(')');
}

/// Statements on one line: each open form is parenthesised, so a body
/// never swallows what follows it.
fn inline_body(forms: &[Expr], out: &mut String) -> Result<(), ReadError> {
    for (index, form) in forms.iter().enumerate() {
        if index > 0 {
            out.push_str("; ");
        }
        wrapped(form, out)?;
    }
    Ok(())
}

fn wrapped(expr: &Expr, out: &mut String) -> Result<(), ReadError> {
    if is_open(expr) {
        out.push('(');
        inline(expr, out)?;
        out.push(')');
        Ok(())
    } else {
        inline(expr, out)
    }
}

fn operand(expr: &Expr, level: u8, right: bool, out: &mut String) -> Result<(), ReadError> {
    let needs = match shape(expr) {
        Shape::Binary(op, ..) => {
            let inner = precedence(op);
            inner < level || (right && inner == level)
        }
        _ => is_open(expr),
    };
    if needs {
        out.push('(');
        inline(expr, out)?;
        out.push(')');
        Ok(())
    } else {
        inline(expr, out)
    }
}

fn call_head(head: &Expr, out: &mut String) -> Result<(), ReadError> {
    match head {
        Expr::Symbol(_) => inline(head, out),
        Expr::List(items) if !items.is_empty() && matches!(shape(head), Shape::Call(..)) => {
            inline(head, out)
        }
        _ => {
            out.push('(');
            inline(head, out)?;
            out.push(')');
            Ok(())
        }
    }
}

fn quoted(datum: &Expr, out: &mut String) -> Result<(), ReadError> {
    let atom_ok = match datum {
        Expr::Symbol(value) => !value.contains([',', ':']),
        _ => true,
    };
    let mut text = String::new();
    if atom_ok && lisp(datum, &mut text).is_ok() {
        out.push('\'');
        out.push_str(&text);
        Ok(())
    } else {
        out.push_str("quote(");
        inline(datum, out)?;
        out.push(')');
        Ok(())
    }
}

fn pad(indent: usize, out: &mut String) {
    for _ in 0..indent {
        out.push(' ');
    }
}

/// Heads whose leading arguments stay on the first line and whose
/// remaining arguments become an indented block.
fn block_head(expr: &Expr) -> Option<usize> {
    let Expr::List(items) = expr else {
        return None;
    };
    let head = symbol_of(items.first()?)?;
    if !plain_name(head) {
        return None;
    }
    let leading = match head {
        "module" | "defprotocol" | "with-handler" | "with-restart" => 1,
        "begin" => 0,
        _ => return None,
    };
    (items.len() > leading + 2).then_some(leading)
}

fn statement(expr: &Expr, indent: usize, out: &mut String) -> Result<(), ReadError> {
    pad(indent, out);
    let mut line = String::new();
    inline(expr, &mut line)?;
    let fits = indent + line.len() <= WIDTH && !line.contains('\n');
    match shape(expr) {
        Shape::DefFn(target, parameters, body) if !fits || needs_block(body) => {
            out.push_str("def ");
            out.push_str(target);
            parameter_list(&parameters, out);
            out.push(':');
            block(body, indent, out)
        }
        Shape::Defmacro(target, parameters, body) if !fits || needs_block(body) => {
            out.push_str("defmacro ");
            out.push_str(target);
            parameter_list(&parameters, out);
            out.push(':');
            block(body, indent, out)
        }
        Shape::Fn(parameters, body) if !fits || needs_block(body) => {
            out.push_str("fn");
            parameter_list(&parameters, out);
            out.push(':');
            block(body, indent, out)
        }
        Shape::Let(bindings, body) if !fits || needs_block(body) => {
            out.push_str("let");
            for (index, (target, value)) in bindings.iter().enumerate() {
                out.push_str(if index == 0 { " " } else { ", " });
                out.push_str(target);
                out.push_str(" = ");
                wrapped(value, out)?;
            }
            out.push(':');
            block(body, indent, out)
        }
        Shape::If(condition, then, otherwise)
            if !fits || is_open(then) || otherwise.is_some_and(is_open) =>
        {
            out.push_str("if ");
            wrapped(condition, out)?;
            out.push(':');
            block(branch_forms(then), indent, out)?;
            let mut rest = otherwise;
            while let Some(next) = rest {
                pad(indent, out);
                match shape(next) {
                    Shape::If(condition, then, otherwise) => {
                        out.push_str("elif ");
                        wrapped(condition, out)?;
                        out.push(':');
                        block(branch_forms(then), indent, out)?;
                        rest = otherwise;
                    }
                    _ => {
                        out.push_str("else:");
                        block(branch_forms(next), indent, out)?;
                        rest = None;
                    }
                }
            }
            Ok(())
        }
        _ => {
            if let (false, Some(leading)) = (fits, block_head(expr)) {
                let Expr::List(items) = expr else {
                    unreachable!("block heads are lists")
                };
                inline(&items[0], out)?;
                if leading > 0 {
                    out.push('(');
                    for (index, argument) in items[1..=leading].iter().enumerate() {
                        if index > 0 {
                            out.push_str(", ");
                        }
                        inline(argument, out)?;
                    }
                    out.push(')');
                }
                out.push(':');
                return block(&items[leading + 1..], indent, out);
            }
            if fits {
                out.push_str(&line);
            } else {
                broken(expr, indent, out)?;
            }
            out.push('\n');
            Ok(())
        }
    }
}

/// Whether a body is better as a block: it holds an open form that is
/// itself better on several lines.
fn needs_block(body: &[Expr]) -> bool {
    body.len() > 1 || body.iter().any(is_open)
}

fn block(forms: &[Expr], indent: usize, out: &mut String) -> Result<(), ReadError> {
    // One short, plain statement stays on the line of its colon.
    if let [form] = forms {
        if !is_open(form) && block_head(form).is_none() {
            let mut line = String::new();
            inline(form, &mut line)?;
            let start = out.rfind('\n').map_or(0, |index| index + 1);
            if out.len() - start + 1 + line.len() <= WIDTH {
                out.push(' ');
                out.push_str(&line);
                out.push('\n');
                return Ok(());
            }
        }
    }
    out.push('\n');
    for form in forms {
        statement(form, indent + 2, out)?;
    }
    Ok(())
}

/// An expression too long for one line, broken inside its call
/// parentheses, where newlines are ignored.
fn broken(expr: &Expr, indent: usize, out: &mut String) -> Result<(), ReadError> {
    let mut line = String::new();
    inline(expr, &mut line)?;
    let start = out.rfind('\n').map_or(0, |index| index + 1);
    let column = out.len() - start;
    if column + line.len() <= WIDTH {
        out.push_str(&line);
        return Ok(());
    }
    match shape(expr) {
        Shape::Call(head, arguments) if !arguments.is_empty() => {
            call_head(head, out)?;
            out.push_str("(\n");
            for (index, argument) in arguments.iter().enumerate() {
                pad(indent + 2, out);
                broken(argument, indent + 2, out)?;
                if index + 1 < arguments.len() {
                    out.push(',');
                }
                out.push('\n');
            }
            pad(indent, out);
            out.push(')');
            Ok(())
        }
        _ => {
            out.push_str(&line);
            Ok(())
        }
    }
}

// ----------------------------------------------------- Lisp printing

fn lisp(expr: &Expr, out: &mut String) -> Result<(), ReadError> {
    match expr {
        Expr::Nil => out.push_str("nil"),
        Expr::Bool(true) => out.push_str("#t"),
        Expr::Bool(false) => out.push_str("#f"),
        Expr::Int(value) => out.push_str(&value.to_string()),
        Expr::String(value) => string_literal(value, out),
        Expr::Symbol(value) => {
            let readable = !value.is_empty()
                && !value.starts_with(['\'', '"'])
                && !value
                    .chars()
                    .any(|c| c.is_whitespace() || matches!(c, '(' | ')' | ';' | '"'))
                && lisp_atom(value) == Expr::Symbol(value.clone());
            if !readable {
                return Err(err(0, format!("the symbol {value:?} has no Lisp notation")));
            }
            out.push_str(value);
        }
        Expr::ScopedSymbol { .. } => {
            return Err(err(0, "a scoped symbol has no Lisp notation"));
        }
        Expr::List(items) => {
            if let [Expr::Symbol(head), datum] = items.as_slice() {
                if head == "quote" {
                    out.push('\'');
                    return lisp(datum, out);
                }
            }
            out.push('(');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push(' ');
                }
                lisp(item, out)?;
            }
            out.push(')');
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::read_all;

    fn round_trip(lisp_source: &str) -> String {
        let forms = read_all(lisp_source).unwrap();
        let surface = print_surface(&forms).unwrap();
        let back = read_surface(&surface)
            .unwrap_or_else(|error| panic!("{error}\n--- surface ---\n{surface}"));
        assert_eq!(back, forms, "\n--- surface ---\n{surface}");
        surface
    }

    #[test]
    fn prints_the_friendly_forms() {
        assert_eq!(round_trip("(def x 42)"), "def x = 42\n");
        assert_eq!(
            round_trip("(def square (fn (x) (* x x)))"),
            "def square(x): x * x\n"
        );
        assert_eq!(round_trip("(f a (g b) 'c)"), "f(a, g(b), 'c)\n");
        assert_eq!(round_trip("(+ 1 (* 2 3))"), "1 + 2 * 3\n");
        assert_eq!(round_trip("(* (+ 1 2) 3)"), "(1 + 2) * 3\n");
        assert_eq!(round_trip("(- (- a b) c)"), "a - b - c\n");
        assert_eq!(round_trip("(- a (- b c))"), "a - (b - c)\n");
        assert_eq!(round_trip("(+ a b c)"), "`+`(a, b, c)\n");
        assert_eq!(round_trip("'(add int)"), "'(add int)\n");
    }

    #[test]
    fn round_trips_awkward_trees() {
        for source in [
            "()",
            "(())",
            "((f x) y)",
            "(if c a)",
            "(if c (begin a b) (begin d))",
            "(if a (if b x) y)",
            "(if a (if b x y) (if c z))",
            "(fn () 1)",
            "(fn (x) (fn (y) (+ x y)))",
            "(let () 1)",
            "(let ((x 1) (y (fn (a) a))) x y)",
            "(let ((x)) x)",
            "(def f (fn (x . y) x))",
            "(f (if a b c) (fn (x) x x))",
            "(+ (fn (x) x) 1)",
            "(quote x y)",
            "(quote (a, b))",
            "'(a, b)",
            "(quote a:b)",
            "(if def else)",
            "(- 5)",
            "(- -5 3)",
            "(f -5)",
            "(1+ x)",
            "(nil #t #f \"a\\nb\\\"c\")",
            "(module m (export a) (def a 1) (def b (fn (x) (if x 1 (begin 2 3)))))",
            "(with-handler (k p) p (/ 1 0))",
            "(begin)",
            "(begin 1)",
        ] {
            round_trip(source);
        }
    }

    #[test]
    fn reads_blocks_and_branches() {
        let source = "\
def classify(n):
  if n < 0:
    'negative
  elif n = 0: 'zero
  else:
    log(n)
    'positive

module(math):
  export(square)
  def square(x): x * x
";
        let forms = read_surface(source).unwrap();
        let expected = read_all(
            "(def classify (fn (n) (if (< n 0) 'negative (if (= n 0) 'zero (begin (log n) 'positive)))))
             (module math (export square) (def square (fn (x) (* x x))))",
        )
        .unwrap();
        assert_eq!(forms, expected);
    }

    #[test]
    fn reports_errors_with_offsets() {
        assert!(read_surface("f(a b)").is_err());
        assert!(read_surface("a+b").is_ok()); // one name
        assert!(read_surface("a +b").is_err());
        assert!(read_surface("if x:\n\ty").is_err());
        assert!(read_surface("def f(x):\n").is_err());
    }
}
