//! Array builtins: construction options, subscript access, introspection,
//! the fill-pointer operations, and adjustment.

const std = @import("std");
const testing = std.testing;
const zisp = @import("zisp");
const value = zisp.value;
const heap_mod = zisp.heap;
const symbol_mod = zisp.symbol;
const Evaluator = zisp.eval.Evaluator;
const Error = zisp.eval.eval.Error;
const Value = value.Value;

const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    interner: symbol_mod.Interner,
    heap: zisp.Heap,
    ev: Evaluator,

    fn init(allocator: std.mem.Allocator) !*Fixture {
        const fx = try allocator.create(Fixture);
        fx.* = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .interner = try symbol_mod.Interner.init(allocator),
            .heap = undefined,
            .ev = undefined,
        };
        try symbol_mod.initStandardSymbols(&fx.interner);
        fx.heap = zisp.Heap.init(fx.arena.allocator());
        fx.ev = Evaluator.init(allocator, &fx.heap, &fx.interner);
        try zisp.eval.registerStandardSpecialForms(&fx.ev);
        try zisp.builtins.registerStandard(&fx.ev);
        return fx;
    }

    fn deinit(self: *Fixture, allocator: std.mem.Allocator) void {
        self.ev.deinit();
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

    fn expectT(self: *Fixture, src: []const u8) !void {
        try testing.expect((try self.evalStr(src)).equalsRaw(value.T));
    }

    fn expectNil(self: *Fixture, src: []const u8) !void {
        try testing.expect((try self.evalStr(src)).equalsRaw(value.NIL));
    }

    fn expectFix(self: *Fixture, src: []const u8, expected: i64) !void {
        try testing.expectEqual(expected, (try self.evalStr(src)).toFixnum());
    }

    fn expectText(self: *Fixture, src: []const u8, expected: []const u8) !void {
        const v = try self.evalStr(src);
        try testing.expect(heap_mod.isString(v));
        const text = try heap_mod.stringUtf8Alloc(testing.allocator, v);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(expected, text);
    }

    fn expectErr(self: *Fixture, err: Error, src: []const u8) !void {
        try testing.expectError(err, self.evalStr(src));
    }
};

fn newFx() !*Fixture {
    return Fixture.init(testing.allocator);
}

// --- construction ---

test "vector builds a simple vector of its arguments" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(equal (concatenate 'list (vector 1 2)) '(1 2))");
    try fx.expectFix("(length (vector))", 0);
    try fx.expectT("(simple-vector-p (vector 1))");
}

test "make-array takes a size or a dimension list" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix("(array-total-size (make-array 3))", 3);
    try fx.expectFix("(array-total-size (make-array '(2 3)))", 6);
    try fx.expectFix("(array-rank (make-array '()))", 0);
    try fx.expectFix("(array-total-size (make-array '()))", 1);
}

test "make-array rejects a malformed dimension specifier" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.WrongArgCount, "(make-array)");
    try fx.expectErr(Error.TypeError, "(make-array -1)");
    try fx.expectErr(Error.TypeError, "(make-array '(2 . 3))");
    try fx.expectErr(Error.TypeError, "(make-array '(-1))");
    try fx.expectErr(Error.TypeError, "(make-array \"x\")");
}

test "make-array rejects a malformed option list" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.WrongArgCount, "(make-array 1 :adjustable)");
    try fx.expectErr(Error.ProgramError, "(make-array 1 :frobnicate t)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :displaced-to (make-array 1) :displaced-index-offset -1)");
}

