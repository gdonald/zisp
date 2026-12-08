const std = @import("std");
const value = @import("value.zig");
const pretty = @import("pretty.zig");
const circle = @import("circle.zig");
const gc = @import("gc.zig");
const build_options = @import("build_options");
const stack_mod = @import("stack.zig");
const Value = value.Value;

pub const Cons = extern struct {
    car: Value,
    cdr: Value,
};

comptime {
    std.debug.assert(@sizeOf(Cons) == 16);
    std.debug.assert(@alignOf(Cons) >= 8);
}

pub const HeapType = enum(u8) {
    string = 0,
    vector = 1,
    hash_table = 2,
    function = 3,
    bignum = 4,
    package = 5,
    pathname = 6,
    stream = 7,
    ratio = 8,
    complex = 9,
    double_float = 11,
    weak_pointer = 12,
    closure = 13,
    structure = 14,
    random_state = 15,
    readtable = 16,
    _,
};

pub const HeapHeader = packed struct(u64) {
    type_tag: HeapType,
    mark: bool = false,
    forwarded: bool = false,
    pinned: bool = false,
    _reserved: u5 = 0,
    size: u48,
};

comptime {
    std.debug.assert(@sizeOf(HeapHeader) == 8);
}

pub const HeapObject = extern struct {
    header: HeapHeader,
};

/// String: one codepoint per element, so indexing and in-place update are
/// constant time at any character width. Storage is held indirectly so an
/// adjustable string can be reallocated without moving the object every
/// other value points at. `len` is the active length, which is the fill
/// pointer when the string has one.
pub const HeapString = extern struct {
    header: HeapHeader,
    len: u64,
    capacity: u64,
    /// The string's own storage. A displaced string has none and leaves
    /// this unread.
    codes: [*]u32,
    /// The string this one is displaced to, or NIL. A displaced string
    /// reads the target's characters from `displaced_offset` on, looked up
    /// on every access so that adjusting the target moves it too.
    displaced_to: Value = .{ .raw = 0 },
    displaced_offset: u64 = 0,
    has_fill_pointer: bool,
    adjustable: bool,
    /// Holds only base characters, which makes it a `base-string`.
    base: bool = false,
    /// Made with element type `nil`, so it holds no character.
    nil_element: bool = false,
    _pad: [4]u8 = @splat(0),

    pub fn isDisplaced(self: *const HeapString) bool {
        return self.displaced_to.raw != 0;
    }

    pub fn elementType(self: *const HeapString) ElementType {
        if (self.nil_element) return .nil;
        return if (self.base) .base_char else .character;
    }

    /// Where the characters start, following any chain of displacement.
    pub fn chars(self: *const HeapString) [*]u32 {
        if (!self.isDisplaced()) return self.codes;
        return asString(self.displaced_to).chars() + @as(usize, @intCast(self.displaced_offset));
    }

    pub fn slice(self: *HeapString) []u32 {
        return self.chars()[0..@intCast(self.len)];
    }
    pub fn constSlice(self: *const HeapString) []const u32 {
        return self.chars()[0..@intCast(self.len)];
    }
    /// Everything the storage can hold, past the fill pointer included.
    pub fn allocated(self: *HeapString) []u32 {
        return self.chars()[0..@intCast(self.capacity)];
    }
};

pub const HeapDoubleFloat = extern struct {
    header: HeapHeader,
    value: f64,
};

/// Exact ratio of two fixnums — for now this only stores the lexeme's
/// literal numerator/denominator. Arithmetic will normalize and promote
/// to bignum when needed.
/// A reference the collector does not follow.
///
/// The referent occupies the second word, which is where a copy leaves
/// its forwarding pointer, so a weak pointer is copied like any other
/// object. Once what it refers to has been reclaimed the slot reads as
/// `BROKEN`, a tag no value a program can make ever carries.
pub const HeapWeakPointer = extern struct {
    header: HeapHeader,
    referent: Value,
};

pub const HeapRatio = extern struct {
    header: HeapHeader,
    /// Both are integers, fixnum or bignum. The denominator is greater
    /// than one and shares no factor with the numerator, so every ratio is
    /// in lowest terms and no ratio ever holds a whole number.
    numerator: Value,
    denominator: Value,
};

/// Stub vector — flat `Value` array. Specialized element types
/// (`(simple-array (unsigned-byte 8) ...)`, etc.) come later; the reader only needs the
/// general T-vector path for `#(...)` literals.
/// What an array's elements are constrained to. Storage is a `Value` slot
/// per element whatever the type; the tag restricts what may be written
/// and is what `array-element-type` reports.
pub const ElementType = enum(u8) { t = 0, character = 1, bit = 2, unsigned_byte_8 = 3, base_char = 4, nil = 5 };

/// Array of any rank, including vectors. Dimensions and elements are held
/// indirectly so `adjust-array` can resize either without moving the
/// object. A displaced array has no storage of its own and indexes into
/// its target, which may itself be displaced.
/// The value of `array-rank-limit`.
pub const ARRAY_RANK_LIMIT: i64 = 128;

