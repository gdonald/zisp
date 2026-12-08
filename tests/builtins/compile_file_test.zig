//! eval-when semantics and compile-file top-level processing.
//!
//! Covers the CLHS 3.2.3.1 rules: single situations and all seven non-empty
//! situation subsets at top level and inside top-level progn, runtime
//! (non-top-level) eval-when, deprecated situation names, and the 21-cell
//! corpus diffed byte-for-byte against SBCL's compile-file + load output.

const std = @import("std");
const testing = std.testing;
const zisp = @import("zisp");
const value = zisp.value;
const heap_mod = zisp.heap;
const symbol_mod = zisp.symbol;
const Evaluator = zisp.eval.Evaluator;
const Error = zisp.eval.eval.Error;
const Value = value.Value;

const corpus_text = @embedFile("../lisp/eval-when-corpus.lisp");
const corpus_expected = @embedFile("../lisp/eval-when-corpus.expected");

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    interner: symbol_mod.Interner,
    heap: zisp.Heap,
    aw: std.Io.Writer.Allocating,
    warn_aw: std.Io.Writer.Allocating,
    ev: Evaluator,

    fn init(allocator: std.mem.Allocator) !*Fixture {
        const fx = try allocator.create(Fixture);
        fx.* = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .interner = try symbol_mod.Interner.init(allocator),
            .heap = undefined,
            .aw = std.Io.Writer.Allocating.init(allocator),
            .warn_aw = std.Io.Writer.Allocating.init(allocator),
            .ev = undefined,
        };
        try symbol_mod.initStandardSymbols(&fx.interner);
        fx.heap = zisp.Heap.init(fx.arena.allocator());
        fx.ev = Evaluator.init(allocator, &fx.heap, &fx.interner);
        fx.ev.out = &fx.aw.writer;
        fx.ev.warn_out = &fx.warn_aw.writer;
        fx.ev.io = std.testing.io;
        try zisp.eval.registerStandardSpecialForms(&fx.ev);
        try zisp.builtins.registerStandard(&fx.ev);
        try zisp.builtins.registerSystem(&fx.ev);
        return fx;
    }

    fn deinit(self: *Fixture, allocator: std.mem.Allocator) void {
        self.ev.deinit();
        self.aw.deinit();
        self.warn_aw.deinit();
        self.interner.deinit();
        self.arena.deinit();
        allocator.destroy(self);
    }

    fn evalStr(self: *Fixture, src: []const u8) !Value {
        var tk = zisp.reader.Source.init(src);
        var rd = zisp.reader.Reader.init(&tk, &self.heap, &self.interner);
        var result = value.NIL;
        while (try rd.read()) |form| {
            result = try self.ev.eval(form);
        }
        return result;
    }

    /// Minimal-compile `source`, then evaluate the collected load forms.
    /// Returns the console output with phase markers, matching the shape of
    /// the SBCL golden file.
    fn compileAndLoad(self: *Fixture, allocator: std.mem.Allocator, source: []const u8) ![]const u8 {
        var load_forms: std.ArrayList(Value) = .empty;
        defer load_forms.deinit(allocator);
        // The collected forms are pinned while they are compiled, and
        // stay pinned until they have been evaluated.
        const pin_mark = self.ev.pinMark();
        defer self.ev.unpinTo(pin_mark);

        try self.aw.writer.print("== COMPILE ==\n", .{});
        try zisp.builtins.system.compileSource(&self.ev, source, &load_forms);
        try self.aw.writer.print("== LOAD ==\n", .{});
        for (load_forms.items) |f| {
            _ = try self.ev.eval(f);
        }
        return self.aw.written();
    }
};

fn newFx() !*Fixture {
    return Fixture.init(testing.allocator);
}

// --- single situations at top level ---

test "top-level eval-when with :compile-toplevel runs at compile time only" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    const out = try fx.compileAndLoad(testing.allocator,
        \\(eval-when (:compile-toplevel) (format t "m~%"))
    );
    try testing.expectEqualStrings("== COMPILE ==\nm\n== LOAD ==\n", out);
}

test "top-level eval-when with :load-toplevel runs at load time only" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    const out = try fx.compileAndLoad(testing.allocator,
        \\(eval-when (:load-toplevel) (format t "m~%"))
    );
    try testing.expectEqualStrings("== COMPILE ==\n== LOAD ==\nm\n", out);
}