test "an unrecognized element type falls back to T" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(eq (array-element-type (make-array 1 :element-type 'fixnum)) t)");
    try fx.expectT("(eq (array-element-type (make-array 1 :element-type '(signed-byte 8))) t)");
    try fx.expectT("(eq (array-element-type (make-array 1 :element-type 7)) t)");
    try fx.expectT("(eq (array-element-type (make-array 1 :element-type t)) t)");
    try fx.expectT("(eq (array-element-type (make-array 1 :element-type '(unsigned-byte))) t)");
}

test "an unsigned-byte 1 element type is a bit array" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(bit-vector-p (make-array 1 :element-type '(unsigned-byte 1)))");
}

test "a multi-dimensional character array is not a string" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectNil("(stringp (make-array '(2 2) :element-type 'character))");
    try fx.expectT("(eq (array-element-type (make-array '(2 2) :element-type 'character)) 'character)");
    try fx.expectT("(typep (aref (make-array '(2 2) :element-type 'character) 0 0) 'character)");
}

test ":initial-element is checked against the element type" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type 'bit :initial-element 2)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type 'bit :initial-element 'x)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type '(unsigned-byte 8) :initial-element 300)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type '(unsigned-byte 8) :initial-element 'x)");
    try fx.expectErr(Error.TypeError, "(make-array '(1 1) :element-type 'character :initial-element 7)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type 'character :initial-element 7)");
}

test ":initial-contents reads from any sequence kind" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(equal (concatenate 'list (make-array 2 :initial-contents '(1 2))) '(1 2))");
    try fx.expectT("(equal (concatenate 'list (make-array 2 :initial-contents #(1 2))) '(1 2))");
    try fx.expectT("(equal (concatenate 'list (make-array 2 :initial-contents \"ab\")) '(#\\a #\\b))");
    try fx.expectText("(make-array 2 :element-type 'character :initial-contents \"ab\")", "ab");
}

test ":initial-contents must match the dimensions" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.TypeError, "(make-array 3 :initial-contents '(1 2))");
    try fx.expectErr(Error.TypeError, "(make-array '(2 2) :initial-contents '((1 2) (3)))");
    try fx.expectErr(Error.TypeError, "(make-array 2 :initial-contents '(1 . 2))");
    try fx.expectErr(Error.TypeError, "(make-array 2 :initial-contents 7)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type 'character :initial-contents '(7))");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type 'bit :initial-contents '(2))");
}

test "an initializer and displacement cannot be combined" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.ProgramError, "(make-array 1 :initial-element 0 :initial-contents '(1))");
    try fx.expectErr(Error.ProgramError, "(make-array 1 :displaced-to (make-array 1) :initial-element 0)");
    try fx.expectErr(Error.ProgramError, "(make-array 1 :displaced-to (make-array 1) :initial-contents '(1))");
}

test "displacement is bounds-checked against its target" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.TypeError, "(make-array 3 :displaced-to (make-array 2))");
    try fx.expectErr(Error.TypeError, "(make-array 2 :displaced-to (make-array 4) :displaced-index-offset 3)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :displaced-to 7)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type 'character :displaced-to (make-array 1))");
}

test "displacement chains through to the array that owns the storage" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT(
        \\(let* ((base (make-array 4 :initial-contents '(1 2 3 4)))
        \\       (mid (make-array 3 :displaced-to base :displaced-index-offset 1))
        \\       (top (make-array 2 :displaced-to mid :displaced-index-offset 1)))
        \\  (setf (aref top 0) 9)
        \\  (equal (concatenate 'list base) '(1 2 9 4)))
    );
}

test ":fill-pointer accepts t or an index in range" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix("(fill-pointer (make-array 3 :fill-pointer t))", 3);
    try fx.expectFix("(fill-pointer (make-array 3 :fill-pointer 2))", 2);
    try fx.expectErr(Error.TypeError, "(make-array 2 :fill-pointer 3)");
    try fx.expectErr(Error.TypeError, "(make-array 2 :fill-pointer -1)");
    try fx.expectErr(Error.TypeError, "(make-array 2 :fill-pointer \"x\")");
    try fx.expectErr(Error.TypeError, "(make-array '(2 2) :fill-pointer 1)");
}

test ":fill-pointer nil makes an array with no fill pointer" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectNil("(array-has-fill-pointer-p (make-array 3 :fill-pointer nil))");
    try fx.expectFix("(array-rank (make-array '(2 2) :fill-pointer nil))", 2);
}

