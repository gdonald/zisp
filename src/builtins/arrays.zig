//! Array builtins: construction, element access by subscript, the
//! introspection functions, the fill-pointer operations, and adjustment.
//!
//! Every array holds one `Value` slot per element whatever its element
//! type; the type restricts what may be stored and is what
//! `array-element-type` reports. A rank-one array of characters is a
//! string, which has its own byte storage.

const std = @import("std");
const value = @import("../runtime/value.zig");
const heap = @import("../runtime/heap.zig");
const symbol_mod = @import("../runtime/symbol.zig");
const eval_mod = @import("../eval/eval.zig");
const function = @import("../eval/function.zig");

const Value = value.Value;
const Evaluator = eval_mod.Evaluator;
const Error = function.NativeError;
const ElementType = heap.ElementType;

/// Most axes an array may have. `make-array` rejects more, which is what
/// `array-rank-limit` promises.
pub const RANK_LIMIT: i64 = heap.ARRAY_RANK_LIMIT;

fn evaluator(p: *anyopaque) *Evaluator {
    return Evaluator.fromOpaque(p);
}

pub fn registerArrays(ev: *Evaluator) !void {
    for ([_]struct { name: []const u8, v: i64 }{
        .{ .name = "ARRAY-RANK-LIMIT", .v = RANK_LIMIT },
        .{ .name = "ARRAY-DIMENSION-LIMIT", .v = value.FIXNUM_MAX },
        .{ .name = "ARRAY-TOTAL-SIZE-LIMIT", .v = value.FIXNUM_MAX },
    }) |c| {
        const sym = try ev.interner.intern(c.name);
        symbol_mod.symbol(sym).value_cell = Value.fromFixnum(c.v);
    }

    _ = try ev.defineNative("VECTOR", &vectorFn);
    _ = try ev.defineNative("MAKE-ARRAY", &makeArrayFn);
    _ = try ev.defineNative("AREF", &arefFn);
    _ = try ev.defineNative("%SET-AREF", &setArefFn);
    _ = try ev.defineNative("SVREF", &svrefFn);
    _ = try ev.defineNative("%SET-SVREF", &setSvrefFn);
    _ = try ev.defineNative("ROW-MAJOR-AREF", &rowMajorArefFn);
    _ = try ev.defineNative("%SET-ROW-MAJOR-AREF", &setRowMajorArefFn);
    _ = try ev.defineNative("ARRAYP", &arraypFn);
    _ = try ev.defineNative("VECTORP", &vectorpFn);
    _ = try ev.defineNative("SIMPLE-VECTOR-P", &simpleVectorPFn);
    _ = try ev.defineNative("BIT-VECTOR-P", &bitVectorPFn);
    _ = try ev.defineNative("ARRAY-RANK", &arrayRankFn);
    _ = try ev.defineNative("ARRAY-DIMENSIONS", &arrayDimensionsFn);
    _ = try ev.defineNative("ARRAY-DIMENSION", &arrayDimensionFn);
    _ = try ev.defineNative("ARRAY-TOTAL-SIZE", &arrayTotalSizeFn);
    _ = try ev.defineNative("ARRAY-ELEMENT-TYPE", &arrayElementTypeFn);
    // Returns the target and the offset together, so the values channel
    // it fills must survive the call.
    function.asFunction(try ev.defineNative("ARRAY-DISPLACEMENT", &arrayDisplacementFn))
        .preserves_values = true;
    _ = try ev.defineNative("ADJUSTABLE-ARRAY-P", &adjustableArrayPFn);
    _ = try ev.defineNative("ARRAY-HAS-FILL-POINTER-P", &hasFillPointerFn);
    _ = try ev.defineNative("FILL-POINTER", &fillPointerFn);
    _ = try ev.defineNative("%SET-FILL-POINTER", &setFillPointerFn);
    _ = try ev.defineNative("VECTOR-PUSH", &vectorPushFn);
    _ = try ev.defineNative("VECTOR-PUSH-EXTEND", &vectorPushExtendFn);
    _ = try ev.defineNative("VECTOR-POP", &vectorPopFn);
    _ = try ev.defineNative("ADJUST-ARRAY", &adjustArrayFn);

    // Intern the element-type names now. Reading user source interns every
    // name it mentions into the current package, so a name first created
    // later would be a different symbol from the one `array-element-type`
    // hands back.
    for ([_][]const u8{ "BIT", "CHARACTER", "UNSIGNED-BYTE", "BASE-CHAR", "STANDARD-CHAR" }) |n| {
        _ = try ev.interner.intern(n);
    }
}

// --- element types ---

