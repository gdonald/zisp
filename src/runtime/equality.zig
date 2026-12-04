//! The four standard equality predicates and the hashing that has to agree
//! with them. A hash table's test picks one pair: keys that compare equal
//! under the test must hash the same.

const std = @import("std");
const value = @import("value.zig");
const heap = @import("heap.zig");
const bignum = @import("bignum.zig");
const character = @import("character.zig");
const symbol = @import("symbol.zig");

const Value = value.Value;
pub const Test = heap.HashTest;

pub fn eq(a: Value, b: Value) bool {
    return a.equalsRaw(b);
}

/// Identity, plus numeric equality for the boxed number types.
pub fn eql(a: Value, b: Value) bool {
    if (a.equalsRaw(b)) return true;
    if (a.tag() != .heap or b.tag() != .heap) return false;
    const ta = heap.heapType(a);
    if (ta != heap.heapType(b)) return false;
    // Floats compare by bit pattern, so 0.0 and -0.0 are not eql even
    // though `=` says they are equal.
    return switch (ta) {
        .double_float => @as(u64, @bitCast(heap.asDoubleFloat(a).value)) ==
            @as(u64, @bitCast(heap.asDoubleFloat(b).value)),
        .ratio => eql(heap.asRatio(a).numerator, heap.asRatio(b).numerator) and
            eql(heap.asRatio(a).denominator, heap.asRatio(b).denominator),
        .bignum => heap.asBignum(a).toConst().eql(heap.asBignum(b).toConst()),
        .complex => eql(heap.asComplex(a).realpart, heap.asComplex(b).realpart) and
            eql(heap.asComplex(a).imagpart, heap.asComplex(b).imagpart),
        else => false,
    };
}

pub fn isNumber(v: Value) bool {
    if (v.isFixnum() or v.isSingleFloat()) return true;
    if (v.tag() != .heap) return false;
    return switch (heap.heapType(v)) {
        .double_float, .ratio, .bignum, .complex => true,
        else => false,
    };
}

pub fn toF64(v: Value) f64 {
    if (v.isFixnum()) return @floatFromInt(v.toFixnum());
    if (v.isSingleFloat()) return v.toSingleFloat();
    const t = heap.heapType(v);
    if (t == .double_float) return heap.asDoubleFloat(v).value;
    if (t == .bignum) return heap.asBignum(v).toConst().toFloat(f64, .nearest_even)[0];
    const r = heap.asRatio(v);
    return bignum.ratioToF64(r.numerator, r.denominator);
}

pub fn numEqual(a: Value, b: Value) bool {
    // A real equals a complex whose imaginary part is zero.
    if (heap.isComplex(a) or heap.isComplex(b)) {
        return numEqual(realPart(a), realPart(b)) and numEqual(imagPart(a), imagPart(b));
    }
    // Two integers compare exactly; going through f64 would lose the low
    // bits of anything past 2^53.
    if (bignum.isInteger(a) and bignum.isInteger(b)) {
        var lhs = bignum.Scratch{};
        var rhs = bignum.Scratch{};
        return lhs.view(a).eql(rhs.view(b));
    }
    return toF64(a) == toF64(b);
}

fn realPart(v: Value) Value {
    return if (heap.isComplex(v)) heap.asComplex(v).realpart else v;
}

fn imagPart(v: Value) Value {
    return if (heap.isComplex(v)) heap.asComplex(v).imagpart else Value.fromFixnum(0);
}

/// `eql`, plus structural comparison of conses and strings.
pub fn equal(first: Value, second: Value) bool {
    // The cdr is walked in a loop, so a long list does not use the stack.
    var a = first;
    var b = second;
    while (a.isCons() and b.isCons()) {
        if (a.equalsRaw(b)) return true;
        if (!equal(heap.car(a), heap.car(b))) return false;
        a = heap.cdr(a);
        b = heap.cdr(b);
    }
    if (eql(a, b)) return true;
    if (heap.isString(a) and heap.isString(b)) {
        return std.mem.eql(u32, heap.asString(a).constSlice(), heap.asString(b).constSlice());
    }
    if (heap.isPathname(a) and heap.isPathname(b)) return pathnamesEqual(a, b);
    if (bitVectorBits(a)) |x| {
        const y = bitVectorBits(b) orelse return false;
        if (x.len != y.len) return false;
        for (x, y) |p, q| if (!p.equalsRaw(q)) return false;
        return true;
    }
    return false;
}

/// The active elements of a bit vector, which `equal` compares one by
/// one, or null for anything else.
fn bitVectorBits(v: Value) ?[]const Value {
    if (v.tag() != .heap or heap.heapType(v) != .vector) return null;
    const a = heap.asArray(v);
    if (a.rank != 1 or a.element_type != .bit) return null;
    return heap.arrayActive(v);
}

pub fn charLower(c: u21) u21 {
    return character.downcase(c);
}

pub fn stringEqualFold(a: []const u32, b: []const u32) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        if (charLower(@intCast(ca)) != charLower(@intCast(cb))) return false;
    }
    return true;
}