// --- element access ---

test "aref indexes by subscript and row-major-aref by offset" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix("(aref (make-array '(2 3) :initial-contents '((1 2 3) (4 5 6))) 1 2)", 6);
    try fx.expectFix("(row-major-aref (make-array '(2 3) :initial-contents '((1 2 3) (4 5 6))) 4)", 5);
    try fx.expectT("(typep (aref \"abc\" 1) 'character)");
    try fx.expectT("(typep (row-major-aref \"abc\" 1) 'character)");
}

test "aref reaches past a fill pointer" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix("(aref (make-array 3 :fill-pointer 1 :initial-contents '(1 2 3)) 2)", 3);
    try fx.expectT(
        "(eq (aref (make-array 3 :element-type 'character :fill-pointer 1 " ++
            ":initial-contents \"abc\") 2) #\\c)",
    );
}

test "aref checks its subscripts" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.WrongArgCount, "(aref)");
    try fx.expectErr(Error.TypeError, "(aref 7 0)");
    try fx.expectErr(Error.ProgramError, "(aref (make-array '(2 2)) 0)");
    try fx.expectErr(Error.ProgramError, "(aref \"abc\" 0 0)");
    try fx.expectErr(Error.TypeError, "(aref (make-array 2) 2)");
    try fx.expectErr(Error.TypeError, "(aref (make-array 2) -1)");
    try fx.expectErr(Error.TypeError, "(aref (make-array 2) 'x)");
    try fx.expectErr(Error.TypeError, "(aref \"abc\" 3)");
    try fx.expectErr(Error.TypeError, "(aref \"abc\" 'x)");
}

test "setf aref stores through subscripts and checks the element" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix(
        "(let ((a (make-array '(2 2) :initial-element 0))) (setf (aref a 1 1) 7) (aref a 1 1))",
        7,
    );
    try fx.expectText("(let ((s (make-string 2))) (setf (aref s 0) #\\z) s)", "z ");
    try fx.expectErr(Error.WrongArgCount, "(cl::%set-aref (make-array 1))");
    try fx.expectErr(Error.TypeError, "(cl::%set-aref 7 0 1)");
    try fx.expectErr(Error.TypeError, "(cl::%set-aref (make-string 1) 0 7)");
    try fx.expectErr(Error.TypeError, "(cl::%set-aref (make-array 1 :element-type 'bit) 0 5)");
}

test "row-major access is bounds-checked and type-checked" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.WrongArgCount, "(row-major-aref (make-array 1))");
    try fx.expectErr(Error.WrongArgCount, "(cl::%set-row-major-aref (make-array 1) 0)");
    try fx.expectErr(Error.TypeError, "(row-major-aref (make-array 1) 1)");
    try fx.expectErr(Error.TypeError, "(row-major-aref (make-array 1) 'x)");
    try fx.expectErr(Error.TypeError, "(row-major-aref 7 0)");
    try fx.expectErr(Error.TypeError, "(cl::%set-row-major-aref 7 0 1)");
    try fx.expectErr(Error.TypeError, "(cl::%set-row-major-aref (make-string 1) 0 7)");
    try fx.expectErr(Error.TypeError, "(cl::%set-row-major-aref (make-array 1 :element-type 'bit) 0 5)");
    try fx.expectErr(Error.TypeError, "(cl::%set-row-major-aref (make-array 1) 1 0)");
    try fx.expectText("(let ((s (make-string 1))) (cl::%set-row-major-aref s 0 #\\q) s)", "q");
}

// --- introspection ---