/// The element type an array made for `spec` holds: what
/// `upgraded-array-element-type` makes of it, once that is defined.
pub fn elementTypeOf(ev: *Evaluator, spec: Value) Error!ElementType {
    const upgrade = ev.env.lookupFunction(try ev.interner.intern("UPGRADED-ARRAY-ELEMENT-TYPE"));
    const upgraded = if (upgrade) |f| try ev.callFunction(f, &.{spec}) else spec;
    if (upgraded.equalsRaw(value.NIL)) return .nil;
    if (upgraded.isSymbol()) {
        const n = symbol_mod.symbol(upgraded).name;
        if (std.mem.eql(u8, n, "BIT")) return .bit;
        if (std.mem.eql(u8, n, "CHARACTER")) return .character;
        if (std.mem.eql(u8, n, "BASE-CHAR")) return .base_char;
        return .t;
    }
    // The one compound type an element type upgrades to.
    return if (upgraded.isCons()) .unsigned_byte_8 else .t;
}

fn elementTypeName(ev: *Evaluator, element_type: ElementType) Error!Value {
    return switch (element_type) {
        .t => value.T,
        .nil => value.NIL,
        .character => ev.interner.intern("CHARACTER"),
        .base_char => ev.interner.intern("BASE-CHAR"),
        .bit => ev.interner.intern("BIT"),
        .unsigned_byte_8 => ev.heap.list(
            &.{ try ev.interner.intern("UNSIGNED-BYTE"), Value.fromFixnum(8) },
        ),
    };
}

/// Reject an element the array's type has no room for.
fn checkElement(element_type: ElementType, element: Value) Error!void {
    switch (element_type) {
        .t => {},
        .nil => return Error.TypeError,
        .character => if (element.tag() != .char) return Error.TypeError,
        .base_char => if (!isBaseChar(element)) return Error.TypeError,
        .bit => {
            if (!element.isFixnum()) return Error.TypeError;
            if (element.toFixnum() != 0 and element.toFixnum() != 1) return Error.TypeError;
        },
        .unsigned_byte_8 => {
            if (!element.isFixnum()) return Error.TypeError;
            if (element.toFixnum() < 0 or element.toFixnum() > 255) return Error.TypeError;
        },
    }
}

fn isBaseChar(element: Value) bool {
    return element.tag() == .char and element.toChar() <= 0xFF;
}

/// Whether the string `v` can hold `element`.
pub fn stringAccepts(v: Value, element: Value) bool {
    if (heap.asString(v).nil_element) return false;
    if (heap.asString(v).base) return isBaseChar(element);
    return element.tag() == .char;
}

fn defaultElement(element_type: ElementType) Value {
    return switch (element_type) {
        .t, .nil => value.NIL,
        .character, .base_char => Value.fromChar(' '),
        .bit, .unsigned_byte_8 => Value.fromFixnum(0),
    };
}

// --- construction ---

fn vectorFn(p: *anyopaque, args: []const Value) Error!Value {
    return evaluator(p).heap.allocVector(args);
}

/// A dimension specifier is a non-negative integer or a list of them.
fn dimensionList(ev: *Evaluator, spec: Value, out: *std.ArrayList(usize)) Error!void {
    if (spec.isFixnum()) {
        if (spec.toFixnum() < 0) return Error.TypeError;
        try out.append(ev.allocator, @intCast(spec.toFixnum()));
        return;
    }
    var rest = spec;
    while (rest.isCons()) : (rest = heap.cdr(rest)) {
        const d = heap.car(rest);
        if (!d.isFixnum() or d.toFixnum() < 0) return Error.TypeError;
        try out.append(ev.allocator, @intCast(d.toFixnum()));
    }
    if (!rest.equalsRaw(value.NIL)) return Error.TypeError;
}

const MakeArrayOptions = struct {
    element_type: ElementType = .t,
    initial_element: ?Value = null,
    initial_contents: ?Value = null,
    adjustable: bool = false,
    fill_pointer: ?Value = null,
    displaced_to: ?Value = null,
    displaced_index_offset: usize = 0,
    allow_other_keys: bool = false,
};

const make_array_keys = [_][]const u8{
    "ELEMENT-TYPE", "INITIAL-ELEMENT", "INITIAL-CONTENTS",       "ADJUSTABLE",
    "FILL-POINTER", "DISPLACED-TO",    "DISPLACED-INDEX-OFFSET", "ALLOW-OTHER-KEYS",
};

/// Which of `make_array_keys` names `key`, or null for any other key.
fn makeArrayKey(ev: *Evaluator, key: Value) Error!?usize {
    for (make_array_keys, 0..) |name, i| {
        if (try keywordIs(ev, key, name)) return i;
    }
    return null;
}