/// `equal`, ignoring character case, comparing numbers across types, and
/// descending into arrays.
pub fn equalp(a: Value, b: Value) bool {
    if (isNumber(a) and isNumber(b)) return numEqual(a, b);
    if (a.isChar() and b.isChar()) return charLower(a.toChar()) == charLower(b.toChar());
    if (a.isCons() and b.isCons()) {
        return equalp(heap.car(a), heap.car(b)) and equalp(heap.cdr(a), heap.cdr(b));
    }
    if (heap.isString(a) and heap.isString(b)) {
        return stringEqualFold(heap.asString(a).constSlice(), heap.asString(b).constSlice());
    }
    if (heap.isPathname(a) and heap.isPathname(b)) return pathnamesEqual(a, b);
    if (heap.isArray(a) and heap.isArray(b)) {
        const va = heap.arrayActive(a);
        const vb = heap.arrayActive(b);
        if (va.len != vb.len) return false;
        for (va, vb) |ea, eb| {
            if (!equalp(ea, eb)) return false;
        }
        return true;
    }
    if (heap.isString(a) and heap.isArray(b)) return stringEqualpArray(a, b);
    if (heap.isArray(a) and heap.isString(b)) return stringEqualpArray(b, a);
    if (isStructureInstance(a) and isStructureInstance(b)) {
        const x = heap.asStructure(a);
        const y = heap.asStructure(b);
        if (!x.name.equalsRaw(y.name) or x.len != y.len) return false;
        for (x.constSlice(), y.constSlice()) |ea, eb| {
            if (!equalp(ea, eb)) return false;
        }
        return true;
    }
    if (isTable(a) and isTable(b)) return tablesEqualp(heap.asHashTable(a), heap.asHashTable(b));
    return a.equalsRaw(b);
}

fn stringEqualpArray(string: Value, array: Value) bool {
    const chars = heap.asString(string).constSlice();
    const elements = heap.arrayActive(array);
    if (chars.len != elements.len) return false;
    for (chars, elements) |c, element| {
        if (!element.isChar() or charLower(@intCast(c)) != charLower(element.toChar())) return false;
    }
    return true;
}

/// Whether `v` is an instance of a `defstruct` type, which is named by a
/// symbol. A CLOS instance shares the representation, named by its class.
fn isStructureInstance(v: Value) bool {
    return heap.isStructure(v) and heap.asStructure(v).name.isSymbol();
}

fn isTable(v: Value) bool {
    return v.tag() == .heap and heap.heapType(v) == .hash_table;
}

/// Two hash tables are equalp when they have the same test and count, and
/// each key of one maps in the other to an equalp value.
fn tablesEqualp(x: *heap.HeapHashTable, y: *heap.HeapHashTable) bool {
    if (x.hash_test != y.hash_test or x.live_count != y.live_count) return false;
    for (x.entries.items) |entry| {
        if (!entry.live) continue;
        const index = findTableEntry(y, entry.key) orelse return false;
        if (!equalp(entry.value, y.entries.items[index].value)) return false;
    }
    return true;
}

/// Index of the live entry holding `key` in `table`, or null.
pub fn findTableEntry(table: *heap.HeapHashTable, key: Value) ?u32 {
    const bucket = table.buckets.get(hash(table.hash_test, key)) orelse return null;
    for (bucket.items) |index| {
        const entry = table.entries.items[index];
        if (entry.live and matches(table.hash_test, entry.key, key)) return index;
    }
    return null;
}

/// Two pathnames are equal when every component is.
fn pathnamesEqual(a: Value, b: Value) bool {
    const x = heap.asPathname(a);
    const y = heap.asPathname(b);
    return equal(x.host, y.host) and equal(x.device, y.device) and
        equal(x.directory, y.directory) and equal(x.name, y.name) and
        equal(x.type_, y.type_) and equal(x.version, y.version);
}

pub fn matches(kind: Test, a: Value, b: Value) bool {
    return switch (kind) {
        .eq => eq(a, b),
        .eql => eql(a, b),
        .equal => equal(a, b),
        .equalp => equalp(a, b),
    };
}

// --- hashing ---

/// Structural hashing stops here. A cycle would otherwise recurse forever,
/// and the shallow prefix is enough to spread keys across buckets.
const MAX_HASH_DEPTH: u32 = 8;

pub fn hash(kind: Test, v: Value) u64 {
    return hashAt(kind, v, 0);
}

fn hashAt(kind: Test, v: Value, depth: u32) u64 {
    return switch (kind) {
        .eq => v.raw,
        .eql => eqlHash(v),
        .equal => equalHash(v, depth),
        .equalp => equalpHash(v, depth),
    };
}

fn mix(a: u64, b: u64) u64 {
    return (a *% 0x9E3779B97F4A7C15) ^ (b +% 0x165667B19E3779F9);
}

fn hashBytes(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0, bytes);
}

fn hashChars(codes: []const u32) u64 {
    return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(codes));
}