test "the array predicates cover strings, vectors and higher ranks" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(arrayp \"ab\")");
    try fx.expectT("(arrayp (make-array '(2 2)))");
    try fx.expectNil("(arrayp 7)");
    try fx.expectT("(vectorp \"ab\")");
    try fx.expectNil("(vectorp (make-array '(2 2)))");
    try fx.expectNil("(vectorp 7)");
    try fx.expectNil("(simple-vector-p \"ab\")");
    try fx.expectNil("(simple-vector-p (make-array 1 :adjustable t))");
    try fx.expectNil("(simple-vector-p (make-array 1 :fill-pointer 0))");
    try fx.expectNil("(simple-vector-p (make-array 1 :displaced-to (make-array 1)))");
    try fx.expectNil("(bit-vector-p \"ab\")");
    try fx.expectNil("(bit-vector-p (make-array '(2 2) :element-type 'bit))");
}

test "the array predicates take exactly one argument" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    for ([_][]const u8{
        "(arrayp)",                   "(vectorp)",
        "(simple-vector-p)",          "(bit-vector-p)",
        "(array-rank)",               "(array-dimensions)",
        "(array-total-size)",         "(array-element-type)",
        "(array-displacement)",       "(adjustable-array-p)",
        "(array-has-fill-pointer-p)", "(fill-pointer)",
        "(vector-pop)",
    }) |src| {
        try fx.expectErr(Error.WrongArgCount, src);
    }
}

test "rank, dimensions and total size read a string as a vector" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix("(array-rank \"abc\")", 1);
    try fx.expectT("(equal (array-dimensions \"abc\") '(3))");
    try fx.expectFix("(array-total-size \"abc\")", 3);
    try fx.expectFix("(array-dimension \"abc\" 0)", 3);
    try fx.expectT("(eq (array-element-type \"abc\") 'character)");
    try fx.expectNil("(array-displacement \"abc\")");
}

test "array-dimension checks its axis" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix("(array-dimension (make-array '(2 3)) 1)", 3);
    try fx.expectErr(Error.WrongArgCount, "(array-dimension (make-array 1))");
    try fx.expectErr(Error.TypeError, "(array-dimension (make-array '(2 3)) 2)");
    try fx.expectErr(Error.TypeError, "(array-dimension (make-array 1) -1)");
    try fx.expectErr(Error.TypeError, "(array-dimension (make-array 1) 'x)");
    try fx.expectErr(Error.TypeError, "(array-dimension \"abc\" 1)");
    try fx.expectErr(Error.TypeError, "(array-dimension 7 0)");
}

test "the adjustable and fill-pointer predicates read strings too" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectNil("(adjustable-array-p \"ab\")");
    try fx.expectT("(adjustable-array-p (make-array 1 :element-type 'character :adjustable t))");
    try fx.expectNil("(array-has-fill-pointer-p \"ab\")");
    try fx.expectT("(array-has-fill-pointer-p (make-array 1 :element-type 'character :fill-pointer 0))");
    try fx.expectErr(Error.TypeError, "(adjustable-array-p 7)");
    try fx.expectErr(Error.TypeError, "(array-has-fill-pointer-p 7)");
}

test "fill-pointer needs a vector that has one" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.TypeError, "(fill-pointer (make-array 2))");
    try fx.expectErr(Error.TypeError, "(fill-pointer \"ab\")");
    try fx.expectErr(Error.TypeError, "(cl::%set-fill-pointer (make-array 2) 1)");
    try fx.expectErr(Error.TypeError, "(cl::%set-fill-pointer \"ab\" 1)");
    try fx.expectErr(Error.WrongArgCount, "(cl::%set-fill-pointer (make-array 2))");
    try fx.expectErr(Error.TypeError, "(cl::%set-fill-pointer (make-array 2 :fill-pointer 0) 3)");
    try fx.expectFix(
        "(let ((s (make-array 3 :element-type 'character :fill-pointer 0))) " ++
            "(setf (fill-pointer s) 2) (length s))",
        2,
    );
}

// --- fill-pointer operations ---

