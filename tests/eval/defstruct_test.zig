//! `defstruct`: the generated constructor, accessors, setf expanders,
//! predicate and copier, the option set that renames or suppresses each of
//! them, and the structure primitives underneath.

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
    aw: std.Io.Writer.Allocating,
    ev: Evaluator,

    fn init(allocator: std.mem.Allocator) !*Fixture {
        const fx = try allocator.create(Fixture);
        fx.* = .{
            .arena = std.heap.ArenaAllocator.init(allocator),
            .interner = try symbol_mod.Interner.init(allocator),
            .heap = undefined,
            .aw = std.Io.Writer.Allocating.init(allocator),
            .ev = undefined,
        };
        try symbol_mod.initStandardSymbols(&fx.interner);
        fx.heap = zisp.Heap.init(fx.arena.allocator());
        fx.ev = Evaluator.init(allocator, &fx.heap, &fx.interner);
        fx.ev.out = &fx.aw.writer;
        try zisp.eval.registerStandardSpecialForms(&fx.ev);
        try zisp.builtins.registerStandard(&fx.ev);
        return fx;
    }

    fn deinit(self: *Fixture, allocator: std.mem.Allocator) void {
        self.ev.deinit();
        self.aw.deinit();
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

    fn expectFix(self: *Fixture, src: []const u8, expected: i64) !void {
        try testing.expectEqual(expected, (try self.evalStr(src)).toFixnum());
    }

    fn expectT(self: *Fixture, src: []const u8) !void {
        try testing.expect((try self.evalStr(src)).equalsRaw(value.T));
    }

    fn expectNil(self: *Fixture, src: []const u8) !void {
        try testing.expect((try self.evalStr(src)).equalsRaw(value.NIL));
    }

    /// Evaluate `src` and return what `format nil "~S"` prints for it.
    fn printed(self: *Fixture, src: []const u8) ![]const u8 {
        const v = try self.evalStr(src);
        return heap_mod.stringUtf8Alloc(self.arena.allocator(), v);
    }
};

fn newFx() !*Fixture {
    return Fixture.init(testing.allocator);
}

const point = "(defstruct point x y)";

test "defstruct returns the structure name" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    const v = try fx.evalStr(point);
    try testing.expectEqualStrings("POINT", symbol_mod.name(v));
}

test "the constructor takes one keyword per slot" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr(point);
    try fx.expectFix("(point-x (make-point :x 3 :y 4))", 3);
    try fx.expectFix("(point-y (make-point :x 3 :y 4))", 4);
}

test "an omitted slot takes its initform, defaulting to nil" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct sized (width 10) height)");
    try fx.expectFix("(sized-width (make-sized))", 10);
    try fx.expectNil("(sized-height (make-sized))");
}

test "an initform is evaluated, not taken literally" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct computed (total (+ 2 3)))");
    try fx.expectFix("(computed-total (make-computed))", 5);
}

test "accessors are setf-able places" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr(point);
    try fx.expectFix("(let ((p (make-point :x 1 :y 2))) (setf (point-y p) 9) (point-y p))", 9);
}

test "incf works through a structure accessor" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr(point);
    try fx.expectFix("(let ((p (make-point :x 1 :y 2))) (incf (point-x p) 5) (point-x p))", 6);
}

test "the predicate accepts its own structures and rejects everything else" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr(point);
    _ = try fx.evalStr("(defstruct other a)");
    try fx.expectT("(point-p (make-point))");
    try fx.expectNil("(point-p (make-other))");
    try fx.expectNil("(point-p 5)");
    try fx.expectNil("(point-p '(point 1 2))");
}

test "the copier produces an independent structure" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr(point);
    try fx.expectFix(
        \\(let* ((p (make-point :x 1 :y 2)) (q (copy-point p)))
        \\  (setf (point-x q) 99)
        \\  (point-x p))
    , 1);
    try fx.expectFix("(point-y (copy-point (make-point :x 1 :y 2)))", 2);
}

test "typep recognizes the structure name and structure-object" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr(point);
    _ = try fx.evalStr("(defstruct other a)");
    try fx.expectT("(typep (make-point) 'point)");
    try fx.expectNil("(typep (make-other) 'point)");
    try fx.expectT("(typep (make-point) 'structure-object)");
    try fx.expectNil("(typep 5 'structure-object)");
}

test "conc-name nil names accessors after the slots themselves" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct (entry (:conc-name nil)) pend name)");
    try fx.expectFix("(pend (make-entry :pend 7))", 7);
    try fx.expectFix("(let ((e (make-entry))) (setf (name e) 4) (name e))", 4);
}

test "an explicit conc-name replaces the default prefix" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct (node (:conc-name n/)) left)");
    try fx.expectFix("(n/left (make-node :left 2))", 2);
}