pub const HeapArray = extern struct {
    header: HeapHeader,
    rank: u32,
    element_type: ElementType,
    adjustable: bool,
    has_fill_pointer: bool,
    _pad: u8 = 0,
    /// Active length of a vector with a fill pointer; unread otherwise.
    fill_pointer: u64,
    displaced_to: Value,
    displaced_offset: u64,
    dims: [*]u64,
    storage: [*]Value,
    storage_len: u64,

    pub fn dimensions(self: *const HeapArray) []u64 {
        return self.dims[0..self.rank];
    }

    pub fn totalSize(self: *const HeapArray) usize {
        var total: usize = 1;
        for (self.dimensions()) |d| total *= @intCast(d);
        return total;
    }

    /// Elements a sequence operation sees: up to the fill pointer when
    /// there is one, the whole array otherwise.
    pub fn activeLen(self: *const HeapArray) usize {
        if (self.has_fill_pointer) return @intCast(self.fill_pointer);
        return self.totalSize();
    }
};

/// What a stream is attached to.
pub const StreamKind = enum(u8) { file, string, console, pretty, two_way, broadcast, synonym, concatenated, echo };

/// Which operations a stream allows.
pub const StreamDirection = enum(u8) { input, output, io, probe };

/// What a stream's elements are. An integer element is `byte_bits` wide.
pub const StreamElement = enum(u8) { character, unsigned_byte, signed_byte, base_char, nil };

/// How characters are encoded in a file stream's bytes.
pub const ExternalFormat = enum(u8) { utf8, latin1 };

/// Stream. A file's contents are read in whole on open and written back
/// on close, so a stream holds its bytes rather than a live cursor into
/// the operating system.
pub const HeapStream = struct {
    header: HeapHeader,
    kind: StreamKind,
    direction: StreamDirection,
    element: StreamElement,
    /// The width of an integer element, which takes whole bytes in a file.
    byte_bits: u16,
    external_format: ExternalFormat,
    is_open: bool,
    /// Where a file stream writes back to, and what `pathname` reports.
    path: Value,
    /// Bytes still to be read, and how far reading has got.
    input: []const u8,
    position: usize,
    /// Bytes written so far, and where the next write lands.
    output: std.ArrayListUnmanaged(u8),
    write_position: usize,
    /// A character handed back by `unread-char`.
    pending: ?u21,
    /// Set when the file this stream renamed should be removed on close.
    delete_on_close: Value,
    /// Recorded layout tokens, for a pretty stream. The text they refer
    /// to lives in `output`, so a token holds an offset and a length
    /// rather than a slice that reallocation could invalidate.
    tokens: std.ArrayListUnmanaged(PrettyToken),
    /// The stream a pretty stream writes to once it has laid itself out,
    /// the output side of a two-way or echo stream, the list of streams a
    /// broadcast stream writes to, and the list a concatenated stream
    /// has still to read, and the symbol a synonym stream names.
    target: Value,
    /// The input side of a two-way or echo stream.
    source: Value,
    /// How many logical blocks are open.
    block_depth: u32,
    /// Labels for `*print-circle*`, when it is on.
    circle: ?*circle.State,
};

/// A layout token as a stream records it. Text is a span of `output`.
pub const PrettyToken = union(enum) {
    text: struct { start: u32, len: u32 },
    newline: pretty.NewlineKind,
    indent: struct { kind: pretty.IndentKind, amount: i64 },
    tab: struct { kind: pretty.TabKind, colnum: u32, colinc: u32 },
    block_start: struct { prefix: Span, per_line: Span, suffix: Span },
    block_end: Span,
};

pub const Span = struct { start: u32, len: u32 };

/// The generator behind `random`. The four words are a Xoshiro256++
/// state, held inline so `make-random-state` can copy one.
pub const HeapRandomState = extern struct {
    header: HeapHeader,
    state: [4]u64,
};

/// A readtable: the vector the reader looks each character up in, laid
/// out by `reader/readtable.zig`, and the case it folds symbol names with.
pub const HeapReadtable = extern struct {
    header: HeapHeader,
    table: Value,
    /// `readtable-case`: 0 upcase, 1 downcase, 2 preserve, 3 invert.
    case: u64,
};

/// Complex number. Both parts are reals of the same kind: either both
/// rational, or both floats of the same format. A rational complex whose
/// imaginary part is zero is collapsed to the real, so one never exists.
pub const HeapComplex = extern struct {
    header: HeapHeader,
    realpart: Value,
    imagpart: Value,
};