test "vector-push and vector-pop move the fill pointer" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix("(let ((a (make-array 2 :fill-pointer 0))) (vector-push 'x a) (fill-pointer a))", 1);
    try fx.expectNil("(let ((a (make-array 1 :fill-pointer 1))) (vector-push 'x a))");
    try fx.expectT("(let ((a (make-array 1 :fill-pointer 0))) (vector-push 'x a) (eq (vector-pop a) 'x))");
    try fx.expectT(
        "(let ((s (make-array 2 :element-type 'character :fill-pointer 0))) " ++
            "(vector-push #\\a s) (eq (vector-pop s) #\\a))",
    );
}

test "the fill-pointer operations need a fill pointer" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.TypeError, "(vector-push 'x (make-array 2))");
    try fx.expectErr(Error.TypeError, "(vector-push 'x \"ab\")");
    try fx.expectErr(Error.TypeError, "(vector-push 'x (make-array '(2 2)))");
    try fx.expectErr(Error.TypeError, "(vector-push 'x 7)");
    try fx.expectErr(Error.WrongArgCount, "(vector-push 'x)");
    try fx.expectErr(Error.ProgramError, "(vector-pop (make-array 1 :fill-pointer 0))");
    try fx.expectErr(Error.TypeError, "(vector-push 5 (make-array 1 :element-type 'bit :fill-pointer 0))");
}