fn parseMakeArrayOptions(ev: *Evaluator, args: []const Value) Error!MakeArrayOptions {
    if (args.len % 2 != 0) return Error.WrongArgCount;
    var options = MakeArrayOptions{};
    var seen: [make_array_keys.len]bool = @splat(false);
    var unknown_key = false;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const given = args[i + 1];
        const key = try makeArrayKey(ev, args[i]) orelse {
            unknown_key = true;
            continue;
        };
        // The leftmost occurrence of a key is the one that counts.
        if (seen[key]) continue;
        seen[key] = true;
        switch (key) {
            0 => options.element_type = try elementTypeOf(ev, given),
            1 => options.initial_element = given,
            2 => options.initial_contents = given,
            3 => options.adjustable = !given.equalsRaw(value.NIL),
            4 => options.fill_pointer = if (given.equalsRaw(value.NIL)) null else given,
            5 => options.displaced_to = if (given.equalsRaw(value.NIL)) null else given,
            6 => {
                if (!given.isFixnum() or given.toFixnum() < 0) return Error.TypeError;
                options.displaced_index_offset = @intCast(given.toFixnum());
            },
            else => options.allow_other_keys = !given.equalsRaw(value.NIL),
        }
    }
    if (unknown_key and !options.allow_other_keys) return Error.ProgramError;
    if (options.initial_element != null and options.initial_contents != null) {
        return Error.ProgramError;
    }
    if (options.displaced_to != null and
        (options.initial_element != null or options.initial_contents != null))
    {
        return Error.ProgramError;
    }
    return options;
}

fn keywordIs(ev: *Evaluator, key: Value, name: []const u8) Error!bool {
    return key.equalsRaw(try ev.interner.internKeyword(name));
}

fn makeArrayFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1) return Error.WrongArgCount;
    const options = try parseMakeArrayOptions(ev, args[1..]);

    var sizes: std.ArrayList(usize) = .empty;
    defer sizes.deinit(ev.allocator);
    try dimensionList(ev, args[0], &sizes);

    if (options.fill_pointer != null and sizes.items.len != 1) return Error.TypeError;
    if (sizes.items.len > RANK_LIMIT) return Error.TypeError;

    if (isCharacterType(options.element_type) and sizes.items.len == 1) {
        return makeCharacterVector(ev, sizes.items[0], options);
    }
    return makeGeneralArray(ev, sizes.items, options);
}

fn isCharacterType(element_type: ElementType) bool {
    return element_type == .character or element_type == .base_char or element_type == .nil;
}

/// A one-dimensional array of characters is a string, so it gets the
/// string representation rather than a slot per character.
fn makeCharacterVector(ev: *Evaluator, size: usize, options: MakeArrayOptions) Error!Value {
    if (options.displaced_to) |target| {
        return displacedString(ev, size, target, options);
    }
    const result = try ev.heap.allocStringWithCapacity(size, size);
    const s = heap.asString(result);
    s.adjustable = options.adjustable;
    s.base = options.element_type == .base_char;
    s.nil_element = options.element_type == .nil;
    @memset(s.allocated(), ' ');

    if (options.initial_element) |element| {
        if (!stringAccepts(result, element)) return Error.TypeError;
        @memset(s.allocated(), element.toChar());
    }
    if (options.initial_contents) |contents| {
        var elements: std.ArrayList(Value) = .empty;
        defer elements.deinit(ev.allocator);
        try flattenContents(ev, contents, &.{size}, &elements);
        for (elements.items, s.allocated()) |element, *c| {
            if (!stringAccepts(result, element)) return Error.TypeError;
            c.* = element.toChar();
        }
    }
    if (options.fill_pointer) |fp| {
        s.has_fill_pointer = true;
        s.len = try fillPointerValue(fp, size);
    }
    return result;
}

/// A character vector displaced to a string borrows the target's storage
/// from the offset on, so every string operation reaches the same
/// characters the target holds.
fn displacedString(
    ev: *Evaluator,
    size: usize,
    target: Value,
    options: MakeArrayOptions,
) Error!Value {
    if (!heap.isString(target)) return Error.TypeError;
    const source = heap.asString(target);
    const offset = options.displaced_index_offset;
    if (offset + size > source.capacity) return Error.TypeError;
    const result = try ev.heap.allocStringWithCapacity(0, 0);
    ev.heap.storage.free(heap.asString(result).allocated());
    const s = heap.asString(result);
    s.displaced_offset = offset;
    s.len = size;
    s.capacity = size;
    s.adjustable = options.adjustable;
    s.base = options.element_type == .base_char;
    s.nil_element = options.element_type == .nil;
    s.displaced_to = target;
    if (options.fill_pointer) |fp| {
        s.has_fill_pointer = true;
        s.len = try fillPointerValue(fp, size);
    }
    return result;
}

