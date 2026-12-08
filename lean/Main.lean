/-
quarto-lean-hl: elaborate a Lean file and print highlighting spans for it.

Usage: quarto-lean-hl FILE.lean

Prints one JSON object on stdout:

  { "spans": [[start, end, capture], ...],   -- UTF-8 byte offsets, end exclusive
    "errors": N,                              -- error messages SubVerso attached
    "messages": ["..."],                      -- their text
    "unaligned": N,                           -- tokens not found in the source
    "reconstructs": bool,                     -- tree text == source text
    "seconds": {"import": s, "elab": s, "highlight": s} }

Capture names are the standard tree-sitter ones that Quarto 2's highlighting
palettes color (keyword, function, type, variable, operator, ...).

Licensing: this file is licensed under the Apache License, Version 2.0 (see
LICENSE-APACHE in this directory), unlike the rest of the repository, which is
MIT. The import/elaborate/highlight pipeline in `run` is adapted from
SubVerso's `ExtractModule.lean` (https://github.com/leanprover/subverso),
Copyright (c) 2023-2024 Lean FRO LLC, licensed under the Apache License,
Version 2.0. Changes from the original, Copyright (c) 2026 Carlos Scheidegger:
it reads a file path instead of a module name, drops the module-extraction
options and timing report, and converts SubVerso's highlighted code into
byte-offset spans with tree-sitter capture names (everything outside `run`).
-/
import SubVerso.Compat
import SubVerso.Module

open Lean Elab Frontend
open SubVerso SubVerso.Highlighting

/-- Is a constant's signature that of a type (its type ends in a sort)? -/
def looksLikeType (sig : String) : Bool :=
  -- The signature is `Name binders : Ty`; take the part after the last " : ".
  let ty := ((sig.replace "\n" " ").splitOn " : ").getLast!.trimAscii.toString
  let last := (ty.splitOn " → ").getLast!.trimAscii.toString
  last.startsWith "Type" || last.startsWith "Sort" || last == "Prop"

/-- SubVerso token kind → standard tree-sitter capture name (none = unstyled). -/
def capture : Token.Kind → Option String
  | .keyword .. => some "keyword"
  | .delim .. => some "punctuation.delimiter"
  | .operator .. => some "operator"
  | .bracket .. => some "punctuation.bracket"
  | .separator .. => some "punctuation.delimiter"
  | .const _ sig _ _ _ => some (if looksLikeType sig then "type" else "function")
  | .anonCtor .. => some "constructor"
  | .var .. => some "variable"
  | .wildcard .. => some "variable.builtin"
  | .str .. => some "string"
  | .num .. => some "number"
  | .char .. => some "character"
  | .option .. => some "property"
  | .docComment => some "comment.documentation"
  | .lineComment | .blockComment | .commentDelim => some "comment"
  | .sort .. => some "type.builtin"
  | .levelVar .. => some "type.parameter"
  | .levelOp .. => some "operator"
  | .levelConst .. => some "number"
  | .moduleName .. => some "module"
  | .withType .. | .unknown => none

/-- First byte offset ≥ `from` where `needle` occurs in `hay`. -/
def findBytes (hay needle : ByteArray) (start : Nat) : Option Nat := Id.run do
  if needle.size == 0 then return some start
  let mut i := start
  while i + needle.size ≤ hay.size do
    let mut ok := true
    for j in [0:needle.size] do
      if hay[i + j]! != needle[j]! then
        ok := false
        break
    if ok then return some i
    i := i + 1
  return none

/-- ASCII-identifier-shaped (`Topology`, `Foo.Bar`), as opposed to a symbol. -/
def isIdentLike (t : String) : Bool :=
  t.length > 0 && t.all (fun c => c.isAlphanum || c == '.' || c == '_') && t.front.isAlpha

structure Walk where
  pos : Nat := 0
  spans : Array (Nat × Nat × String) := #[]
  text : String := ""
  errors : Nat := 0
  unaligned : Nat := 0
  errorTexts : Array String := #[]