/// Arbitrary-precision integer: `std.math.big.int.Const` split into
/// fields. The limbs are allocated separately so a collector can trace the
/// block as a leaf.
pub const HeapBignum = extern struct {
    header: HeapHeader,
    limbs: [*]const std.math.big.Limb,
    len: u64,
    positive: bool,
    _pad: [7]u8 = @splat(0),

    pub fn toConst(self: *const HeapBignum) std.math.big.int.Const {
        return .{ .limbs = self.limbs[0..@intCast(self.len)], .positive = self.positive };
    }
};

/// Physical pathname, held as its six components. A namestring is
/// rendered from them on demand rather than stored, so a pathname built
/// by `make-pathname` and one parsed from text are the same thing.
/// The six components, as the constructors pass them around.
pub const Pathname = struct {
    host: Value,
    device: Value,
    directory: Value,
    name: Value,
    type_: Value,
    version: Value,
    is_logical: bool = false,
};

pub const HeapPathname = extern struct {
    header: HeapHeader,
    host: Value,
    device: Value,
    /// `(:absolute ...)` or `(:relative ...)`, or NIL.
    directory: Value,
    name: Value,
    type_: Value,
    version: Value,
    /// True when the host names a logical host, which changes both the
    /// namestring syntax and what `translate-logical-pathname` does.
    is_logical: bool,
    _pad: [7]u8 = @splat(0),
};

/// `defstruct` instance: the structure name symbol plus a flat slot array.
/// Slot names and their order live on the name symbol's plist, so an
/// instance carries only its values.
pub const HeapStructure = extern struct {
    header: HeapHeader,
    name: Value,
    len: u64,
    pub fn data(self: *HeapStructure) [*]Value {
        const base: [*]u8 = @ptrCast(self);
        return @ptrCast(@alignCast(base + @sizeOf(HeapStructure)));
    }
    pub fn slice(self: *HeapStructure) []Value {
        return self.data()[0..@intCast(self.len)];
    }
    pub fn constSlice(self: *const HeapStructure) []const Value {
        const base: [*]const u8 = @ptrCast(self);
        const ptr: [*]const Value = @ptrCast(@alignCast(base + @sizeOf(HeapStructure)));
        return ptr[0..@intCast(self.len)];
    }
};

/// Which equality predicate a hash table compares keys with.
pub const HashTest = enum(u8) { eq, eql, equal, equalp };

pub const DEFAULT_REHASH_SIZE = Value.fromSingleFloat(1.5);
pub const DEFAULT_REHASH_THRESHOLD = Value.fromSingleFloat(1.0);

/// One key/value pair. A removed pair is left in place and skipped, so the
/// indices held in the bucket lists stay valid.
pub const HashEntry = struct {
    key: Value,
    value: Value,
    live: bool,
};

/// Chained hash table. Entries keep insertion order in one list, and the
/// bucket map holds the indices that share a hash code. Lookups compare
/// with the table's test rather than by raw bits, so `equal` and `equalp`
/// tables work on structure.
pub const HeapHashTable = struct {
    header: HeapHeader,
    hash_test: HashTest,
    /// The `:size` the table was made with, reported by `hash-table-size`.
    requested_size: u64,
    rehash_size: Value,
    rehash_threshold: Value,
    live_count: u64,
    entries: std.ArrayListUnmanaged(HashEntry),
    buckets: std.AutoHashMapUnmanaged(u64, std.ArrayListUnmanaged(u32)),
};

/// All allocation flows through this. For now a bump arena is supplied from
/// outside; a real GC heap will replace the underlying allocator later.
/// Builds a proper list one element at a time, keeping both the list so
/// far and the element being added where a root scan can see them.
pub const ListBuilder = struct {
    heap: *Heap,
    held: stack_mod.Region,
    head: Value,
    tail: Value,

    pub fn append(self: *ListBuilder, v: Value) !void {
        self.held.setItem(1, v);
        const cell = try self.heap.allocCons(v, value.NIL);
        if (self.head.equalsRaw(value.NIL)) {
            self.head = cell;
            self.held.setItem(0, cell);
        } else {
            setCdr(self.heap, self.tail, cell);
        }
        self.tail = cell;
    }

    /// End the list with `v` in the last cdr rather than nil.
    pub fn dot(self: *ListBuilder, v: Value) void {
        if (self.head.equalsRaw(value.NIL)) {
            self.head = v;
            self.held.setItem(0, v);
            return;
        }
        setCdr(self.heap, self.tail, v);
    }

    pub fn finish(self: *ListBuilder) Value {
        self.held.close();
        return self.head;
    }
};

/// What the heap calls to run a collection.
pub const Collector = struct {
    context: *anyopaque,
    run: *const fn (context: *anyopaque) anyerror!void,
};