fn makeGeneralArray(ev: *Evaluator, sizes: []const usize, options: MakeArrayOptions) Error!Value {
    const result = try ev.heap.allocArray(sizes, options.element_type);
    const a = heap.asArray(result);
    a.adjustable = options.adjustable;

    if (options.displaced_to) |target| {
        try displace(ev, result, target, options.displaced_index_offset);
    } else {
        @memset(heap.arrayElements(result), defaultElement(options.element_type));
        if (options.initial_element) |element| {
            try checkElement(options.element_type, element);
            @memset(heap.arrayElements(result), element);
        }
        if (options.initial_contents) |contents| {
            var elements: std.ArrayList(Value) = .empty;
            defer elements.deinit(ev.allocator);
            try flattenContents(ev, contents, sizes, &elements);
            for (elements.items) |element| try checkElement(options.element_type, element);
            @memcpy(heap.arrayElements(result), elements.items);
        }
    }
    if (options.fill_pointer) |fp| {
        a.has_fill_pointer = true;
        a.fill_pointer = try fillPointerValue(fp, a.totalSize());
    }
    return result;
}

/// `:fill-pointer t` means "as full as it goes"; an integer must be a
/// valid index bound.
fn fillPointerValue(given: Value, size: usize) Error!u64 {
    if (given.equalsRaw(value.T)) return size;
    if (!given.isFixnum() or given.toFixnum() < 0) return Error.TypeError;
    const n: usize = @intCast(given.toFixnum());
    if (n > size) return Error.TypeError;
    return n;
}

/// Read `:initial-contents`, one nesting level per dimension, into
/// row-major order.
fn flattenContents(
    ev: *Evaluator,
    contents: Value,
    sizes: []const usize,
    out: *std.ArrayList(Value),
) Error!void {
    if (sizes.len == 0) {
        try out.append(ev.allocator, contents);
        return;
    }
    var seen: usize = 0;
    switch (try sequenceElements(ev, contents)) {
        .list => |list| {
            var rest = list;
            while (rest.isCons()) : (rest = heap.cdr(rest)) {
                try flattenContents(ev, heap.car(rest), sizes[1..], out);
                seen += 1;
            }
            if (!rest.equalsRaw(value.NIL)) return Error.TypeError;
        },
        .slots => |slots| for (slots) |element| {
            try flattenContents(ev, element, sizes[1..], out);
            seen += 1;
        },
        .chars => |chars| for (chars) |c| {
            try flattenContents(ev, Value.fromChar(@intCast(c)), sizes[1..], out);
            seen += 1;
        },
    }
    if (seen != sizes[0]) return Error.TypeError;
}

const SequenceView = union(enum) { list: Value, slots: []const Value, chars: []const u32 };

fn sequenceElements(ev: *Evaluator, v: Value) Error!SequenceView {
    _ = ev;
    if (v.equalsRaw(value.NIL) or v.isCons()) return .{ .list = v };
    if (heap.isString(v)) return .{ .chars = heap.asString(v).constSlice() };
    if (heap.isArray(v)) return .{ .slots = heap.arrayActive(v) };
    return Error.TypeError;
}

/// Point an array at another array's storage, checking that the whole
/// displaced extent lands inside the target.
fn displace(ev: *Evaluator, array: Value, target: Value, offset: usize) Error!void {
    _ = ev;
    if (!heap.isArray(target)) return Error.TypeError;
    const a = heap.asArray(array);
    if (offset + a.totalSize() > heap.asArray(target).totalSize()) return Error.TypeError;
    a.displaced_to = target;
    a.displaced_offset = offset;
}

// --- element access ---

fn expectArray(ev: *Evaluator, v: Value) Error!*heap.HeapArray {
    if (!heap.isArray(v)) return ev.typeMismatch(v, "ARRAY");
    return heap.asArray(v);
}

/// Fold subscripts into a row-major index, bounds-checking each axis.
fn rowMajorIndex(a: *heap.HeapArray, subscripts: []const Value) Error!usize {
    if (subscripts.len != a.rank) return Error.ProgramError;
    var index: usize = 0;
    for (subscripts, a.dimensions()) |subscript, size| {
        if (!subscript.isFixnum() or subscript.toFixnum() < 0) return Error.TypeError;
        const i: usize = @intCast(subscript.toFixnum());
        if (i >= size) return Error.TypeError;
        index = index * @as(usize, @intCast(size)) + i;
    }
    return index;
}