fn numberHash(v: Value) u64 {
    return @bitCast(toF64(v));
}

fn eqlHash(v: Value) u64 {
    if (v.isSingleFloat()) return mix(1, numberHash(v));
    if (v.tag() != .heap) return v.raw;
    return switch (heap.heapType(v)) {
        .double_float => mix(1, numberHash(v)),
        .ratio => mix(9, mix(eqlHash(heap.asRatio(v).numerator), eqlHash(heap.asRatio(v).denominator))),
        .bignum => mix(8, bignumHash(v)),
        .complex => mix(10, mix(eqlHash(heap.asComplex(v).realpart), eqlHash(heap.asComplex(v).imagpart))),
        else => v.raw,
    };
}

fn bignumHash(v: Value) u64 {
    const n = heap.asBignum(v).toConst();
    var hasher = std.hash.Wyhash.init(@intFromBool(n.positive));
    for (n.limbs) |limb| hasher.update(std.mem.asBytes(&limb));
    return hasher.final();
}

fn equalHash(v: Value, depth: u32) u64 {
    if (heap.isString(v)) return mix(2, hashChars(heap.asString(v).constSlice()));
    if (heap.isPathname(v)) {
        const path = heap.asPathname(v);
        return mix(3, mix(
            mix(equalHash(path.directory, depth + 1), equalHash(path.name, depth + 1)),
            mix(equalHash(path.type_, depth + 1), equalHash(path.version, depth + 1)),
        ));
    }
    if (v.isCons()) {
        if (depth >= MAX_HASH_DEPTH) return 4;
        return mix(equalHash(heap.car(v), depth + 1), equalHash(heap.cdr(v), depth + 1));
    }
    if (bitVectorBits(v)) |bits| {
        var h: u64 = 11;
        for (bits) |bit| h = mix(h, bit.raw);
        return h;
    }
    return eqlHash(v);
}

/// The hash `sxhash` gives: the same for objects `equal` holds alike, and
/// the same through a session. An object `equal` compares by identity
/// hashes by its type alone, because a collection can move it.
pub fn sxhash(v: Value) u64 {
    return sxhashAt(v, 0);
}

fn sxhashAt(v: Value, depth: u32) u64 {
    if (v.isSymbol()) return mix(13, hashBytes(symbol.name(v)));
    if (v.tag() != .heap and !v.isCons()) return eqlHash(v);
    if (v.isCons()) {
        if (depth >= MAX_HASH_DEPTH) return 4;
        return mix(sxhashAt(heap.car(v), depth + 1), sxhashAt(heap.cdr(v), depth + 1));
    }
    if (heap.isString(v)) return mix(2, hashChars(heap.asString(v).constSlice()));
    if (heap.isPathname(v)) {
        const path = heap.asPathname(v);
        return mix(3, mix(
            mix(sxhashAt(path.directory, depth + 1), sxhashAt(path.name, depth + 1)),
            mix(sxhashAt(path.type_, depth + 1), sxhashAt(path.version, depth + 1)),
        ));
    }
    if (bitVectorBits(v)) |bits| {
        var h: u64 = 11;
        for (bits) |bit| h = mix(h, bit.raw);
        return h;
    }
    return switch (heap.heapType(v)) {
        .double_float, .ratio, .bignum, .complex => eqlHash(v),
        else => |kind| mix(12, @backingInt(kind)),
    };
}

fn equalpHash(v: Value, depth: u32) u64 {
    // Numbers compare across types under equalp, so they all hash as f64.
    // Adding 0.0 makes -0.0 the 0.0 it is `=` to.
    if (isNumber(v)) return mix(5, @bitCast(toF64(v) + 0.0));
    if (v.isChar()) return mix(6, charLower(v.toChar()));
    // A string hashes as the vector of its characters, which it is equalp to.
    if (heap.isString(v)) {
        var acc: u64 = 7;
        for (heap.asString(v).constSlice()) |c| acc = mix(acc, mix(6, charLower(@intCast(c))));
        return acc;
    }
    if (v.isCons()) {
        if (depth >= MAX_HASH_DEPTH) return 4;
        return mix(equalpHash(heap.car(v), depth + 1), equalpHash(heap.cdr(v), depth + 1));
    }
    if (heap.isArray(v)) {
        if (depth >= MAX_HASH_DEPTH) return 7;
        var acc: u64 = 7;
        for (heap.arrayActive(v)) |element| acc = mix(acc, equalpHash(element, depth + 1));
        return acc;
    }
    if (isStructureInstance(v)) {
        const structure = heap.asStructure(v);
        var acc: u64 = mix(8, structure.name.raw);
        if (depth >= MAX_HASH_DEPTH) return acc;
        for (structure.constSlice()) |slot| acc = mix(acc, equalpHash(slot, depth + 1));
        return acc;
    }
    if (isTable(v)) {
        const table = heap.asHashTable(v);
        return mix(9, mix(@intFromEnum(table.hash_test), table.live_count));
    }
    return v.raw;
}