test "constructor predicate and copier can be renamed" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr(
        \\(defstruct (cell (:constructor build-cell)
        \\                 (:predicate cellp)
        \\                 (:copier clone-cell))
        \\  slot)
    );
    try fx.expectT("(cellp (clone-cell (build-cell :slot 1)))");
    try fx.expectFix("(cell-slot (build-cell :slot 1))", 1);
}

test "constructor predicate and copier can be suppressed with nil" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr(
        \\(defstruct (quiet (:constructor nil) (:predicate nil) (:copier nil)) slot)
    );
    try testing.expectError(Error.UnboundFunction, fx.evalStr("(make-quiet)"));
    try testing.expectError(Error.UnboundFunction, fx.evalStr("(quiet-p 1)"));
    try testing.expectError(Error.UnboundFunction, fx.evalStr("(copy-quiet 1)"));
    // The accessor is still defined.
    try fx.expectNil("(quiet-slot (cl::%make-structure 'quiet nil))");
}

test "an unsupported defstruct option is an error" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expectError(Error.ProgramError, fx.evalStr("(defstruct (bad (:include point)) a)"));
    try testing.expectError(Error.ProgramError, fx.evalStr("(defstruct (bad (:alignment 8)) a)"));
}

test "a slotless structure is legal" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct empty)");
    try fx.expectT("(empty-p (make-empty))");
}

test "structures print with their slot names" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try zisp.builtins.registerSystem(&fx.ev);
    _ = try fx.evalStr(point);
    try testing.expectEqualStrings(
        "#S(POINT :X 1 :Y 2)",
        try fx.printed("(format nil \"~S\" (make-point :x 1 :y 2))"),
    );
}

test "a structure with no registered slot names still prints its values" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try zisp.builtins.registerSystem(&fx.ev);
    try testing.expectEqualStrings(
        "#S(RAW 1 2)",
        try fx.printed("(format nil \"~S\" (cl::%make-structure 'raw 1 2))"),
    );
}

test "structure primitives reject non-structures" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expectError(Error.TypeError, fx.evalStr("(cl::%structure-name 5)"));
    try testing.expectError(Error.TypeError, fx.evalStr("(cl::%structure-ref 5 0)"));
    try testing.expectError(Error.TypeError, fx.evalStr("(cl::%set-structure-ref 5 0 1)"));
    try testing.expectError(Error.TypeError, fx.evalStr("(cl::%copy-structure 5)"));
    try testing.expectError(Error.TypeError, fx.evalStr("(cl::%make-structure \"not-a-symbol\")"));
}

test "structure slot access is bounds-checked" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expectError(Error.TypeError, fx.evalStr("(cl::%structure-ref (cl::%make-structure 'r 1) 1)"));
    try testing.expectError(Error.TypeError, fx.evalStr("(cl::%set-structure-ref (cl::%make-structure 'r 1) 1 0)"));
}

test "structure primitives check their argument counts" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try testing.expectError(Error.WrongArgCount, fx.evalStr("(cl::%make-structure)"));
    try testing.expectError(Error.WrongArgCount, fx.evalStr("(cl::%structure-p)"));
    try testing.expectError(Error.WrongArgCount, fx.evalStr("(cl::%structure-name)"));
    try testing.expectError(Error.WrongArgCount, fx.evalStr("(cl::%structure-ref (cl::%make-structure 'r 1))"));
    try testing.expectError(Error.WrongArgCount, fx.evalStr("(cl::%set-structure-ref (cl::%make-structure 'r 1) 0)"));
    try testing.expectError(Error.WrongArgCount, fx.evalStr("(cl::%copy-structure)"));
}

test "%structure-p is false for every non-structure value" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try fx.expectNil("(cl::%structure-p 5)");
    try fx.expectNil("(cl::%structure-p \"s\")");
    try fx.expectNil("(cl::%structure-p '(1 2))");
    try fx.expectT("(cl::%structure-p (cl::%make-structure 'r))");
}

test "a non-symbol in the slot-name list prints as a bare value" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try zisp.builtins.registerSystem(&fx.ev);
    _ = try fx.evalStr("(cl::%put 'raw 'cl::%structure-slots '(1 b))");
    try testing.expectEqualStrings(
        "#S(RAW 7 :B 8)",
        try fx.printed("(format nil \"~S\" (cl::%make-structure 'raw 7 8))"),
    );
}

test "an odd plist on the structure name falls back to bare values" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try zisp.builtins.registerSystem(&fx.ev);
    _ = try fx.evalStr("(setf (symbol-plist 'raw) '(some-key))");
    try testing.expectEqualStrings(
        "#S(RAW 7)",
        try fx.printed("(format nil \"~S\" (cl::%make-structure 'raw 7))"),
    );
}