/// `aref` reaches past a fill pointer, so a string is indexed over its
/// whole storage rather than its active length.
fn stringIndex(v: Value, subscripts: []const Value) Error!usize {
    if (subscripts.len != 1) return Error.ProgramError;
    const s = heap.asString(v);
    if (!subscripts[0].isFixnum() or subscripts[0].toFixnum() < 0) return Error.TypeError;
    const i: usize = @intCast(subscripts[0].toFixnum());
    if (i >= s.capacity) return Error.TypeError;
    return i;
}

fn arefFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1) return Error.WrongArgCount;
    if (heap.isString(args[0])) {
        const code = heap.asString(args[0]).allocated()[try stringIndex(args[0], args[1..])];
        return Value.fromChar(@intCast(code));
    }
    const a = try expectArray(ev, args[0]);
    return heap.arrayElements(args[0])[try rowMajorIndex(a, args[1..])];
}

fn setArefFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const new_value = args[args.len - 1];
    const subscripts = args[1 .. args.len - 1];
    if (heap.isString(args[0])) {
        if (!stringAccepts(args[0], new_value)) return Error.TypeError;
        heap.asString(args[0]).allocated()[try stringIndex(args[0], subscripts)] =
            new_value.toChar();
        return new_value;
    }
    const a = try expectArray(ev, args[0]);
    try checkElement(a.element_type, new_value);
    heap.setSlot(ev.heap, args[0], try rowMajorIndex(a, subscripts), new_value);
    return new_value;
}

/// The index `index_v` names in `v`, which has to be a simple vector.
fn simpleVectorIndex(ev: *Evaluator, v: Value, index_v: Value) Error!usize {
    if (!heap.isArray(v)) return ev.typeMismatch(v, "SIMPLE-VECTOR");
    const a = heap.asArray(v);
    const simple = a.rank == 1 and a.element_type == .t and !a.adjustable and
        !a.has_fill_pointer and a.displaced_to.equalsRaw(value.NIL);
    if (!simple) return ev.typeMismatch(v, "SIMPLE-VECTOR");
    if (!index_v.isFixnum() or index_v.toFixnum() < 0 or index_v.toFixnum() >= a.storage_len) {
        return ev.typeMismatch(index_v, "FIXNUM");
    }
    return @intCast(index_v.toFixnum());
}

fn svrefFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    const index = try simpleVectorIndex(ev, args[0], args[1]);
    return heap.arrayElements(args[0])[index];
}

fn setSvrefFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 3) return Error.WrongArgCount;
    heap.setSlot(ev.heap, args[0], try simpleVectorIndex(ev, args[0], args[1]), args[2]);
    return args[2];
}

fn rowMajorOffset(v: Value, index_v: Value, limit: usize) Error!usize {
    _ = v;
    if (!index_v.isFixnum() or index_v.toFixnum() < 0) return Error.TypeError;
    const i: usize = @intCast(index_v.toFixnum());
    if (i >= limit) return Error.TypeError;
    return i;
}

fn rowMajorArefFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    if (heap.isString(args[0])) {
        const s = heap.asString(args[0]);
        const code = s.allocated()[try rowMajorOffset(args[0], args[1], @intCast(s.capacity))];
        return Value.fromChar(@intCast(code));
    }
    const a = try expectArray(ev, args[0]);
    return heap.arrayElements(args[0])[try rowMajorOffset(args[0], args[1], a.totalSize())];
}

fn setRowMajorArefFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 3) return Error.WrongArgCount;
    if (heap.isString(args[0])) {
        const s = heap.asString(args[0]);
        if (!stringAccepts(args[0], args[2])) return Error.TypeError;
        s.allocated()[try rowMajorOffset(args[0], args[1], @intCast(s.capacity))] = args[2].toChar();
        return args[2];
    }
    const a = try expectArray(ev, args[0]);
    try checkElement(a.element_type, args[2]);
    heap.setSlot(ev.heap, args[0], try rowMajorOffset(args[0], args[1], a.totalSize()), args[2]);
    return args[2];
}

// --- introspection ---

fn isAnyArray(v: Value) bool {
    return heap.isString(v) or heap.isArray(v);
}

fn oneArg(args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    return args[0];
}

fn boolv(b: bool) Value {
    return if (b) value.T else value.NIL;
}

fn arraypFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    return boolv(isAnyArray(try oneArg(args)));
}

fn rankOf(ev: *Evaluator, v: Value) Error!usize {
    if (heap.isString(v)) return 1;
    return (try expectArray(ev, v)).rank;
}

fn vectorpFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    if (!isAnyArray(v)) return value.NIL;
    return boolv((try rankOf(ev, v)) == 1);
}

fn simpleVectorPFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    const v = try oneArg(args);
    if (!heap.isArray(v)) return value.NIL;
    const a = heap.asArray(v);
    return boolv(a.rank == 1 and a.element_type == .t and !a.adjustable and
        !a.has_fill_pointer and a.displaced_to.equalsRaw(value.NIL));
}