test "top-level eval-when with :execute alone is discarded by compile-file" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    const out = try fx.compileAndLoad(testing.allocator,
        \\(eval-when (:execute) (format t "m~%"))
    );
    try testing.expectEqualStrings("== COMPILE ==\n== LOAD ==\n", out);
}

// --- all seven non-empty subsets, top level and inside progn ---

const Subset = struct {
    situations: []const u8,
    compile_marker: bool,
    load_marker: bool,
};

const subsets = [_]Subset{
    .{ .situations = ":compile-toplevel", .compile_marker = true, .load_marker = false },
    .{ .situations = ":load-toplevel", .compile_marker = false, .load_marker = true },
    .{ .situations = ":execute", .compile_marker = false, .load_marker = false },
    .{ .situations = ":compile-toplevel :load-toplevel", .compile_marker = true, .load_marker = true },
    .{ .situations = ":compile-toplevel :execute", .compile_marker = true, .load_marker = false },
    .{ .situations = ":load-toplevel :execute", .compile_marker = false, .load_marker = true },
    .{ .situations = ":compile-toplevel :load-toplevel :execute", .compile_marker = true, .load_marker = true },
};

fn checkSubset(sub: Subset, wrap_in_progn: bool) !void {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    const source = if (wrap_in_progn)
        try std.fmt.allocPrint(testing.allocator,
            \\(progn (eval-when ({s}) (format t "m~%")))
        , .{sub.situations})
    else
        try std.fmt.allocPrint(testing.allocator,
            \\(eval-when ({s}) (format t "m~%"))
        , .{sub.situations});
    defer testing.allocator.free(source);

    const expected = try std.fmt.allocPrint(testing.allocator, "== COMPILE ==\n{s}== LOAD ==\n{s}", .{
        if (sub.compile_marker) "m\n" else "",
        if (sub.load_marker) "m\n" else "",
    });
    defer testing.allocator.free(expected);

    const out = try fx.compileAndLoad(testing.allocator, source);
    try testing.expectEqualStrings(expected, out);
}

test "all seven situation subsets at top level" {
    for (subsets) |sub| {
        try checkSubset(sub, false);
    }
}

test "all seven situation subsets inside a top-level progn" {
    for (subsets) |sub| {
        try checkSubset(sub, true);
    }
}

// --- non-top-level eval-when: only :execute applies ---

test "non-top-level eval-when evaluates the body only for :execute" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    const a = try fx.evalStr("(let () (eval-when (:execute) 5))");
    try testing.expectEqual(@as(i64, 5), a.toFixnum());
    const b = try fx.evalStr("(let () (eval-when (:compile-toplevel) 5))");
    try testing.expect(b.equalsRaw(value.NIL));
    const c = try fx.evalStr("(let () (eval-when (:load-toplevel) 5))");
    try testing.expect(c.equalsRaw(value.NIL));
    const d = try fx.evalStr("(let () (eval-when (:compile-toplevel :load-toplevel) 5))");
    try testing.expect(d.equalsRaw(value.NIL));
}

test "eval-when rejects an unknown situation" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    try testing.expectError(Error.ProgramError, fx.evalStr("(eval-when (:sometime) 5)"));
}

// --- deprecated situation names ---

test "deprecated eval-when situations map to modern ones with a warning" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    const a = try fx.evalStr("(eval-when (eval) 5)");
    try testing.expectEqual(@as(i64, 5), a.toFixnum());
    const b = try fx.evalStr("(eval-when (compile) 5)");
    try testing.expect(b.equalsRaw(value.NIL));
    const c = try fx.evalStr("(eval-when (load) 5)");
    try testing.expect(c.equalsRaw(value.NIL));

    const warnings = fx.warn_aw.written();
    try testing.expect(std.mem.count(u8, warnings, "deprecated EVAL-WHEN situation") == 3);
    try testing.expect(std.mem.indexOf(u8, warnings, ":EXECUTE") != null);
    try testing.expect(std.mem.indexOf(u8, warnings, ":COMPILE-TOPLEVEL") != null);
    try testing.expect(std.mem.indexOf(u8, warnings, ":LOAD-TOPLEVEL") != null);
}

test "deprecated situations work in compile-file processing" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    const out = try fx.compileAndLoad(testing.allocator,
        \\(eval-when (compile) (format t "c~%"))
        \\(eval-when (load) (format t "l~%"))
    );
    try testing.expectEqualStrings("== COMPILE ==\nc\n== LOAD ==\nl\n", out);
}