pub const Heap = struct {
    /// Scratch space for work a native does while it runs, which is not
    /// given back one allocation at a time.
    allocator: std.mem.Allocator,
    /// Payload arrays (string characters, array storage, bignum limbs)
    /// and the collections objects own come from here, and go back when
    /// the object that owns them is reclaimed.
    storage: std.mem.Allocator,
    /// Objects themselves come from here, so a sweep can walk them.
    objects: gc.Allocator,
    /// Set once an evaluator is driving this heap.
    collector: ?Collector = null,
    /// Collect every this many allocations. A value a Zig local holds
    /// without rooting is then reclaimed under it rather than surviving
    /// by luck.
    torture: u32 = build_options.gc_torture,
    since_torture: u32 = 0,
    collecting: bool = false,
    /// Values held by whatever is running: call arguments, and anything
    /// a Zig function keeps across an allocation.
    stack: stack_mod.Stack,

    pub fn init(allocator: std.mem.Allocator) Heap {
        return initSplit(allocator, allocator);
    }

    /// A heap whose scratch space and object storage come from different
    /// allocators.
    pub fn initSplit(scratch: std.mem.Allocator, storage: std.mem.Allocator) Heap {
        return .{
            .allocator = scratch,
            .storage = storage,
            .objects = gc.Allocator.init(scratch),
            .stack = stack_mod.Stack.init(scratch),
        };
    }

    /// Hold values where a root scan can see them:
    ///
    ///     var held = heap.protect();
    ///     defer held.close();
    ///     try held.push(v);
    pub fn protect(self: *Heap) stack_mod.Region {
        return self.stack.open();
    }

    /// What runs ahead of every allocation: a collection when young
    /// space has run out, and another when torture is on so what comes
    /// back is safe until the next one.
    fn beforeAllocation(self: *Heap) void {
        self.maybeReclaim();
        self.maybeTorture();
    }

    /// Reclaim the nursery in place once it has spilled into the tenured
    /// space. This runs between allocations rather than at a top level
    /// form, so nothing moves: a form that allocates for a long time
    /// keeps reusing the nursery instead of spilling all of what it
    /// makes.
    fn maybeReclaim(self: *Heap) void {
        if (self.collecting) return;
        if (!self.objects.nurseryDue()) return;
        const collector = self.collector orelse return;
        self.collecting = true;
        defer self.collecting = false;
        collector.run(collector.context) catch self.objects.postponeCollection();
    }

    fn maybeTorture(self: *Heap) void {
        if (self.torture == 0 or self.collecting) return;
        const collector = self.collector orelse return;
        self.since_torture += 1;
        if (self.since_torture < self.torture) return;
        self.since_torture = 0;
        self.collecting = true;
        defer self.collecting = false;
        collector.run(collector.context) catch {};
    }

    pub fn deinit(self: *Heap) void {
        // With nothing marked, the sweep finalizes every object and gives
        // back the storage each one owns.
        self.objects.clearMarks();
        self.objects.sweep(.everything, .{ .context = self, .run = finalizeObject });
        self.stack.deinit();
        self.objects.deinit();
    }

    /// Give back the storage of every object in the nursery that the
    /// evacuation did not copy, ahead of the nursery being reset.
    pub fn finalizeNursery(self: *Heap) void {
        self.objects.finalizeNursery(.{ .context = self, .run = finalizeObject });
    }

    /// Space for one object of type `T`, taken from the object regions.
    fn create(self: *Heap, comptime T: type) !*T {
        self.beforeAllocation();
        const bytes = try self.objects.alloc(@sizeOf(T));
        return @ptrCast(@alignCast(bytes.ptr));
    }

    /// Space for an object with a variable-length tail, such as a
    /// structure's slots.
    fn createSized(self: *Heap, total: usize) ![]align(gc.ALIGNMENT) u8 {
        self.beforeAllocation();
        return self.objects.alloc(total);
    }

    /// A block for a headed object the caller fills in. A collection may
    /// run first, so anything the caller is about to store has to be
    /// rooted.
    pub fn allocObject(self: *Heap, total: usize) ![]align(gc.ALIGNMENT) u8 {
        return self.createSized(total);
    }

    pub fn allocCons(self: *Heap, car_v: Value, cdr_v: Value) !Value {
        // The values going in are held for the allocation, which is a
        // point a collection can happen at.
        var held = self.protect();
        defer held.close();
        try held.push(car_v);
        try held.push(cdr_v);
        self.beforeAllocation();
        const bytes = try self.objects.allocCons();
        const cell: *Cons = @ptrCast(@alignCast(bytes.ptr));
        cell.* = .{ .car = car_v, .cdr = cdr_v };
        return Value.fromConsAddr(@intFromPtr(cell));
    }

    /// A proper list of `items`, or `items` ending in `tail`. Each cell
    /// is rooted as it is built, so the part already built survives a
    /// collection that the next cell's allocation sets off.
    pub fn list(self: *Heap, items: []const Value) !Value {
        return self.listWithTail(items, value.NIL);
    }

    pub fn listWithTail(self: *Heap, items: []const Value, tail: Value) !Value {
        var held = self.protect();
        defer held.close();
        // The items come in a Zig array, which a root scan cannot see.
        try held.push(tail);
        for (items) |item| try held.push(item);
        var result = tail;
        var i = items.len;
        while (i > 0) {
            i -= 1;
            result = try self.allocCons(items[i], result);
            held.setItem(0, result);
        }
        return result;
    }

    /// Build a list front to back, holding what is built so far.
    pub fn listBuilder(self: *Heap) ListBuilder {
        var builder = ListBuilder{
            .heap = self,
            .held = self.protect(),
            .head = value.NIL,
            .tail = value.NIL,
        };
        // Slot 0 is the list so far, slot 1 whatever is being added.
        builder.held.push(value.NIL) catch unreachable;
        builder.held.push(value.NIL) catch unreachable;
        return builder;
    }

    /// A string decoded from UTF-8. This is the constructor for text that
    /// arrives as bytes: source literals, file contents, symbol names.
    /// Invalid bytes are taken as Latin-1 so no input is rejected here.
    pub fn allocString(self: *Heap, bytes: []const u8) !Value {
        const v = try self.allocStringUninitialized(utf8Length(bytes));
        var out = asString(v).slice();
        var i: usize = 0;
        var o: usize = 0;
        while (i < bytes.len) : (o += 1) {
            const width = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 1;
            if (i + width > bytes.len) {
                out[o] = bytes[i];
                i += 1;
                continue;
            }
            out[o] = std.unicode.utf8Decode(bytes[i .. i + width]) catch bytes[i];
            i += if (std.unicode.utf8Decode(bytes[i .. i + width])) |_| width else |_| 1;
        }
        return v;
    }

    /// How many characters `bytes` decodes to under the same rule.
    fn utf8Length(bytes: []const u8) usize {
        var count: usize = 0;
        var i: usize = 0;
        while (i < bytes.len) : (count += 1) {
            const width = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 1;
            if (i + width > bytes.len) {
                i += 1;
                continue;
            }
            i += if (std.unicode.utf8Decode(bytes[i .. i + width])) |_| width else |_| 1;
        }
        return count;
    }

    /// A string of `len` characters whose contents the caller fills in.
    pub fn allocStringUninitialized(self: *Heap, len: usize) !Value {
        return self.allocStringWithCapacity(len, len);
    }

    /// A string whose storage holds `capacity` characters, of which the
    /// first `len` are live. Room past `len` is what `vector-push-extend`
    /// fills in.
    pub fn allocStringWithCapacity(self: *Heap, len: usize, capacity: usize) !Value {
        const obj = try self.create(HeapString);
        const codes = try self.storage.alloc(u32, capacity);
        obj.* = .{
            .header = .{ .type_tag = .string, .size = @sizeOf(HeapString) },
            .len = len,
            .capacity = capacity,
            .codes = codes.ptr,
            .has_fill_pointer = false,
            .adjustable = false,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    /// A string holding exactly these codepoints.
    pub fn allocStringFromChars(self: *Heap, codes: []const u32) !Value {
        const v = try self.allocStringUninitialized(codes.len);
        if (codes.len != 0) @memcpy(asString(v).slice(), codes);
        return v;
    }

    /// Replace a string's storage, keeping the object identity every other
    /// value already points at.
    pub fn resizeString(self: *Heap, v: Value, capacity: usize) !void {
        const s = asString(v);
        const codes = try self.storage.alloc(u32, capacity);
        const keep = @min(s.capacity, capacity);
        @memcpy(codes[0..keep], s.allocated()[0..keep]);
        if (!s.isDisplaced()) self.storage.free(s.allocated());
        s.codes = codes.ptr;
        s.capacity = capacity;
        s.displaced_to = .{ .raw = 0 };
    }

    pub fn allocDoubleFloat(self: *Heap, x: f64) !Value {
        const obj = try self.create(HeapDoubleFloat);
        obj.* = .{
            .header = .{ .type_tag = .double_float, .size = @sizeOf(HeapDoubleFloat) },
            .value = x,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    /// A reference a collection does not follow. What it refers to is
    /// reclaimed as if nothing held it, and the pointer is left broken.
    pub fn allocWeakPointer(self: *Heap, referent: Value) !Value {
        var held = self.protect();
        defer held.close();
        try held.push(referent);
        const obj = try self.create(HeapWeakPointer);
        obj.* = .{
            .header = .{ .type_tag = .weak_pointer, .size = @sizeOf(HeapWeakPointer) },
            .referent = referent,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    pub fn allocRatio(self: *Heap, num: Value, den: Value) !Value {
        var held = self.protect();
        defer held.close();
        try held.push(num);
        try held.push(den);
        const obj = try self.create(HeapRatio);
        obj.* = .{
            .header = .{ .type_tag = .ratio, .size = @sizeOf(HeapRatio) },
            .numerator = num,
            .denominator = den,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    pub fn allocHashTable(self: *Heap) !Value {
        return self.allocHashTableWith(.eql, 16, DEFAULT_REHASH_SIZE, DEFAULT_REHASH_THRESHOLD);
    }

    pub fn allocHashTableWith(
        self: *Heap,
        hash_test: HashTest,
        requested_size: u64,
        rehash_size: Value,
        rehash_threshold: Value,
    ) !Value {
        const obj = try self.create(HeapHashTable);
        obj.* = .{
            .header = .{ .type_tag = .hash_table, .size = @sizeOf(HeapHashTable) },
            .hash_test = hash_test,
            .requested_size = requested_size,
            .rehash_size = rehash_size,
            .rehash_threshold = rehash_threshold,
            .live_count = 0,
            .entries = .empty,
            .buckets = .{},
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    /// A simple vector: rank one, element type T, no fill pointer, not
    /// adjustable, not displaced.
    pub fn allocVector(self: *Heap, elements: []const Value) !Value {
        var held = self.protect();
        defer held.close();
        for (elements) |element| try held.push(element);
        const v = try self.allocArray(&.{elements.len}, .t);
        @memcpy(asArray(v).storage[0..elements.len], elements);
        return v;
    }

    /// An array of the given dimensions with its own storage, every slot
    /// left as NIL.
    pub fn allocArray(self: *Heap, sizes: []const usize, element_type: ElementType) !Value {
        const obj = try self.create(HeapArray);
        const dims = try self.storage.alloc(u64, sizes.len);
        var total: usize = 1;
        for (sizes, dims) |size, *d| {
            d.* = size;
            total *= size;
        }
        const storage = try self.storage.alloc(Value, total);
        @memset(storage, value.NIL);
        obj.* = .{
            .header = .{ .type_tag = .vector, .size = @sizeOf(HeapArray) },
            .rank = @intCast(sizes.len),
            .element_type = element_type,
            .adjustable = false,
            .has_fill_pointer = false,
            .fill_pointer = 0,
            .displaced_to = value.NIL,
            .displaced_offset = 0,
            .dims = dims.ptr,
            .storage = storage.ptr,
            .storage_len = total,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    /// Give an array new dimensions, preserving the elements that still
    /// fit in row-major order. A displaced array gets storage of its own,
    /// starting with the elements it was displaced to.
    pub fn resizeArray(self: *Heap, v: Value, sizes: []const usize) !void {
        const a = asArray(v);
        const dims = try self.storage.alloc(u64, sizes.len);
        var total: usize = 1;
        for (sizes, dims) |size, *d| {
            d.* = size;
            total *= size;
        }
        const storage = try self.storage.alloc(Value, total);
        @memset(storage, value.NIL);
        const old = arrayElements(v);
        const keep = @min(old.len, total);
        @memcpy(storage[0..keep], old[0..keep]);
        self.storage.free(a.dims[0..a.rank]);
        self.storage.free(a.storage[0..@intCast(a.storage_len)]);
        a.rank = @intCast(sizes.len);
        a.dims = dims.ptr;
        a.storage = storage.ptr;
        a.storage_len = total;
        a.displaced_to = value.NIL;
        a.displaced_offset = 0;
    }

    /// A bignum holding a copy of `n`'s limbs. The copy is made before
    /// the object is, since making it can reclaim the bignum `n` reads.
    pub fn allocBignum(self: *Heap, n: std.math.big.int.Const) !Value {
        const limbs = try self.storage.dupe(std.math.big.Limb, n.limbs);
        errdefer self.storage.free(limbs);
        const obj = try self.create(HeapBignum);
        obj.* = .{
            .header = .{ .type_tag = .bignum, .size = @sizeOf(HeapBignum) },
            .limbs = limbs.ptr,
            .len = n.limbs.len,
            .positive = n.positive,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    pub fn allocStream(self: *Heap, stream: HeapStream) !Value {
        var held = self.protect();
        defer held.close();
        try held.push(stream.path);
        try held.push(stream.delete_on_close);
        try held.push(stream.target);
        try held.push(stream.source);
        const obj = try self.create(HeapStream);
        obj.* = stream;
        obj.header = .{ .type_tag = .stream, .size = @sizeOf(HeapStream) };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    pub fn allocRandomState(self: *Heap, state: [4]u64) !Value {
        const obj = try self.create(HeapRandomState);
        obj.* = .{
            .header = .{ .type_tag = .random_state, .size = @sizeOf(HeapRandomState) },
            .state = state,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    pub fn allocReadtable(self: *Heap, table: Value, case: u64) !Value {
        var held = self.protect();
        defer held.close();
        try held.push(table);
        const obj = try self.create(HeapReadtable);
        obj.* = .{
            .header = .{ .type_tag = .readtable, .size = @sizeOf(HeapReadtable) },
            .table = table,
            .case = case,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    pub fn allocComplex(self: *Heap, realpart: Value, imagpart: Value) !Value {
        var held = self.protect();
        defer held.close();
        try held.push(realpart);
        try held.push(imagpart);
        const obj = try self.create(HeapComplex);
        obj.* = .{
            .header = .{ .type_tag = .complex, .size = @sizeOf(HeapComplex) },
            .realpart = realpart,
            .imagpart = imagpart,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    pub fn allocPathname(self: *Heap, components: Pathname) !Value {
        var held = self.protect();
        defer held.close();
        for ([_]Value{
            components.host,
            components.device,
            components.directory,
            components.name,
            components.type_,
            components.version,
        }) |component| {
            try held.push(component);
        }
        const obj = try self.create(HeapPathname);
        obj.* = .{
            .header = .{ .type_tag = .pathname, .size = @sizeOf(HeapPathname) },
            .host = components.host,
            .device = components.device,
            .directory = components.directory,
            .name = components.name,
            .type_ = components.type_,
            .version = components.version,
            .is_logical = components.is_logical,
        };
        return Value.fromHeapAddr(@intFromPtr(obj));
    }

    /// Reclaim every object left unmarked. What each dead object holds
    /// outside the collected heap goes with it.
    pub fn sweep(self: *Heap, extent: gc.Allocator.Extent) void {
        self.objects.sweep(extent, .{ .context = self, .run = finalizeObject });
    }

    pub fn allocStructure(self: *Heap, name: Value, slots: []const Value) !Value {
        var held = self.protect();
        defer held.close();
        try held.push(name);
        for (slots) |slot| try held.push(slot);
        const total = @sizeOf(HeapStructure) + slots.len * @sizeOf(Value);
        const buf = try self.createSized(total);
        const obj: *HeapStructure = @ptrCast(buf.ptr);
        obj.* = .{
            .header = .{ .type_tag = .structure, .size = @intCast(total) },
            .name = name,
            .len = slots.len,
        };
        if (slots.len != 0) @memcpy(obj.slice(), slots);
        return Value.fromHeapAddr(@intFromPtr(obj));
    }
};

/// Release what a dead object holds on the host allocator. The object's
/// own bytes go back to the region it came from, so only what it points
/// at is dealt with here.
fn finalizeObject(context: *anyopaque, object: [*]align(gc.ALIGNMENT) u8) void {
    const self: *Heap = @ptrCast(@alignCast(context));
    const obj: *HeapObject = @ptrCast(@alignCast(object));
    // A copy the evacuation made owns the storage now.
    if (obj.header.forwarded) return;
    switch (obj.header.type_tag) {
        .string => {
            const text: *HeapString = @ptrCast(obj);
            // A displaced string borrows its target's storage.
            if (!text.isDisplaced()) self.storage.free(text.allocated());
        },
        .vector => {
            const array: *HeapArray = @ptrCast(obj);
            self.storage.free(array.dims[0..array.rank]);
            self.storage.free(array.storage[0..@intCast(array.storage_len)]);
        },
        .bignum => {
            const big: *HeapBignum = @ptrCast(obj);
            self.storage.free(@constCast(big.limbs[0..@intCast(big.len)]));
        },
        .hash_table => {
            const table: *HeapHashTable = @ptrCast(@alignCast(obj));
            var buckets = table.buckets.valueIterator();
            while (buckets.next()) |bucket| bucket.deinit(self.storage);
            table.buckets.deinit(self.storage);
            table.entries.deinit(self.storage);
        },
        .stream => {
            const stream: *HeapStream = @ptrCast(@alignCast(obj));
            stream.output.deinit(self.storage);
            stream.tokens.deinit(self.storage);
            if (stream.circle) |state| {
                state.deinit(self.storage);
                self.storage.destroy(state);
            }
        },
        else => {},
    }
}

/// Inspect the type tag of a heap-allocated value.
pub fn heapType(v: Value) HeapType {
    const obj: *const HeapObject = @ptrFromInt(v.toHeapAddr());
    checkLive(v.toHeapAddr());
    return obj.header.type_tag;
}

pub fn asString(v: Value) *HeapString {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn asDoubleFloat(v: Value) *HeapDoubleFloat {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn asRatio(v: Value) *HeapRatio {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn asWeakPointer(v: Value) *HeapWeakPointer {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn isWeakPointer(v: Value) bool {
    return v.isHeap() and heapType(v) == .weak_pointer;
}

pub fn asArray(v: Value) *HeapArray {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn isArray(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .vector;
}

/// The elements a sequence operation sees: the array's storage clipped to
/// its fill pointer when it has one.
pub fn arrayActive(v: Value) []Value {
    return arrayElements(v)[0..asArray(v).activeLen()];
}

/// The storage slots an array's elements live in, following any chain of
/// displacement to the array that owns them.
pub fn arrayElements(v: Value) []Value {
    const a = asArray(v);
    const total = a.totalSize();
    var base = a;
    var offset: usize = 0;
    while (!base.displaced_to.equalsRaw(value.NIL)) {
        offset += @intCast(base.displaced_offset);
        base = asArray(base.displaced_to);
    }
    return base.storage[offset .. offset + total];
}

pub fn asBignum(v: Value) *HeapBignum {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn asStream(v: Value) *HeapStream {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn isStream(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .stream;
}

pub fn asRandomState(v: Value) *HeapRandomState {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn isRandomState(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .random_state;
}

pub fn asReadtable(v: Value) *HeapReadtable {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn isReadtable(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .readtable;
}

pub fn asComplex(v: Value) *HeapComplex {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn isComplex(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .complex;
}

pub fn isSingleFloat(v: Value) bool {
    return v.isSingleFloat();
}

pub fn isDoubleFloat(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .double_float;
}

pub fn isRatio(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .ratio;
}

pub fn isBignum(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .bignum;
}

pub fn asPathname(v: Value) *HeapPathname {
    return @ptrFromInt(v.toHeapAddr());
}

/// A string's characters encoded as UTF-8, for the boundaries that deal
/// in bytes: filesystem paths, package names, symbol names.
pub fn stringUtf8Alloc(allocator: std.mem.Allocator, v: Value) ![]u8 {
    const codes = asString(v).constSlice();
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (codes) |code| {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(@intCast(code), &buf) catch {
            try out.append(allocator, '?');
            continue;
        };
        try out.appendSlice(allocator, buf[0..n]);
    }
    return out.toOwnedSlice(allocator);
}

pub fn isString(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .string;
}

pub fn isPathname(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .pathname;
}

pub fn asStructure(v: Value) *HeapStructure {
    return @ptrFromInt(v.toHeapAddr());
}

pub fn isStructure(v: Value) bool {
    return v.tag() == .heap and heapType(v) == .structure;
}

pub fn asHashTable(v: Value) *HeapHashTable {
    return @ptrFromInt(v.toHeapAddr());
}

/// Abort on a cons the collector has already reclaimed. This is what
/// catches a Zig local holding a value nothing rooted.
pub fn checkStoredValue(v: Value) void {
    checkStored(v);
}

/// Abort when a value about to be stored is already reclaimed, which
/// points at whoever held it without rooting it.
fn checkStored(v: Value) void {
    if (!gc.checked) return;
    const address = if (v.isCons())
        v.toConsAddr()
    else if (v.tag() == .heap)
        v.toHeapAddr()
    else
        return;
    checkLive(address);
}

fn checkLive(address: usize) void {
    if (gc.checked and gc.isPoisoned(address)) {
        const words: [*]const u64 = @ptrFromInt(address);
        std.debug.panic(
            "use of a reclaimed object at 0x{x} words 0x{x} 0x{x}",
            .{ address, words[0], words[1] },
        );
    }
}

pub fn car(v: Value) Value {
    const cell: *const Cons = @ptrFromInt(v.toConsAddr());
    checkLive(v.toConsAddr());
    return cell.car;
}

pub fn cdr(v: Value) Value {
    const cell: *const Cons = @ptrFromInt(v.toConsAddr());
    checkLive(v.toConsAddr());
    return cell.cdr;
}

/// The address an object-holding value points at, or null for one that
/// points at nothing in the heap.
fn heapAddress(v: Value) ?usize {
    if (v.isCons()) return v.toConsAddr();
    if (v.tag() == .heap) return v.toHeapAddr();
    return null;
}

/// Note that `container` now refers to `stored`. A tenured object that
/// starts pointing at a young one is the case a collection cannot find
/// on its own, so the card the container sits on is marked.
pub inline fn writeBarrier(h: *Heap, container: Value, stored: Value) void {
    const target = heapAddress(stored) orelse return;
    const holder = heapAddress(container) orelse return;
    h.objects.noteWrite(holder, target);
}

pub fn setCar(h: *Heap, v: Value, new_car: Value) void {
    const cell: *Cons = @ptrFromInt(v.toConsAddr());
    checkLive(v.toConsAddr());
    checkStored(new_car);
    cell.car = new_car;
    writeBarrier(h, v, new_car);
}

pub fn setCdr(h: *Heap, v: Value, new_cdr: Value) void {
    const cell: *Cons = @ptrFromInt(v.toConsAddr());
    checkLive(v.toConsAddr());
    checkStored(new_cdr);
    cell.cdr = new_cdr;
    writeBarrier(h, v, new_cdr);
}

/// Store into one indexed slot of a heap object: an array element, a
/// structure slot, or a hash-table entry's value. Together with `setCar`
/// and `setCdr` this is where every Value written into an existing object
/// goes, so the barrier above sees all of them.
///
/// A symbol's cells are not slots in this sense: symbols live in the
/// interner's arena and every one of them is scanned as a root.
pub fn setSlot(h: *Heap, container: Value, index: usize, v: Value) void {
    checkStored(v);
    switch (heapType(container)) {
        .vector => arrayElements(container)[index] = v,
        .structure => asStructure(container).slice()[index] = v,
        .hash_table => asHashTable(container).entries.items[index].value = v,
        else => unreachable,
    }
    writeBarrier(h, container, v);
}