fn bitVectorPFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    const v = try oneArg(args);
    if (!heap.isArray(v)) return value.NIL;
    const a = heap.asArray(v);
    return boolv(a.rank == 1 and a.element_type == .bit);
}

fn arrayRankFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    return Value.fromFixnum(@intCast(try rankOf(ev, try oneArg(args))));
}

fn arrayDimensionsFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    if (heap.isString(v)) {
        return ev.heap.allocCons(Value.fromFixnum(@intCast(heap.asString(v).capacity)), value.NIL);
    }
    const a = try expectArray(ev, v);
    var builder = ev.heap.listBuilder();
    for (a.dimensions()) |size| try builder.append(Value.fromFixnum(@intCast(size)));
    return builder.finish();
}

fn arrayDimensionFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    if (!args[1].isFixnum() or args[1].toFixnum() < 0) return Error.TypeError;
    const axis: usize = @intCast(args[1].toFixnum());
    if (heap.isString(args[0])) {
        if (axis != 0) return Error.TypeError;
        return Value.fromFixnum(@intCast(heap.asString(args[0]).capacity));
    }
    const a = try expectArray(ev, args[0]);
    if (axis >= a.rank) return Error.TypeError;
    return Value.fromFixnum(@intCast(a.dimensions()[axis]));
}

fn arrayTotalSizeFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    if (heap.isString(v)) return Value.fromFixnum(@intCast(heap.asString(v).capacity));
    return Value.fromFixnum(@intCast((try expectArray(ev, v)).totalSize()));
}

fn arrayElementTypeFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    if (heap.isString(v)) return elementTypeName(ev, heap.asString(v).elementType());
    return elementTypeName(ev, (try expectArray(ev, v)).element_type);
}

fn arrayDisplacementFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    if (heap.isString(v)) {
        const s = heap.asString(v);
        if (!s.isDisplaced()) return ev.setValues(&.{ value.NIL, Value.fromFixnum(0) });
        return ev.setValues(&.{ s.displaced_to, Value.fromFixnum(@intCast(s.displaced_offset)) });
    }
    const a = try expectArray(ev, v);
    return ev.setValues(&.{ a.displaced_to, Value.fromFixnum(@intCast(a.displaced_offset)) });
}

fn adjustableArrayPFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    if (heap.isString(v)) return boolv(heap.asString(v).adjustable);
    return boolv((try expectArray(ev, v)).adjustable);
}

fn hasFillPointerFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    if (heap.isString(v)) return boolv(heap.asString(v).has_fill_pointer);
    return boolv((try expectArray(ev, v)).has_fill_pointer);
}

/// The type error for `v` lacking a fill pointer.
fn noFillPointer(ev: *Evaluator, v: Value) Error {
    ev.error_expected = try ev.heap.list(&.{
        try ev.interner.intern("AND"),
        try ev.interner.intern("VECTOR"),
        try ev.heap.list(&.{
            try ev.interner.intern("SATISFIES"),
            try ev.interner.intern("ARRAY-HAS-FILL-POINTER-P"),
        }),
    });
    ev.error_datum = v;
    return Error.TypeError;
}

fn fillPointerFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    if (heap.isString(v)) {
        const s = heap.asString(v);
        if (!s.has_fill_pointer) return noFillPointer(ev, v);
        return Value.fromFixnum(@intCast(s.len));
    }
    if (!heap.isArray(v) or !heap.asArray(v).has_fill_pointer) return noFillPointer(ev, v);
    return Value.fromFixnum(@intCast(heap.asArray(v).fill_pointer));
}

fn setFillPointerFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    if (heap.isString(args[0])) {
        const s = heap.asString(args[0]);
        if (!s.has_fill_pointer) return noFillPointer(ev, args[0]);
        s.len = try fillPointerValue(args[1], @intCast(s.capacity));
        return args[1];
    }
    if (!heap.isArray(args[0]) or !heap.asArray(args[0]).has_fill_pointer) {
        return noFillPointer(ev, args[0]);
    }
    const a = heap.asArray(args[0]);
    a.fill_pointer = try fillPointerValue(args[1], a.totalSize());
    return args[1];
}

// --- fill-pointer operations ---

/// Room left past the fill pointer, and where the next element goes.
const PushTarget = struct { index: usize, capacity: usize };

fn pushTarget(ev: *Evaluator, v: Value) Error!PushTarget {
    if (heap.isString(v)) {
        const s = heap.asString(v);
        if (!s.has_fill_pointer) return noFillPointer(ev, v);
        return .{ .index = @intCast(s.len), .capacity = @intCast(s.capacity) };
    }
    if (!heap.isArray(v) or !heap.asArray(v).has_fill_pointer) return noFillPointer(ev, v);
    const a = heap.asArray(v);
    return .{ .index = @intCast(a.fill_pointer), .capacity = a.totalSize() };
}