test "vector-push-extend grows the vector when it is full" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT(
        \\(let ((a (make-array 1 :fill-pointer 0)))
        \\  (vector-push-extend 'x a)
        \\  (vector-push-extend 'y a)
        \\  (equal (concatenate 'list a) '(x y)))
    );
    try fx.expectT(
        \\(let ((s (make-array 1 :element-type 'character :fill-pointer 0)))
        \\  (vector-push-extend #\a s)
        \\  (vector-push-extend #\b s)
        \\  (string= s "ab"))
    );
    try fx.expectFix(
        "(let ((a (make-array 1 :fill-pointer 1))) (vector-push-extend 'y a 10) (array-total-size a))",
        11,
    );
}

test "vector-push-extend checks its extension argument" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.WrongArgCount, "(vector-push-extend 'x)");
    try fx.expectErr(Error.WrongArgCount, "(vector-push-extend 'x (make-array 1 :fill-pointer 0) 1 2)");
    try fx.expectErr(Error.TypeError, "(vector-push-extend 'x (make-array 1 :fill-pointer 1) 0)");
    try fx.expectErr(Error.TypeError, "(vector-push-extend 'x (make-array 1 :fill-pointer 1) 'y)");
}

// --- adjust-array ---

test "adjust-array grows and shrinks an adjustable array in place" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT(
        \\(let ((a (make-array 2 :adjustable t :initial-contents '(1 2))))
        \\  (and (eq (adjust-array a 3) a)
        \\       (equal (concatenate 'list a) '(1 2 nil))))
    );
    try fx.expectT(
        \\(let ((a (make-array 3 :adjustable t :initial-contents '(1 2 3))))
        \\  (adjust-array a 2)
        \\  (equal (concatenate 'list a) '(1 2)))
    );
}

test "adjust-array accepts the make-array initializers" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT(
        \\(let ((a (make-array 2 :adjustable t)))
        \\  (adjust-array a 3 :initial-element 7)
        \\  (equal (concatenate 'list a) '(nil nil 7)))
    );
    try fx.expectT(
        \\(let ((a (make-array 2 :adjustable t)))
        \\  (adjust-array a 3 :initial-contents '(1 2 3))
        \\  (equal (concatenate 'list a) '(1 2 3)))
    );
    try fx.expectT(
        \\(let* ((target (make-array 3 :initial-contents '(1 2 3)))
        \\       (a (make-array 2 :adjustable t)))
        \\  (adjust-array a 2 :displaced-to target :displaced-index-offset 1)
        \\  (equal (concatenate 'list a) '(2 3)))
    );
    try fx.expectFix(
        "(let ((a (make-array 2 :adjustable t :fill-pointer 2))) (adjust-array a 4 :fill-pointer 3) (fill-pointer a))",
        3,
    );
}

test "adjust-array clamps a fill pointer that no longer fits" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix(
        "(let ((a (make-array 4 :adjustable t :fill-pointer 4))) (adjust-array a 2) (fill-pointer a))",
        2,
    );
}

test "adjust-array on a non-adjustable array returns a fresh one" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT(
        \\(let* ((a (make-array 2 :initial-contents '(1 2)))
        \\       (b (adjust-array a 3 :initial-contents '(7 8 9))))
        \\  (and (not (eq a b))
        \\       (equal (concatenate 'list b) '(7 8 9))
        \\       (equal (concatenate 'list a) '(1 2))))
    );
    try fx.expectT(
        \\(let* ((target (make-array 2 :initial-contents '(5 6)))
        \\       (a (make-array 2 :initial-contents '(1 2)))
        \\       (b (adjust-array a 2 :displaced-to target)))
        \\  (equal (concatenate 'list b) '(5 6)))
    );
}

test "adjust-array on a string honors adjustability" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectText(
        "(let ((s (make-array 2 :element-type 'character :adjustable t :initial-element #\\x))) " ++
            "(adjust-array s 4 :initial-element #\\y) s)",
        "xxyy",
    );
    try fx.expectText(
        "(let ((s (make-array 4 :element-type 'character :adjustable t :initial-element #\\x))) " ++
            "(adjust-array s 2) s)",
        "xx",
    );
    try fx.expectText("(adjust-array (make-string 2) 3)", "   ");
    try fx.expectFix(
        "(fill-pointer (let ((s (make-array 2 :element-type 'character :adjustable t " ++
            ":fill-pointer 2))) (adjust-array s 4 :fill-pointer 1) s))",
        1,
    );
}

test "adjust-array checks its arguments" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectErr(Error.WrongArgCount, "(adjust-array (make-array 1))");
    try fx.expectErr(Error.TypeError, "(adjust-array (make-array '(2 2)) 3)");
    try fx.expectErr(Error.TypeError, "(adjust-array \"ab\" '(2 2))");
    try fx.expectErr(Error.TypeError, "(adjust-array 7 3)");
    try fx.expectErr(Error.TypeError, "(adjust-array (make-array 1 :element-type 'bit :adjustable t) 2 :initial-element 5)");
    try fx.expectErr(Error.TypeError, "(adjust-array (make-array 1 :element-type 'bit :adjustable t) 2 :initial-contents '(0 5))");
    try fx.expectErr(Error.TypeError, "(adjust-array (make-array 2 :element-type 'character :adjustable t) 3 :initial-element 7)");
}

test "an array of each rank prints in the form the reader takes back" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectText("(prin1-to-string (make-array nil :initial-element 5))", "#0A5");
    try fx.expectText("(prin1-to-string (make-array nil))", "#0ANIL");
    try fx.expectText("(prin1-to-string (make-array '(2 2) :initial-contents '((1 2) (3 4))))", "#2A((1 2) (3 4))");
}

test "make-array takes the leftmost of a repeated key and honors allow-other-keys" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(equalp (make-array 2 :initial-element 'x :initial-element 'a) #(x x))");
    try fx.expectT("(equalp (make-array 2 :initial-element 'a :bad t :allow-other-keys t) #(a a))");
    try fx.expectT("(equalp (make-array 2 :allow-other-keys nil :initial-element 'a) #(a a))");
    try fx.expectErr(Error.ProgramError, "(make-array 2 :bad t :allow-other-keys nil :allow-other-keys t)");
}

test "an element type is upgraded before the array is made" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(equal (array-element-type (make-array 2 :element-type '(integer 0 (256)))) '(unsigned-byte 8))");
    try fx.expectT("(eq (array-element-type (make-array 2 :element-type '(integer 0 1))) 'bit)");
    try fx.expectT("(typep (make-array 2 :element-type '(integer 0 (256))) '(array (integer 0 (256))))");
}

test "a base-char vector is a base string that holds only base characters" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(eq (upgraded-array-element-type 'base-char) 'base-char)");
    try fx.expectT("(let ((s (make-array 2 :element-type 'base-char :initial-element #\\a))) (and (stringp s) (typep s 'simple-base-string) (eq (array-element-type s) 'base-char)))");
    try fx.expectT("(typep (make-array 2 :element-type 'base-char :fill-pointer 1) 'base-string)");
    try fx.expectNil("(typep (make-array 2 :element-type 'base-char :fill-pointer 1) 'simple-base-string)");
    try fx.expectNil("(typep \"ab\" 'base-string)");
    try fx.expectT("(typep (make-array 2 :element-type 'base-char) '(array base-char (2)))");
    try fx.expectNil("(typep \"ab\" '(array base-char (2)))");
    try fx.expectT("(typep (make-string 2 :element-type 'base-char) 'base-string)");
    try fx.expectNil("(typep (make-string 2 :element-type 'character) 'base-string)");
    try fx.expectT("(typep (coerce \"ab\" 'base-string) 'base-string)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type 'base-char :initial-element (code-char 955))");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type 'base-char :initial-contents (list (code-char 955)))");
    try fx.expectErr(Error.TypeError, "(setf (aref (make-array 1 :element-type 'base-char) 0) (code-char 955))");
    try fx.expectErr(Error.TypeError, "(setf (row-major-aref (make-array 1 :element-type 'base-char) 0) (code-char 955))");
    try fx.expectErr(Error.TypeError, "(setf (char (make-string 1 :element-type 'base-char) 0) (code-char 955))");
    try fx.expectErr(Error.TypeError, "(vector-push (code-char 955) (make-array 1 :element-type 'base-char :fill-pointer 0))");
    try fx.expectT("(char= (setf (char (make-string 1 :element-type 'base-char) 0) #\\b) #\\b)");
}

test "a multi-dimensional base-char array holds base characters" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(let ((a (make-array '(2 2) :element-type 'base-char))) (and (eq (array-element-type a) 'base-char) (char= (aref a 1 1) #\\space) (typep a '(array base-char (2 2)))))");
    try fx.expectErr(Error.TypeError, "(setf (aref (make-array '(2 2) :element-type 'base-char) 0 0) (code-char 955))");
}

test "an array of element type nil reports nil and holds no element" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(null (array-element-type (make-array '(2 3) :element-type nil)))");
    try fx.expectT("(typep (make-array 0 :element-type nil) '(vector nil 0))");
    try fx.expectNil("(typep (make-array 0) '(vector nil))");
    try fx.expectErr(Error.TypeError, "(setf (aref (make-array '(1 1) :element-type nil) 0 0) 1)");
}

test "a vector of element type nil is a string that holds no character" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(let ((s (make-array 3 :element-type nil))) (and (stringp s) (simple-string-p s) (null (array-element-type s)) (not (typep s 'base-string))))");
    try fx.expectT("(subtypep '(array nil (*)) 'string)");
    try fx.expectT("(equal (multiple-value-list (subtypep '(array nil (*)) 'base-string)) '(nil t))");
    try fx.expectNil("(typep (make-array 1 :element-type nil) '(vector character))");
    try fx.expectErr(Error.TypeError, "(setf (char (make-array 1 :element-type nil) 0) #\\a)");
    try fx.expectErr(Error.TypeError, "(make-array 1 :element-type nil :initial-element #\\a)");
    try fx.expectT("(null (array-element-type (copy-seq (make-array 0 :element-type nil))))");
    try fx.expectT("(null (array-element-type (make-array 1 :element-type nil :displaced-to (make-array 2 :element-type nil))))");
    try fx.expectT("(null (array-element-type (adjust-array (make-array 1 :element-type nil) 2)))");
}

test "an array type with an explicit empty dimension list is rank zero" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(typep (make-array '()) '(array * nil))");
    try fx.expectNil("(typep #(1 2) '(array * nil))");
    try fx.expectNil("(typep #(1 2) '(array nil))");
    try fx.expectT("(null (upgraded-array-element-type nil))");
}

test "the array accessors report the datum and type they wanted" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(handler-case (array-rank 3) (type-error (c) (and (eql (type-error-datum c) 3) (eq (type-error-expected-type c) 'array))))");
    try fx.expectT("(handler-case (fill-pointer #(1)) (type-error (c) (and (not (typep (type-error-datum c) (type-error-expected-type c))) (equalp (type-error-datum c) #(1)))))");
    try fx.expectT("(handler-case (fill-pointer \"a\") (type-error (c) (equal (type-error-datum c) \"a\")))");
    try fx.expectT("(handler-case (setf (fill-pointer \"a\") 0) (type-error (c) (equal (type-error-datum c) \"a\")))");
    try fx.expectT("(handler-case (setf (fill-pointer 3) 0) (type-error (c) (eql (type-error-datum c) 3)))");
    try fx.expectT("(handler-case (vector-push 1 \"a\") (type-error (c) (equal (type-error-datum c) \"a\")))");
    try fx.expectT("(handler-case (vector-pop 3) (type-error (c) (eql (type-error-datum c) 3)))");
}

test "adjust-array keeps each element at its subscripts" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT("(equalp (adjust-array (make-array '(2 3) :initial-contents '((1 2 3) (4 5 6))) '(3 2) :initial-element 0) #2a((1 2) (4 5) (0 0)))");
    try fx.expectT("(let ((a (make-array '(2 3) :adjustable t :initial-contents '((1 2 3) (4 5 6))))) (adjust-array a '(1 4) :initial-element 0) (equalp a #2a((1 2 3 0))))");
    try fx.expectT("(equalp (adjust-array (make-array '() :initial-element 7) '()) (make-array '() :initial-element 7))");
}

test "adjust-array keeps the fill pointer of a non-adjustable vector" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectFix("(fill-pointer (adjust-array (make-array 5 :fill-pointer 3) 4))", 3);
    try fx.expectFix("(fill-pointer (adjust-array (make-array 5 :fill-pointer 3) 2))", 2);
    try fx.expectFix("(fill-pointer (adjust-array (make-array 5 :fill-pointer 3) 4 :fill-pointer 1))", 1);
    try fx.expectText("(adjust-array (make-array 5 :element-type 'character :initial-contents \"abcde\" :fill-pointer 3) 4)", "abc");
    try fx.expectText("(adjust-array (make-array 5 :element-type 'base-char :initial-contents \"abcde\" :fill-pointer 3 :adjustable t) 2)", "ab");
}

test "a string displaced to an adjusted string sees its new contents" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectText(
        \\(let* ((a0 (make-array 7 :initial-contents "xabcdey" :element-type 'character))
        \\       (a1 (make-array 5 :displaced-to a0 :displaced-index-offset 1 :adjustable t :element-type 'character))
        \\       (a2 (make-array 4 :displaced-to a1 :displaced-index-offset 1 :element-type 'character)))
        \\  (adjust-array a1 5 :displaced-to a0 :displaced-index-offset 2 :element-type 'character)
        \\  (assert (equal (multiple-value-list (array-displacement a2)) (list a1 1)))
        \\  a2)
    , "cdey");
    try fx.expectText(
        \\(let* ((a1 (make-array 4 :initial-contents "abcd" :adjustable t :element-type 'character))
        \\       (a2 (make-array 2 :displaced-to a1 :displaced-index-offset 2 :element-type 'character)))
        \\  (adjust-array a1 4 :initial-contents "wxyz")
        \\  a2)
    , "yz");
}

test "vector-push-extend on a displaced vector keeps the elements it was displaced to" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectT(
        \\(let* ((a1 (make-array 4 :initial-contents '(1 2 3 4)))
        \\       (a2 (make-array 2 :displaced-to a1 :displaced-index-offset 1 :adjustable t :fill-pointer 2)))
        \\  (vector-push-extend 9 a2)
        \\  (and (equalp a2 #(2 3 9)) (equalp a1 #(1 2 3 4)) (null (array-displacement a2))))
    );
}