test "a plist entry before the slot list is skipped" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    try zisp.builtins.registerSystem(&fx.ev);
    _ = try fx.evalStr("(cl::%put 'raw 'unrelated 1)");
    _ = try fx.evalStr("(cl::%put 'raw 'cl::%structure-slots '(a))");
    try testing.expectEqualStrings(
        "#S(RAW :A 7)",
        try fx.printed("(format nil \"~S\" (cl::%make-structure 'raw 7))"),
    );
}

test "a conc-name option with no argument names accessors after the slots" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct (bare-entry :conc-name) bare-left)");
    _ = try fx.evalStr("(defstruct (empty-entry (:conc-name)) empty-left)");
    try fx.expectFix("(bare-left (make-bare-entry :bare-left 3))", 3);
    try fx.expectFix("(empty-left (make-empty-entry :empty-left 4))", 4);
}

test "a conc-name of nil keeps a slot symbol from another package as the accessor" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defpackage \"STRUCT-SLOT-HOME\" (:use))");
    _ = try fx.evalStr("(defstruct (homed (:conc-name nil)) struct-slot-home::width)");
    try fx.expectFix("(struct-slot-home::width (make-homed :width 6))", 6);
}

test "a constructor option with no name defines the default constructor" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct (plain-built :constructor) a)");
    _ = try fx.evalStr("(defstruct (both-built (:constructor) (:constructor build-both (a))) a)");
    try fx.expectFix("(plain-built-a (make-plain-built :a 1))", 1);
    try fx.expectFix("(both-built-a (make-both-built :a 2))", 2);
    try fx.expectFix("(both-built-a (build-both 3))", 3);
}

test "boa optional and key parameters without a default take the slot initform" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct (optional-boa (:constructor build-optional (&optional a (b 20) c))) (a 1) (b 2) (c 3 :type integer))");
    _ = try fx.evalStr("(defstruct (key-boa (:constructor build-key (&key a ((:bee b)) &allow-other-keys))) (a 1) (b 2))");
    try fx.expectFix("(optional-boa-a (build-optional))", 1);
    try fx.expectFix("(optional-boa-b (build-optional))", 20);
    try fx.expectFix("(optional-boa-c (build-optional 7))", 3);
    try fx.expectFix("(key-boa-a (build-key :other 5))", 1);
    try fx.expectFix("(key-boa-b (build-key))", 2);
    try fx.expectFix("(key-boa-b (build-key :bee 8))", 8);
}

test "the keyword constructor accepts slots named by keywords, nil and constants" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct odd-names :first nil pi)");
    try fx.expectFix("(odd-names-first (make-odd-names :first 1))", 1);
    try fx.expectFix("(odd-names-nil (make-odd-names :nil 2))", 2);
    try fx.expectFix("(odd-names-pi (make-odd-names :pi 3))", 3);
}

test "a slot named by a special variable is not bound while other initforms run" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defvar *outer-default* 100)");
    _ = try fx.evalStr("(defstruct shadowing (*outer-default* 0) (after *outer-default*))");
    try fx.expectFix("(let ((*outer-default* 10)) (shadowing-after (make-shadowing :*outer-default* 200)))", 10);
}

test "a slotless structure and a keyword-named structure are subtypes of structure-object" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct slotless)");
    _ = try fx.evalStr("(defstruct :keyword-named a)");
    _ = try fx.evalStr("(defstruct (keyword-child (:include :keyword-named)))");
    try fx.expectT("(subtypep 'slotless 'structure-object)");
    try fx.expectT("(subtypep :keyword-named 'structure-object)");
    try fx.expectT("(subtypep 'keyword-child :keyword-named)");
    try fx.expectNil("(subtypep :keyword-named 'keyword-child)");
    try fx.expectNil("(subtypep :keyword-named 'keyword)");
    try fx.expectT("(typep (make-keyword-child) :keyword-named)");
}

test "typed structure constructors fill slots around the padding and the name" {
    const fx = try newFx();
    defer fx.deinit(testing.allocator);
    _ = try fx.evalStr("(defstruct (typed-row (:type list) :named (:initial-offset 1) (:constructor) (:constructor build-row (b &optional a))) (a 5) b)");
    _ = try fx.evalStr("(defstruct (typed-cells (:type (vector t)) (:conc-name nil)) :cell-one cell-two)");
    try fx.expectT("(equal (make-typed-row :a 1 :b 2) '(nil typed-row 1 2))");
    try fx.expectT("(equal (build-row 9) '(nil typed-row 5 9))");
    try fx.expectT("(equalp (make-typed-cells :cell-one 1 :cell-two 2) #(1 2))");
}