/// Store `element` at `index` of the vector or string `v`, checking it
/// fits the element type.
pub fn storeAt(h: *heap.Heap, v: Value, index: usize, element: Value) Error!void {
    if (heap.isString(v)) {
        if (!stringAccepts(v, element)) return Error.TypeError;
        heap.asString(v).allocated()[index] = element.toChar();
        return;
    }
    const a = heap.asArray(v);
    try checkElement(a.element_type, element);
    heap.setSlot(h, v, index, element);
}

fn bumpFillPointer(v: Value, to: usize) void {
    if (heap.isString(v)) {
        heap.asString(v).len = to;
        return;
    }
    heap.asArray(v).fill_pointer = to;
}

fn vectorPushFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    const target = try pushTarget(ev, args[1]);
    if (target.index >= target.capacity) return value.NIL;
    try storeAt(ev.heap, args[1], target.index, args[0]);
    bumpFillPointer(args[1], target.index + 1);
    return Value.fromFixnum(@intCast(target.index));
}

/// Append `element` at the fill pointer of `vector`, growing it when full.
pub fn pushExtend(ev: *Evaluator, vector: Value, element: Value) Error!void {
    _ = try vectorPushExtendFn(@ptrCast(ev), &.{ element, vector });
}

fn vectorPushExtendFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2 or args.len > 3) return Error.WrongArgCount;
    var target = try pushTarget(ev, args[1]);
    if (target.index >= target.capacity) {
        const extension: usize = if (args.len == 3) blk: {
            if (!args[2].isFixnum() or args[2].toFixnum() <= 0) return Error.TypeError;
            break :blk @intCast(args[2].toFixnum());
        } else @max(target.capacity, 4);
        try grow(ev, args[1], target.capacity + extension);
        target = try pushTarget(ev, args[1]);
    }
    try storeAt(ev.heap, args[1], target.index, args[0]);
    bumpFillPointer(args[1], target.index + 1);
    return Value.fromFixnum(@intCast(target.index));
}

fn grow(ev: *Evaluator, v: Value, capacity: usize) Error!void {
    if (heap.isString(v)) {
        const s = heap.asString(v);
        const old: usize = @intCast(s.capacity);
        try ev.heap.resizeString(v, capacity);
        @memset(s.allocated()[old..], ' ');
        return;
    }
    const a = heap.asArray(v);
    const fill = a.fill_pointer;
    const old = a.totalSize();
    try ev.heap.resizeArray(v, &.{capacity});
    a.fill_pointer = fill;
    @memset(heap.arrayElements(v)[old..], defaultElement(a.element_type));
}

fn vectorPopFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    const v = try oneArg(args);
    const target = try pushTarget(ev, v);
    if (target.index == 0) return Error.ProgramError;
    const index = target.index - 1;
    bumpFillPointer(v, index);
    if (heap.isString(v)) return Value.fromChar(@intCast(heap.asString(v).allocated()[index]));
    return heap.arrayElements(v)[index];
}

// --- adjust-array ---

fn adjustArrayFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const options = try parseMakeArrayOptions(ev, args[2..]);

    var sizes: std.ArrayList(usize) = .empty;
    defer sizes.deinit(ev.allocator);
    try dimensionList(ev, args[1], &sizes);

    if (heap.isString(args[0])) return adjustString(ev, args[0], sizes.items, options);
    const a = try expectArray(ev, args[0]);
    if (sizes.items.len != a.rank) return Error.TypeError;

    // A non-adjustable array is replaced rather than changed, so the
    // caller's other references keep the array they already had.
    if (!a.adjustable) {
        var fresh = options;
        fresh.element_type = a.element_type;
        fresh.adjustable = false;
        const result = if (fresh.initial_contents == null and fresh.displaced_to == null)
            try copyInto(ev, args[0], sizes.items, fresh)
        else
            try makeGeneralArray(ev, sizes.items, fresh);
        if (options.fill_pointer == null and a.has_fill_pointer) {
            const r = heap.asArray(result);
            r.has_fill_pointer = true;
            r.fill_pointer = @min(a.fill_pointer, r.totalSize());
        }
        return result;
    }

    const old_fill = a.fill_pointer;
    const had_fill = a.has_fill_pointer;
    if (options.displaced_to) |t| {
        try ev.heap.resizeArray(args[0], sizes.items);
        try displace(ev, args[0], t, options.displaced_index_offset);
    } else if (options.initial_contents) |contents| {
        try ev.heap.resizeArray(args[0], sizes.items);
        var elements: std.ArrayList(Value) = .empty;
        defer elements.deinit(ev.allocator);
        try flattenContents(ev, contents, sizes.items, &elements);
        for (elements.items) |element| try checkElement(a.element_type, element);
        @memcpy(heap.arrayElements(args[0]), elements.items);
    } else {
        const old = try ev.allocator.dupe(Value, heap.arrayElements(args[0]));
        defer ev.allocator.free(old);
        const old_dims = try ev.allocator.dupe(u64, a.dimensions());
        defer ev.allocator.free(old_dims);
        try ev.heap.resizeArray(args[0], sizes.items);
        const slots = heap.arrayElements(args[0]);
        const fill_value = options.initial_element orelse defaultElement(a.element_type);
        if (options.initial_element) |element| try checkElement(a.element_type, element);
        @memset(slots, fill_value);
        copyBySubscripts(old, old_dims, slots, a.dimensions());
    }
    a.has_fill_pointer = had_fill;
    a.fill_pointer = @min(old_fill, a.totalSize());
    if (options.fill_pointer) |fp| {
        a.has_fill_pointer = true;
        a.fill_pointer = try fillPointerValue(fp, a.totalSize());
    }
    return args[0];
}