// --- the 21-cell state-table corpus, diffed against SBCL ---

test "eval-when corpus output matches SBCL byte for byte" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    const out = try fx.compileAndLoad(testing.allocator, corpus_text);
    try testing.expectEqualStrings(corpus_expected, out);
}

// --- defmacro is available at compile time ---

test "compile-file evaluates defmacro at compile time and keeps it for load" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    const out = try fx.compileAndLoad(testing.allocator,
        \\(defmacro em (x) `(format t "~a~%" ,x))
        \\(eval-when (:compile-toplevel) (em "compile"))
        \\(eval-when (:load-toplevel) (em "load"))
    );
    try testing.expectEqualStrings("== COMPILE ==\ncompile\n== LOAD ==\nload\n", out);
}

// --- compile-file builtin and pathname variables ---

test "compile-file writes a loadable fasl and binds the pathname variables" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "cf.lisp",
        .data =
        \\(eval-when (:compile-toplevel)
        \\  (setq seen-compile-pathname *compile-file-pathname*)
        \\  (setq seen-compile-truename *compile-file-truename*))
        \\(setq seen-load-pathname *load-pathname*)
        \\(setq loaded-marker 99)
        ,
    });
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/cf.lisp", .{tmp.sub_path});
    defer testing.allocator.free(path);

    const src_form = try std.fmt.allocPrint(testing.allocator, "(namestring (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(src_form);
    const fasl_v = try fx.evalStr(src_form);
    try testing.expect(fasl_v.tag() == .heap and heap_mod.heapType(fasl_v) == .string);
    const fasl_path = try heap_mod.stringUtf8Alloc(testing.allocator, fasl_v);
    defer testing.allocator.free(fasl_path);
    try testing.expect(std.mem.endsWith(u8, fasl_path, "cf.zfasl"));

    const seen_p = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr("(namestring seen-compile-pathname)"));
    defer testing.allocator.free(seen_p);
    try testing.expect(std.mem.endsWith(u8, seen_p, path));
    const seen_t = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr("(namestring seen-compile-truename)"));
    defer testing.allocator.free(seen_t);
    try testing.expect(std.mem.endsWith(u8, seen_t, "/cf.lisp"));
    try testing.expect(seen_t.len > 0 and seen_t[0] == '/');
    try testing.expect((try fx.evalStr("*compile-file-pathname*")).equalsRaw(value.NIL));
    try testing.expect((try fx.evalStr("*compile-file-truename*")).equalsRaw(value.NIL));

    const load_form = try std.fmt.allocPrint(testing.allocator, "(load \"{s}\")", .{fasl_path});
    defer testing.allocator.free(load_form);
    _ = try fx.evalStr(load_form);
    const marker = try fx.evalStr("loaded-marker");
    try testing.expectEqual(@as(i64, 99), marker.toFixnum());
    const seen_lp = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr("(namestring seen-load-pathname)"));
    defer testing.allocator.free(seen_lp);
    try testing.expectEqualStrings(fasl_path, seen_lp);
    try testing.expect((try fx.evalStr("*load-pathname*")).equalsRaw(value.NIL));
    try testing.expect((try fx.evalStr("*load-truename*")).equalsRaw(value.NIL));
}

test "compile-file argument errors" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    try testing.expect((try fx.evalStr("(handler-case (compile-file) (program-error () t))")).equalsRaw(value.T));
    try testing.expect((try fx.evalStr("(handler-case (compile-file 5) (type-error () t))")).equalsRaw(value.T));
    try testing.expect((try fx.evalStr("(handler-case (compile-file \"no-such-file.lisp\") (file-error () t))")).equalsRaw(value.T));
}

test "compile-file accepts a pathname and names the fasl after the source" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "rt.lsp", .data = "(setq compiled-marker 5)" });
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/rt.lsp", .{tmp.sub_path});
    defer testing.allocator.free(path);

    const src = try std.fmt.allocPrint(testing.allocator, "(namestring (compile-file (pathname \"{s}\")))", .{path});
    defer testing.allocator.free(src);
    const fasl_v = try fx.evalStr(src);
    const rt_path = try heap_mod.stringUtf8Alloc(testing.allocator, fasl_v);
    defer testing.allocator.free(rt_path);
    try testing.expect(std.mem.endsWith(u8, rt_path, "/rt.zfasl"));
}

test "a fasl of shared subforms reads back in full" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "shared.lisp",
        .data =
        \\(defmacro twice (form) (list 'list form form))
        \\(setq shared-marker (twice (+ 1 2)))
        ,
    });
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/shared.lisp", .{tmp.sub_path});
    defer testing.allocator.free(path);

    const compile_form = try std.fmt.allocPrint(testing.allocator, "(namestring (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(compile_form);
    const fasl_v = try fx.evalStr(compile_form);

    const load_form = try std.fmt.allocPrint(
        testing.allocator,
        "(load \"{s}\")",
        .{try heap_mod.stringUtf8Alloc(fx.arena.allocator(), fasl_v)},
    );
    defer testing.allocator.free(load_form);
    _ = try fx.evalStr(load_form);
    try testing.expect((try fx.evalStr("(equal shared-marker '(3 3))")).equalsRaw(value.T));
}

test "a compiled file's closures share a binding they all assign" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "closures.lisp",
        .data =
        \\(let ((x 0))
        \\  (defun file-get-x () x)
        \\  (defun file-inc-x () (incf x)))
        ,
    });
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/closures.lisp", .{tmp.sub_path});
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(testing.allocator, "(load (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(form);
    _ = try fx.evalStr(form);

    _ = try fx.evalStr("(file-inc-x)");
    _ = try fx.evalStr("(file-inc-x)");
    try testing.expectEqual(@as(i64, 2), (try fx.evalStr("(file-get-x)")).toFixnum());
    try testing.expect((try fx.evalStr("(listp (cl::%function-constants #'file-get-x))")).equalsRaw(value.T));
}

// --- binary fasls ---

const cross_source = @embedFile("../fasl/cross.lisp");
const cross_fixtures = [_][]const u8{
    @embedFile("../fasl/cross-aarch64.zfasl"),
    @embedFile("../fasl/cross-x86_64.zfasl"),
};

/// The results `tests/fasl/cross.lisp` gives once loaded, as one form
/// that is T when every one is right.
const cross_checks =
    \\(and (equalp (cross-literals)
    \\             '(1 -7 123456789012345678901234567890 -98765432109876543210 3/4 #c(1 2)
    \\               1.5 2.25d0 #\a #\λ "strings with λ" :keyword cross-symbol
    \\               (nested (list . dotted)) #(1 "two" three) #*1011 #(1 2 255)))
    \\     (equal (subseq (cross-literals) 0 14)
    \\            '(1 -7 123456789012345678901234567890 -98765432109876543210 3/4 #c(1 2)
    \\              1.5 2.25d0 #\a #\λ "strings with λ" :keyword cross-symbol
    \\              (nested (list . dotted))))
    \\     (equal (cross-arguments 1) '(1 10 nil 2))
    \\     (equal (cross-arguments 1 2 :c 5 :d 6) '(1 2 (:c 5 :d 6) 5))
    \\     (progn (cross-bump) (cross-bump) (eql (cross-count) 2))
    \\     (eql (cross-exits '(1 -2 3)) -2)
    \\     (eq (cross-exits '(1 2)) :thrown)
    \\     (eql *cross-loaded* 101)
    \\     (compiled-function-p #'cross-literals))
;

/// Write `bytes` to `name` in `tmp` and give back the path `load` reads
/// it by.
fn writeTemp(tmp: *std.testing.TmpDir, name: []const u8, bytes: []const u8) ![]u8 {
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = bytes });
    return std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/{s}", .{ tmp.sub_path, name });
}

fn loadForm(path: []const u8) ![]u8 {
    return std.fmt.allocPrint(testing.allocator, "(load \"{s}\")", .{path});
}

test "a form reads with the float format the forms before it in the file set" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "float-format.lisp",
        \\(eval-when (:compile-toplevel :load-toplevel :execute)
        \\  (setq *read-default-float-format* 'double-float))
        \\(setq float-format-marker (type-of 1.5))
    );
    defer testing.allocator.free(path);

    const load_form = try std.fmt.allocPrint(testing.allocator, "(let ((*read-default-float-format* 'single-float)) (load \"{s}\") float-format-marker)", .{path});
    defer testing.allocator.free(load_form);
    try testing.expect((try fx.evalStr(load_form)).equalsRaw(try fx.evalStr("'double-float")));

    _ = try fx.evalStr("(setq float-format-marker nil)");
    const compile_form = try std.fmt.allocPrint(testing.allocator, "(let ((*read-default-float-format* 'single-float)) (load (compile-file \"{s}\")) float-format-marker)", .{path});
    defer testing.allocator.free(compile_form);
    try testing.expect((try fx.evalStr(compile_form)).equalsRaw(try fx.evalStr("'double-float")));
}

test "a compiled file's forms are read in the package its in-package names" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "in-package.lisp",
        \\(defpackage "COMPILE-FILE-PACKAGE" (:use "COMMON-LISP"))
        \\(in-package "COMPILE-FILE-PACKAGE")
        \\(defun package-marker () (package-name (symbol-package 'package-marker)))
    );
    defer testing.allocator.free(path);

    const form = try std.fmt.allocPrint(testing.allocator, "(progn (load (compile-file \"{s}\")) (equal (list (package-name *package*) (funcall (find-symbol \"PACKAGE-MARKER\" \"COMPILE-FILE-PACKAGE\"))) '(\"COMMON-LISP-USER\" \"COMPILE-FILE-PACKAGE\")))", .{path});
    defer testing.allocator.free(form);
    try testing.expect((try fx.evalStr(form)).equalsRaw(value.T));
}

test "a binary fasl gives back what its source defines" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "cross.lisp", cross_source);
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(testing.allocator, "(namestring (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(form);
    const fasl_path = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr(form));
    defer testing.allocator.free(fasl_path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, fasl_path, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.startsWith(u8, bytes, "ZISPFASL"));

    const load = try loadForm(fasl_path);
    defer testing.allocator.free(load);
    _ = try fx.evalStr(load);
    try testing.expect((try fx.evalStr(cross_checks)).equalsRaw(value.T));
}

test "a compiled call to a setf function reaches the function after loading" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "setf-call.lisp",
        \\(defun store-first (list new) (setf (first-cell list) new) list)
    );
    defer testing.allocator.free(path);
    _ = try fx.evalStr("(defun first-cell (list) (car list))");
    _ = try fx.evalStr("(defun (setf first-cell) (new list) (rplaca list new) new)");
    const form = try std.fmt.allocPrint(testing.allocator, "(load (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(form);
    _ = try fx.evalStr(form);
    try testing.expect((try fx.evalStr("(equal (store-first (list 1 2) 9) '(9 2))")).equalsRaw(value.T));
}

test "the same source compiles to the bytes the aarch64 and x86_64 fixtures hold" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "cross.lisp", cross_source);
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(testing.allocator, "(namestring (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(form);
    const fasl_path = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr(form));
    defer testing.allocator.free(fasl_path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, fasl_path, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    for (cross_fixtures) |fixture| try testing.expectEqualSlices(u8, fixture, bytes);
}

test "a fasl written on aarch64 and one written on x86_64 both load here" {
    for (cross_fixtures, 0..) |fixture, i| {
        const fx = try newFx();
        defer fx.deinit(testing.allocator);
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        const path = try writeTemp(&tmp, if (i == 0) "aarch64.zfasl" else "x86_64.zfasl", fixture);
        defer testing.allocator.free(path);
        const load = try loadForm(path);
        defer testing.allocator.free(load);
        _ = try fx.evalStr(load);
        try testing.expect((try fx.evalStr(cross_checks)).equalsRaw(value.T));
    }
}

fn expectVersionError(bytes: []const u8) !void {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "future.zfasl", bytes);
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(
        testing.allocator,
        "(handler-case (progn (load \"{s}\") :loaded) (ext:fasl-version-error () :refused))",
        .{path},
    );
    defer testing.allocator.free(form);
    const got = try fx.evalStr(form);
    try testing.expectEqualStrings("REFUSED", symbol_mod.symbol(got).name);
    try testing.expect((try fx.evalStr("(boundp '*cross-loaded*)")).equalsRaw(value.NIL));
}

test "a fasl of a later major version signals fasl-version-error before anything runs" {
    var bytes = try testing.allocator.dupe(u8, cross_fixtures[0]);
    defer testing.allocator.free(bytes);
    std.mem.writeInt(u16, bytes[12..14], std.mem.readInt(u16, bytes[12..14], .little) + 1, .little);
    try expectVersionError(bytes);
}

test "a fasl of another instruction set signals fasl-version-error" {
    var bytes = try testing.allocator.dupe(u8, cross_fixtures[0]);
    defer testing.allocator.free(bytes);
    std.mem.writeInt(u32, bytes[16..20], std.mem.readInt(u32, bytes[16..20], .little) ^ 1, .little);
    try expectVersionError(bytes);
}

test "a fasl of a later minor version loads" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var bytes = try testing.allocator.dupe(u8, cross_fixtures[0]);
    defer testing.allocator.free(bytes);
    std.mem.writeInt(u16, bytes[14..16], std.mem.readInt(u16, bytes[14..16], .little) + 1, .little);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "minor.zfasl", bytes);
    defer testing.allocator.free(path);
    const load = try loadForm(path);
    defer testing.allocator.free(load);
    _ = try fx.evalStr(load);
    try testing.expect((try fx.evalStr(cross_checks)).equalsRaw(value.T));
}

test "a big-endian fasl is read with its bytes swapped" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "cross.lisp", cross_source);
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(
        testing.allocator,
        "(let ((cl::*%fasl-big-endian* t)) (namestring (compile-file \"{s}\")))",
        .{path},
    );
    defer testing.allocator.free(form);
    const fasl_path = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr(form));
    defer testing.allocator.free(fasl_path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, fasl_path, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    try testing.expectEqual(@as(u8, 2), bytes[8]);
    const load = try loadForm(fasl_path);
    defer testing.allocator.free(load);
    _ = try fx.evalStr(load);
    try testing.expect((try fx.evalStr(cross_checks)).equalsRaw(value.T));
}

test "a literal the binary format has no tag for makes a text fasl" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "table.lisp",
        \\(defun table-literal () #.(let ((h (make-hash-table))) (setf (gethash 1 h) :one) h))
    );
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(testing.allocator, "(namestring (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(form);
    const fasl_path = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr(form));
    defer testing.allocator.free(fasl_path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, fasl_path, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.startsWith(u8, bytes, ";; zisp fasl"));
}

test "a base string literal makes a text fasl" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "base.lisp",
        \\(defun base-literal () #.(coerce "ab" 'base-string))
    );
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(testing.allocator, "(namestring (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(form);
    const fasl_path = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr(form));
    defer testing.allocator.free(fasl_path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, fasl_path, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.startsWith(u8, bytes, ";; zisp fasl"));
}

test "a vector literal of element type nil makes a text fasl that loads it back" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try writeTemp(&tmp, "nil-vector.lisp",
        \\(defun nil-vector-literal () #.(make-array 0 :element-type nil))
    );
    defer testing.allocator.free(path);
    const form = try std.fmt.allocPrint(testing.allocator, "(namestring (compile-file \"{s}\"))", .{path});
    defer testing.allocator.free(form);
    const fasl_path = try heap_mod.stringUtf8Alloc(testing.allocator, try fx.evalStr(form));
    defer testing.allocator.free(fasl_path);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, fasl_path, testing.allocator, .unlimited);
    defer testing.allocator.free(bytes);
    try testing.expect(std.mem.startsWith(u8, bytes, ";; zisp fasl"));
    const load = try loadForm(fasl_path);
    defer testing.allocator.free(load);
    _ = try fx.evalStr(load);
    try testing.expect((try fx.evalStr("(null (array-element-type (nil-vector-literal)))")).equalsRaw(value.T));
}

test "loading a name with no type compiles the source when it is newer than its fasl" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source = try writeTemp(&tmp, "versioned.lisp", "(defparameter *versioned* 1)");
    defer testing.allocator.free(source);
    const stem = source[0 .. source.len - ".lisp".len];
    const load = try loadForm(stem);
    defer testing.allocator.free(load);

    // No fasl yet: one is written, and it is what gets loaded.
    _ = try fx.evalStr(load);
    try testing.expectEqual(@as(i64, 1), (try fx.evalStr("*versioned*")).toFixnum());
    const fasl = try tmp.dir.readFileAlloc(std.testing.io, "versioned.zfasl", testing.allocator, .unlimited);
    defer testing.allocator.free(fasl);
    try testing.expect(std.mem.startsWith(u8, fasl, "ZISPFASL"));

    // A fasl newer than its source is loaded as it is.
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "versioned.lisp", .data = "(defparameter *versioned* 2)" });
    const fasl_stat = try tmp.dir.statFile(std.testing.io, "versioned.zfasl", .{});
    try tmp.dir.setTimestamps(std.testing.io, "versioned.lisp", .{
        .modify_timestamp = .{ .new = .{ .nanoseconds = fasl_stat.mtime.nanoseconds - std.time.ns_per_s } },
    });
    _ = try fx.evalStr(load);
    try testing.expectEqual(@as(i64, 1), (try fx.evalStr("*versioned*")).toFixnum());

    // A source newer than its fasl is compiled again first.
    try tmp.dir.setTimestamps(std.testing.io, "versioned.lisp", .{
        .modify_timestamp = .{ .new = .{ .nanoseconds = fasl_stat.mtime.nanoseconds + std.time.ns_per_s } },
    });
    _ = try fx.evalStr(load);
    try testing.expectEqual(@as(i64, 2), (try fx.evalStr("*versioned*")).toFixnum());
}

// --- disassemble ---

test "disassemble lists a function compiled with debug 3 as the golden file does" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try zisp.builtins.system.loadPath(&fx.ev, "tests/disassemble-golden/sample.lisp");
    fx.aw.clearRetainingCapacity();
    _ = try fx.evalStr("(disassemble 'golden-sample)");
    try testing.expectEqualStrings(@embedFile("../disassemble-golden/sample.expected"), fx.aw.written());
}

test "disassemble lists a typed loop with fixnum instructions as the golden file does" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try zisp.builtins.system.loadPath(&fx.ev, "tests/disassemble-golden/sum-below.lisp");
    fx.aw.clearRetainingCapacity();
    _ = try fx.evalStr("(disassemble 'sum-below)");
    try testing.expectEqualStrings(@embedFile("../disassemble-golden/sum-below.expected"), fx.aw.written());
}

/// Whether `form`, with `{s}` replaced by the path of a file holding
/// `data`, evaluates to t.
fn expectTrueWithFile(data: []const u8, comptime form: []const u8) !void {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "file.lisp", .data = data });
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/file.lisp", .{tmp.sub_path});
    defer testing.allocator.free(path);
    const source = try std.mem.replaceOwned(u8, testing.allocator, form, "{s}", path);
    defer testing.allocator.free(source);
    try testing.expect((try fx.evalStr(source)).equalsRaw(value.T));
}

test "compile-file returns the fasl truename and no warnings or failure" {
    try expectTrueWithFile("(defun clean () 1)",
        \\(multiple-value-bind (fasl warnings-p failure-p) (compile-file "{s}")
        \\  (and (equal fasl (truename fasl)) (null warnings-p) (null failure-p)))
    );
}

test "compile-file reports a style warning as a warning but not a failure" {
    try expectTrueWithFile("(eval-when (:compile-toplevel) (warn 'style-warning))",
        \\(multiple-value-bind (fasl warnings-p failure-p)
        \\    (let ((*error-output* (make-broadcast-stream))) (compile-file "{s}"))
        \\  (declare (ignore fasl))
        \\  (and warnings-p (null failure-p)))
    );
}

test "compile-file reports a warning as a failure" {
    try expectTrueWithFile("(eval-when (:compile-toplevel) (warn \"compile-time warning\"))",
        \\(multiple-value-bind (fasl warnings-p failure-p)
        \\    (let ((*error-output* (make-broadcast-stream))) (compile-file "{s}"))
        \\  (declare (ignore fasl))
        \\  (and warnings-p failure-p t))
    );
}

test "compile-file writes the fasl to the output file" {
    try expectTrueWithFile("(defun output-file-function () :written)",
        \\(let ((fasl (compile-file "{s}" :output-file "other.out")))
        \\  (and (string= (file-namestring fasl) "other.out")
        \\       (load fasl)
        \\       (eq (output-file-function) :written)))
    );
}

test "compile-file announces the file it compiles when verbose" {
    try expectTrueWithFile("(defun verbose-function () 1)",
        \\(let ((output (with-output-to-string (*standard-output*) (compile-file "{s}" :verbose t))))
        \\  (and (search "; Compiling" output) t))
    );
}

test "compile-file keeps the version of a pathname literal" {
    try expectTrueWithFile("(defun versioned-pathname () '#.(make-pathname :name \"a\" :version :newest))",
        \\(progn
        \\  (load (compile-file "{s}"))
        \\  (eq (pathname-version (versioned-pathname)) :newest))
    );
}

test "compile-file-pathname merges the output file with the fasl name" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expect((try fx.evalStr(
        \\(equal (namestring (compile-file-pathname "dir/source.lisp" :output-file "other.out"))
        \\       "dir/other.out")
    )).equalsRaw(value.T));
}

test "load announces the file it loads when verbose" {
    try expectTrueWithFile("(defun loaded-verbosely () 1)",
        \\(let ((output (with-output-to-string (*standard-output*) (load "{s}" :verbose t))))
        \\  (and (search "; Loading" output) t))
    );
}

test "load prints the value of each form when print is true" {
    try expectTrueWithFile("(+ 40 2)",
        \\(let ((output (with-output-to-string (*standard-output*) (load "{s}" :print t))))
        \\  (and (search "42" output) t))
    );
}

test "load binds the load pathname to a pathname" {
    try expectTrueWithFile("(setq seen-load-pathname *load-pathname*)",
        \\(progn
        \\  (load "{s}")
        \\  (equal seen-load-pathname (merge-pathnames "{s}")))
    );
}

test "load reads the forms of a stream" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expect((try fx.evalStr(
        \\(let ((output (with-output-to-string (*standard-output*)
        \\                (with-input-from-string (stream "(defun from-stream () :read) (+ 1 2)")
        \\                  (load stream :verbose t :print t)))))
        \\  (and (search "; Loading" output) (search "3" output) (eq (from-stream) :read)))
    )).equalsRaw(value.T));
}

test "load keeps the package and readtable a stream changes" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expect((try fx.evalStr(
        \\(let ((before *package*))
        \\  (with-input-from-string (stream "(in-package :keyword)")
        \\    (load stream))
        \\  (eq *package* before))
    )).equalsRaw(value.T));
}

test "the load natives check their arguments" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expect((try fx.evalStr(
        \\(flet ((type-error-p (thunk) (handler-case (progn (funcall thunk) nil) (type-error () t)))
        \\       (program-error-p (thunk) (handler-case (progn (funcall thunk) nil) (program-error () t))))
        \\  (and (type-error-p (lambda () (cl::%load-file 5 nil)))
        \\       (program-error-p (lambda () (cl::%load-file "x")))
        \\       (type-error-p (lambda () (cl::%resolve-load-path 5)))
        \\       (program-error-p (lambda () (cl::%resolve-load-path)))
        \\       (type-error-p (lambda () (cl::%compile-file "x" 5)))
        \\       (program-error-p (lambda () (cl::%compile-file "x")))))
    )).equalsRaw(value.T));
}

test "load-file signals a file error for a missing file" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expect((try fx.evalStr("(handler-case (cl::%load-file \"no-such-file.lisp\" nil) (file-error () t))")).equalsRaw(value.T));
}

test "resolve-load-path is nil for a missing file" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expect((try fx.evalStr("(cl::%resolve-load-path \"no-such-file.lisp\")")).equalsRaw(value.NIL));
}

test "the load natives fail without io" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    fx.ev.io = null;
    try testing.expectError(Error.FileError, fx.evalStr("(cl::%load-file \"x.lisp\" nil)"));
    try testing.expectError(Error.FileError, fx.evalStr("(cl::%resolve-load-path \"x.lisp\")"));
    try testing.expectError(Error.FileError, fx.evalStr("(cl::%compile-file \"x.lisp\" \"x.zfasl\")"));
}

test "load defines functions in the null lexical environment" {
    try expectTrueWithFile("(defun loaded-in-null-environment () 1)",
        \\(progn
        \\  (let ((*package* *package*)) (load "{s}"))
        \\  (cl::%bytecode-function-p (cl::%compile-function #'loaded-in-null-environment)))
    );
}

test "compile-file defines compile-time functions in the null lexical environment" {
    try expectTrueWithFile("(eval-when (:compile-toplevel) (defun compiled-in-null-environment () 1))",
        \\(progn
        \\  (compile-file "{s}")
        \\  (cl::%bytecode-function-p (cl::%compile-function #'compiled-in-null-environment)))
    );
}

test "compile-file-pathname keeps the directory the output file names" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expect((try fx.evalStr(
        \\(equal (namestring (compile-file-pathname "dir/source.lisp" :output-file "out/other"))
        \\       "out/other.zfasl")
    )).equalsRaw(value.T));
}