partial def walk (src : ByteArray) : Highlighted → StateM Walk Unit
  | .token tok => do
    let s ← get
    let bytes := tok.content.toUTF8
    match findBytes src bytes s.pos with
    | some i =>
      let e := i + bytes.size
      let spans := match capture tok.kind with
        | some c => if e > i then s.spans.push (i, e, c) else s.spans
        | none => match tok.kind with
          -- SubVerso leaves Mathlib-style notation atoms (`‖`, `∫`, `∑`, `𝓝[≠]`)
          -- and `open`ed namespace names as `unknown`; split them by shape.
          | .unknown =>
            if e == i then s.spans
            else if isIdentLike tok.content then s.spans.push (i, e, "namespace")
            else s.spans.push (i, e, "operator")
          | _ => s.spans
      set { s with pos := e, spans, text := s.text ++ tok.content }
    | none => set { s with unaligned := s.unaligned + 1, text := s.text ++ tok.content }
  | .text str | .unparsed str => modify fun s =>
    -- Whitespace and unhighlighted text: advance only if it is literally next.
    let b := str.toUTF8
    let pos := if findBytes src b s.pos == some s.pos then s.pos + b.size else s.pos
    { s with pos, text := s.text ++ str }
  | .seq hls => hls.forM (walk src)
  | .span info content => do
    for (k, msg) in info do
      if k == .error then
        modify fun s => { s with errors := s.errors + 1,
                                 errorTexts := s.errorTexts.push (msg.toString.take 300).toString }
    walk src content
  | .tactics _ _ _ content => walk src content
  | .point .. => pure ()

def secs (t0 t1 : Nat) : Json := Json.num ⟨Int.ofNat ((t1 - t0) / 1000000), 3⟩

unsafe def run (fname : System.FilePath) : IO UInt32 := do
  let t0 ← IO.monoNanosNow
  initSearchPath (← findSysroot)
  let contents ← IO.FS.readFile fname
  let ictx := Parser.mkInputContext contents fname.toString
  let (headerStx, parserState, msgs) ← Parser.parseHeader ictx
  let imports := headerToImports headerStx
  enableInitializersExecution
  let env ← Compat.importModules imports {} (isModule := Compat.isModule headerStx)
    (asServer := true) (setupJson? := none)
  let t1 ← IO.monoNanosNow
  let pctx : Frontend.Context := { inputCtx := ictx }
  let commandState : Command.State := { env, maxRecDepth := defaultMaxRecDepth, messages := msgs }
  let scopes :=
    let sc := commandState.scopes[0]!
    { sc with opts := sc.opts.setBool `pp.tagAppFns true } :: commandState.scopes.tail!
  let cmdSt ← IO.mkRef { commandState := { commandState with scopes }, parserState,
                          cmdPos := parserState.pos }
  let res ← Compat.Frontend.processCommands headerStx pctx cmdSt
  let msgList := (← cmdSt.get).commandState.messages.toList
  let msgJson ← msgList.filterMapM fun m => do
    if m.severity == .error then
      let txt ← m.data.toString
      pure (some (Json.str s!"{m.pos.line}:{m.pos.column}: {txt}"))
    else pure none
  let t2 ← IO.monoNanosNow
  let res := res.updateLeading contents
  let hls ← (Frontend.runCommandElabM <| Command.liftTermElabM <|
    highlightFrontendResult res) pctx cmdSt
  let t3 ← IO.monoNanosNow
  let src := contents.toUTF8
  let ((), w) := (hls.forM (walk src)).run {}
  let spans := w.spans.map fun (s, e, c) => Json.arr #[s, e, c]
  IO.println <| Json.compress <| Json.mkObj [
    ("spans", Json.arr spans),
    ("errors", w.errors),
    ("messages", Json.arr (msgJson.toArray ++ w.errorTexts.map Json.str)),
    ("unaligned", w.unaligned),
    ("reconstructs", w.text == contents),
    ("seconds", Json.mkObj [("import", secs t0 t1), ("elab", secs t1 t2),
                            ("highlight", secs t2 t3)])
  ]
  return 0

unsafe def main (args : List String) : IO UInt32 := do
  match args with
  | [f] => run f
  | _ => IO.eprintln "usage: quarto-lean-hl FILE.lean"; return 1