/// Adjusting a non-adjustable array yields a fresh one holding as much of
/// the original as still fits.
fn copyInto(ev: *Evaluator, source: Value, sizes: []const usize, options: MakeArrayOptions) Error!Value {
    const result = try makeGeneralArray(ev, sizes, options);
    copyBySubscripts(
        heap.arrayElements(source),
        heap.asArray(source).dimensions(),
        heap.arrayElements(result),
        heap.asArray(result).dimensions(),
    );
    return result;
}

/// Copy each element of `old`, laid out by `old_dims`, whose subscripts
/// are also valid under `new_dims` to those subscripts of `new`.
fn copyBySubscripts(old: []const Value, old_dims: []const u64, new: []Value, new_dims: []const u64) void {
    for (new, 0..) |*slot, index| {
        var rest = index;
        var old_index: usize = 0;
        var stride: usize = 1;
        var inside = true;
        var axis = new_dims.len;
        while (axis > 0) {
            axis -= 1;
            const size: usize = @intCast(new_dims[axis]);
            const subscript = rest % size;
            rest /= size;
            if (subscript >= old_dims[axis]) inside = false;
            old_index += subscript * stride;
            stride *= @intCast(old_dims[axis]);
        }
        if (inside) slot.* = old[old_index];
    }
}

fn adjustString(ev: *Evaluator, v: Value, sizes: []const usize, options: MakeArrayOptions) Error!Value {
    if (sizes.len != 1) return Error.TypeError;
    const size = sizes[0];
    const s = heap.asString(v);
    const replaces_contents = options.displaced_to != null or options.initial_contents != null;
    if (!s.adjustable or replaces_contents) {
        var fresh = options;
        fresh.element_type = s.elementType();
        fresh.adjustable = s.adjustable;
        const result = try makeCharacterVector(ev, size, fresh);
        const r = heap.asString(result);
        if (!replaces_contents) {
            const keep = @min(s.capacity, size);
            @memcpy(r.allocated()[0..keep], s.allocated()[0..keep]);
        }
        if (options.fill_pointer == null and s.has_fill_pointer) {
            r.has_fill_pointer = true;
            r.len = @min(s.len, size);
        }
        if (!s.adjustable) return result;
        // The fresh string takes the old storage, so the collector frees
        // it with the fresh string, and `v` keeps its identity.
        std.mem.swap([*]u32, &s.codes, &r.codes);
        std.mem.swap(u64, &s.len, &r.len);
        std.mem.swap(u64, &s.capacity, &r.capacity);
        std.mem.swap(Value, &s.displaced_to, &r.displaced_to);
        std.mem.swap(u64, &s.displaced_offset, &r.displaced_offset);
        std.mem.swap(bool, &s.has_fill_pointer, &r.has_fill_pointer);
        return v;
    }
    const old: usize = @intCast(s.capacity);
    try ev.heap.resizeString(v, size);
    if (size > old) {
        const fill: u32 = if (options.initial_element) |element| blk: {
            if (element.tag() != .char) return Error.TypeError;
            break :blk element.toChar();
        } else ' ';
        @memset(s.allocated()[old..], fill);
    }
    if (!s.has_fill_pointer) s.len = size;
    if (s.len > size) s.len = size;
    if (options.fill_pointer) |fp| {
        s.has_fill_pointer = true;
        s.len = try fillPointerValue(fp, size);
    }
    return v;
}
