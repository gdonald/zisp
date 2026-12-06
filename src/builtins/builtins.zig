const std = @import("std");
const value = @import("../runtime/value.zig");
const heap = @import("../runtime/heap.zig");
const symbol_mod = @import("../runtime/symbol.zig");
const printer = @import("../runtime/printer.zig");
const eval_mod = @import("../eval/eval.zig");
const function = @import("../eval/function.zig");
const env_mod = @import("../eval/env.zig");

pub const system = @import("system.zig");
pub const readtables = @import("readtables.zig");

pub const registerSystem = system.registerSystem;
pub const packages = @import("packages.zig");
pub const pathnames = @import("pathnames.zig");
const files = @import("files.zig");
const fs = @import("fs.zig");
pub const strings = @import("strings.zig");
pub const sequences = @import("sequences.zig");
pub const arrays = @import("arrays.zig");
pub const hash_tables = @import("hash_tables.zig");
pub const numbers = @import("numbers.zig");
pub const characters = @import("characters.zig");
pub const streams = @import("streams.zig");
pub const types = @import("types.zig");
pub const format = @import("format.zig");
pub const pprint = @import("pprint.zig");
pub const gc = @import("gc.zig");
pub const registerGc = gc.registerGc;
const equality = @import("../runtime/equality.zig");
const instances = @import("instances.zig");
const frames = @import("frames.zig");
pub const image = @import("image.zig");
const compiler = @import("compiler.zig");
const ffi = @import("ffi.zig");
const zig_bridge = @import("zig.zig");

const Value = value.Value;
const Evaluator = eval_mod.Evaluator;
const Error = function.NativeError;

fn evaluator(p: *anyopaque) *Evaluator {
    return Evaluator.fromOpaque(p);
}

fn boolv(b: bool) Value {
    return if (b) value.T else value.NIL;
}

fn isNil(v: Value) bool {
    return v.equalsRaw(value.NIL);
}

const Cxr = struct { name: []const u8, seq: []const u8 };

const cxr_table = [_]Cxr{
    .{ .name = "CAAR", .seq = "aa" },     .{ .name = "CADR", .seq = "ad" },
    .{ .name = "CDAR", .seq = "da" },     .{ .name = "CDDR", .seq = "dd" },
    .{ .name = "CAAAR", .seq = "aaa" },   .{ .name = "CAADR", .seq = "aad" },
    .{ .name = "CADAR", .seq = "ada" },   .{ .name = "CADDR", .seq = "add" },
    .{ .name = "CDAAR", .seq = "daa" },   .{ .name = "CDADR", .seq = "dad" },
    .{ .name = "CDDAR", .seq = "dda" },   .{ .name = "CDDDR", .seq = "ddd" },
    .{ .name = "CAAAAR", .seq = "aaaa" }, .{ .name = "CAAADR", .seq = "aaad" },
    .{ .name = "CAADAR", .seq = "aada" }, .{ .name = "CAADDR", .seq = "aadd" },
    .{ .name = "CADAAR", .seq = "adaa" }, .{ .name = "CADADR", .seq = "adad" },
    .{ .name = "CADDAR", .seq = "adda" }, .{ .name = "CADDDR", .seq = "addd" },
    .{ .name = "CDAAAR", .seq = "daaa" }, .{ .name = "CDAADR", .seq = "daad" },
    .{ .name = "CDADAR", .seq = "dada" }, .{ .name = "CDADDR", .seq = "dadd" },
    .{ .name = "CDDAAR", .seq = "ddaa" }, .{ .name = "CDDADR", .seq = "ddad" },
    .{ .name = "CDDDAR", .seq = "ddda" }, .{ .name = "CDDDDR", .seq = "dddd" },
};

const ordinals = [_][]const u8{
    "FIRST", "SECOND",  "THIRD",  "FOURTH", "FIFTH",
    "SIXTH", "SEVENTH", "EIGHTH", "NINTH",  "TENTH",
};

/// Every native and the state the boot sources start from, and then the
/// boot sources.
pub fn registerStandard(ev: *Evaluator) !void {
    try registerNatives(ev);
    try loadBootSources(ev);
    try markStandardConstants(ev);
}

/// The constant variables CLHS 1.9 names, which `constantp` is true of.
const STANDARD_CONSTANTS = [_][]const u8{
    "ARRAY-DIMENSION-LIMIT",                  "ARRAY-RANK-LIMIT",                       "ARRAY-TOTAL-SIZE-LIMIT",
    "BOOLE-1",                                "BOOLE-2",                                "BOOLE-AND",
    "BOOLE-ANDC1",                            "BOOLE-ANDC2",                            "BOOLE-C1",
    "BOOLE-C2",                               "BOOLE-CLR",                              "BOOLE-EQV",
    "BOOLE-IOR",                              "BOOLE-NAND",                             "BOOLE-NOR",
    "BOOLE-ORC1",                             "BOOLE-ORC2",                             "BOOLE-SET",
    "BOOLE-XOR",                              "CALL-ARGUMENTS-LIMIT",                   "CHAR-CODE-LIMIT",
    "DOUBLE-FLOAT-EPSILON",                   "DOUBLE-FLOAT-NEGATIVE-EPSILON",          "INTERNAL-TIME-UNITS-PER-SECOND",
    "LAMBDA-LIST-KEYWORDS",                   "LAMBDA-PARAMETERS-LIMIT",                "LEAST-NEGATIVE-DOUBLE-FLOAT",
    "LEAST-NEGATIVE-LONG-FLOAT",              "LEAST-NEGATIVE-NORMALIZED-DOUBLE-FLOAT", "LEAST-NEGATIVE-NORMALIZED-LONG-FLOAT",
    "LEAST-NEGATIVE-NORMALIZED-SHORT-FLOAT",  "LEAST-NEGATIVE-NORMALIZED-SINGLE-FLOAT", "LEAST-NEGATIVE-SHORT-FLOAT",
    "LEAST-NEGATIVE-SINGLE-FLOAT",            "LEAST-POSITIVE-DOUBLE-FLOAT",            "LEAST-POSITIVE-LONG-FLOAT",
    "LEAST-POSITIVE-NORMALIZED-DOUBLE-FLOAT", "LEAST-POSITIVE-NORMALIZED-LONG-FLOAT",   "LEAST-POSITIVE-NORMALIZED-SHORT-FLOAT",
    "LEAST-POSITIVE-NORMALIZED-SINGLE-FLOAT", "LEAST-POSITIVE-SHORT-FLOAT",             "LEAST-POSITIVE-SINGLE-FLOAT",
    "LONG-FLOAT-EPSILON",                     "LONG-FLOAT-NEGATIVE-EPSILON",            "MOST-NEGATIVE-DOUBLE-FLOAT",
    "MOST-NEGATIVE-FIXNUM",                   "MOST-NEGATIVE-LONG-FLOAT",               "MOST-NEGATIVE-SHORT-FLOAT",
    "MOST-NEGATIVE-SINGLE-FLOAT",             "MOST-POSITIVE-DOUBLE-FLOAT",             "MOST-POSITIVE-FIXNUM",
    "MOST-POSITIVE-LONG-FLOAT",               "MOST-POSITIVE-SHORT-FLOAT",              "MOST-POSITIVE-SINGLE-FLOAT",
    "MULTIPLE-VALUES-LIMIT",                  "NIL",                                    "PI",
    "SHORT-FLOAT-EPSILON",                    "SHORT-FLOAT-NEGATIVE-EPSILON",           "SINGLE-FLOAT-EPSILON",
    "SINGLE-FLOAT-NEGATIVE-EPSILON",          "T",
};

/// Mark the standard constants, once every one has its value.
fn markStandardConstants(ev: *Evaluator) !void {
    for (STANDARD_CONSTANTS) |name| symbol_mod.symbol(try ev.interner.intern(name)).constant = true;
}

/// Every native and the state the boot sources start from, which is
/// what a saved image is loaded on top of.
pub fn registerNatives(ev: *Evaluator) !void {
    _ = try ev.defineNative("CONS", &consFn);
    _ = try ev.defineNative("CAR", &carFn);
    _ = try ev.defineNative("CDR", &cdrFn);
    inline for (cxr_table) |entry| {
        _ = try ev.defineNative(entry.name, makeCxr(entry.seq));
    }
    inline for (ordinals, 0..) |nm, idx| {
        _ = try ev.defineNative(nm, makeNth(idx));
    }
    _ = try ev.defineNative("NTH", &nthFn);
    _ = try ev.defineNative("NTHCDR", &nthcdrFn);

    _ = try ev.defineNative("LIST", &listFn);
    _ = try ev.defineNative("LIST*", &listStarFn);
    _ = try ev.defineNative("APPEND", &appendFn);
    _ = try ev.defineNative("LENGTH", &lengthFn);

    _ = try ev.defineNative("EQ", &eqFn);
    _ = try ev.defineNative("EQL", &eqlFn);
    _ = try ev.defineNative("EQUAL", &equalFn);
    _ = try ev.defineNative("EQUALP", &equalpFn);

    _ = try ev.defineNative("ATOM", &atomFn);
    _ = try ev.defineNative("CONSP", &conspFn);
    _ = try ev.defineNative("LISTP", &listpFn);
    _ = try ev.defineNative("NULL", &nullFn);
    _ = try ev.defineNative("ENDP", &endpFn);
    _ = try ev.defineNative("SYMBOLP", &symbolpFn);
    _ = try ev.defineNative("FUNCTIONP", &functionpFn);
    _ = try ev.defineNative("NUMBERP", &numberpFn);
    _ = try ev.defineNative("STRINGP", &stringpFn);

    _ = try ev.defineNative("NOT", &notFn);

    _ = try ev.defineNative("FUNCALL", &funcallFn);
    _ = try ev.defineNative("APPLY", &applyFn);
    _ = try ev.defineNative("MACRO-FUNCTION", &macroFunctionFn);
    _ = try ev.defineNative("EVAL", &evalFn);
    _ = try ev.defineNative("GENSYM", &gensymFn);
    _ = try ev.defineNative("GENTEMP", &gentempFn);

    const counter_sym = try ev.interner.intern("*GENSYM-COUNTER*");
    symbol_mod.symbol(counter_sym).special = true;
    if (symbol_mod.symbol(counter_sym).value_cell.equalsRaw(value.SPECIAL_UNBOUND)) {
        symbol_mod.symbol(counter_sym).value_cell = Value.fromFixnum(1);
    }

    _ = try ev.defineNative("MAPCAR", &mapcarFn);
    _ = try ev.defineNative("MAPC", &mapcFn);
    _ = try ev.defineNative("MAPCAN", &mapcanFn);
    _ = try ev.defineNative("ERROR", &errorFn);
    _ = try ev.defineNative("%RAISE-CONDITION", &raiseConditionFn);
    _ = try ev.defineNative("%LAST-ERROR-SYMBOL", &lastErrorSymbolFn);
    _ = try ev.defineNative("%LAST-TYPE-MISMATCH", &lastTypeMismatchFn);
    _ = try ev.defineNative("%LAST-ERROR-STREAM", &lastErrorStreamFn);
    _ = try ev.defineNative("%LAST-ERROR-PATHNAME", &lastErrorPathnameFn);
    _ = try ev.defineNative("%LAST-ERROR-OBJECT", &lastErrorObjectFn);

    _ = try ev.defineNative("RPLACA", &rplacaFn);
    _ = try ev.defineNative("RPLACD", &rplacdFn);
    _ = try ev.defineNative("GET", &getFn);
    _ = try ev.defineNative("%PUT", &putFn);
    _ = try ev.defineNative("SYMBOL-VALUE", &symbolValueFn);
    _ = try ev.defineNative("%SET-SYMBOL-VALUE", &setSymbolValueFn);
    _ = try ev.defineNative("SYMBOL-FUNCTION", &symbolFunctionFn);
    _ = try ev.defineNative("%SET-SYMBOL-FUNCTION", &setSymbolFunctionFn);
    _ = try ev.defineNative("SYMBOL-PLIST", &symbolPlistFn);
    _ = try ev.defineNative("%SET-SYMBOL-PLIST", &setSymbolPlistFn);
    _ = try ev.defineNative("ELT", &eltFn);
    _ = try ev.defineNative("%SET-ELT", &setEltFn);
    _ = try ev.defineNative("MEMBER", &memberFn);
    _ = try ev.defineNative("ASSOC", &assocFn);
    _ = try ev.defineNative("FBOUNDP", &fboundpFn);
    _ = try ev.defineNative("FDEFINITION", &fdefinitionFn);
    _ = try ev.defineNative("SPECIAL-OPERATOR-P", &specialOperatorPFn);
    _ = try ev.defineNative("%SET-FDEFINITION", &setFdefinitionFn);
    _ = try ev.defineNative("BOUNDP", &boundpFn);
    _ = try ev.defineNative("CONSTANTP", &constantpFn);
    _ = try ev.defineNative("MAKUNBOUND", &makunboundFn);
    _ = try ev.defineNative("FMAKUNBOUND", &fmakunboundFn);

    _ = try ev.defineNative("%MAKE-STRUCTURE", &makeStructureFn);
    _ = try ev.defineNative("%STRUCTURE-P", &structurePFn);
    _ = try ev.defineNative("%STRUCTURE-NAME", &structureNameFn);
    _ = try ev.defineNative("%STRUCTURE-REF", &structureRefFn);
    _ = try ev.defineNative("%SET-STRUCTURE-REF", &setStructureRefFn);
    _ = try ev.defineNative("%COPY-STRUCTURE", &copyStructureFn);

    // `values` and `values-list` are special forms as well, which is what
    // a direct call goes through. These are what `apply` and `funcall`
    // reach for.
    function.asFunction(try ev.defineNative("VALUES", &valuesFn)).preserves_values = true;
    function.asFunction(try ev.defineNative("VALUES-LIST", &valuesListFn)).preserves_values = true;

    // Pass-through natives keep the values channel of the call they make
    // (or the values they set themselves).
    const funcall_v = ev.env.lookupFunction(try ev.interner.intern("FUNCALL")).?;
    function.asFunction(funcall_v).preserves_values = true;
    const apply_v = ev.env.lookupFunction(try ev.interner.intern("APPLY")).?;
    function.asFunction(apply_v).preserves_values = true;
    const eval_v = ev.env.lookupFunction(try ev.interner.intern("EVAL")).?;
    function.asFunction(eval_v).preserves_values = true;

    try packages.registerPackages(ev);
    try pathnames.registerPathnames(ev);
    if (fs.available) try files.registerFiles(ev);
    try gc.registerGc(ev);
    try strings.registerStrings(ev);
    try sequences.registerSequences(ev);
    try arrays.registerArrays(ev);
    try hash_tables.registerHashTables(ev);
    try numbers.registerNumbers(ev);
    try characters.registerCharacters(ev);
    try streams.registerStreams(ev);
    try types.registerTypes(ev);
    try instances.registerInstances(ev);
    try frames.registerFrames(ev);
    try compiler.registerCompiler(ev);
    try ffi.registerFfi(ev);
    try zig_bridge.registerZig(ev);
    try image.register(ev);
    try format.registerVariables(ev);
    try pprint.registerPprint(ev);
    // Ahead of the prelude: reading the prelude interns every symbol it
    // mentions in the current package, so a name the prelude uses before
    // its native exists would shadow the later definition.
    try readtables.registerReadtables(ev);
    try system.registerSystem(ev);
}

pub fn loadBootSources(ev: *Evaluator) !void {
    try system.evalSource(ev, prelude_source);
    try system.evalSource(ev, iteration_source);
    try system.evalSource(ev, lists_source);
    try system.evalSource(ev, loop_source);
    try system.evalSource(ev, sequences_source);
    try system.evalSource(ev, clos_source);
    try system.evalSource(ev, conditions_source);
    try system.evalSource(ev, types_source);
    try system.evalSource(ev, numbers_source);
    try system.evalSource(ev, arrays_source);
    try system.evalSource(ev, symbols_source);
    try system.evalSource(ev, streams_source);
    if (fs.available) try system.evalSource(ev, files_source);
    try system.evalSource(ev, debugger_source);
    try system.evalSource(ev, environment_source);
    try system.evalSource(ev, ffi_source);
    try system.evalSource(ev, zig_source);
}

// --- conses, plists, symbol cells ---

fn rplacaFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    if (!args[0].isCons()) return ev.typeMismatch(args[0], "CONS");
    heap.setCar(ev.heap, args[0], args[1]);
    return args[0];
}

fn rplacdFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    if (!args[0].isCons()) return ev.typeMismatch(args[0], "CONS");
    heap.setCdr(ev.heap, args[0], args[1]);
    return args[0];
}

fn getFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len < 2 or args.len > 3) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    var plist = symbol_mod.symbol(args[0]).plist;
    while (plist.isCons()) {
        const rest = heap.cdr(plist);
        if (!rest.isCons()) return Error.TypeError;
        if (heap.car(plist).equalsRaw(args[1])) return heap.car(rest);
        plist = heap.cdr(rest);
    }
    return if (args.len == 3) args[2] else value.NIL;
}

fn putFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 3) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return ev.typeMismatch(args[0], "SYMBOL");
    const sym = symbol_mod.symbol(args[0]);
    var plist = sym.plist;
    while (plist.isCons()) {
        const rest = heap.cdr(plist);
        if (!rest.isCons()) return Error.TypeError;
        if (heap.car(plist).equalsRaw(args[1])) {
            heap.setCar(ev.heap, rest, args[2]);
            return args[2];
        }
        plist = heap.cdr(rest);
    }
    sym.plist = try ev.heap.listWithTail(&.{ args[1], args[2] }, sym.plist);
    return args[2];
}

fn symbolValueFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    const cell = symbol_mod.symbol(args[0]).value_cell;
    if (cell.equalsRaw(value.SPECIAL_UNBOUND)) {
        return evaluator(p).unbound(args[0], Error.UnboundVariable);
    }
    return cell;
}

fn setSymbolValueFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 2) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    symbol_mod.symbol(args[0]).value_cell = args[1];
    return args[1];
}

fn symbolFunctionFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    const cell = symbol_mod.symbol(args[0]).function_cell;
    if (cell.equalsRaw(value.SPECIAL_UNBOUND)) {
        const ev = evaluator(p);
        if (ev.lookupSpecialForm(args[0]) != null) return ev.specialOperatorFunction();
        return ev.unbound(args[0], Error.UnboundFunction);
    }
    return cell;
}

fn setSymbolFunctionFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 2) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    if (!function.isFunction(args[1])) return evaluator(p).typeMismatch(args[1], "FUNCTION");
    symbol_mod.symbol(args[0]).function_cell = args[1];
    function.invalidateCallCaches();
    return args[1];
}

fn fboundpFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const name = try ev.functionNameSymbol(args[0]);
    if (ev.lookupSpecialForm(name) != null) return value.T;
    return if (env_mod.Env.globalFunction(name) != null) value.T else value.NIL;
}

/// The special operators CLHS 3.1.2.1.2.1 lists. zisp implements some
/// standard macros as special forms too, and those are not among them.
const special_operators = [_][]const u8{
    "BLOCK",           "CATCH",   "EVAL-WHEN", "FLET",                "FUNCTION",
    "GO",              "IF",      "LABELS",    "LET",                 "LET*",
    "LOAD-TIME-VALUE", "LOCALLY", "MACROLET",  "MULTIPLE-VALUE-CALL", "MULTIPLE-VALUE-PROG1",
    "PROGN",           "PROGV",   "QUOTE",     "RETURN-FROM",         "SETQ",
    "SYMBOL-MACROLET", "TAGBODY", "THE",       "THROW",               "UNWIND-PROTECT",
};

fn specialOperatorPFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    if (symbol_mod.homePackage(args[0]) == null) return value.NIL;
    const name = symbol_mod.name(args[0]);
    for (special_operators) |operator| {
        if (std.mem.eql(u8, name, operator) and
            std.mem.eql(u8, symbol_mod.homePackage(args[0]).?.name, "COMMON-LISP")) return value.T;
    }
    return value.NIL;
}

fn fdefinitionFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const name = try ev.functionNameSymbol(args[0]);
    if (env_mod.Env.globalFunction(name)) |found| return found;
    if (ev.lookupSpecialForm(name) != null) return ev.specialOperatorFunction();
    return ev.unbound(args[0], Error.UnboundFunction);
}

/// `(%set-fdefinition name function)` is `(setf (fdefinition name) function)`.
fn setFdefinitionFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    const name = try ev.functionNameSymbol(args[0]);
    if (!function.isFunction(args[1])) return Error.TypeError;
    ev.env.defineGlobalFunction(name, args[1]);
    return args[1];
}

fn boundpFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    return if (ev.env.lookupValue(args[0]) != null) value.T else value.NIL;
}

/// `(constantp form &optional environment)`: a constant variable, a
/// `quote` form, or any object that evaluates to itself.
fn constantpFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1 or args.len > 2) return Error.WrongArgCount;
    const form = args[0];
    if (form.isSymbol()) return boolv(symbol_mod.symbol(form).constant);
    if (form.isCons()) return boolv(heap.car(form).equalsRaw(try ev.interner.intern("QUOTE")));
    return value.T;
}

fn makunboundFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    symbol_mod.symbol(args[0]).value_cell = value.SPECIAL_UNBOUND;
    return args[0];
}

fn fmakunboundFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const name = try ev.functionNameSymbol(args[0]);
    symbol_mod.symbol(name).function_cell = value.SPECIAL_UNBOUND;
    function.invalidateCallCaches();
    return args[0];
}

fn symbolPlistFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    return symbol_mod.symbol(args[0]).plist;
}

fn setSymbolPlistFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 2) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return evaluator(p).typeMismatch(args[0], "SYMBOL");
    symbol_mod.symbol(args[0]).plist = args[1];
    return args[1];
}

// --- elt / aref ---

fn eltIndex(v: Value) Error!usize {
    if (!v.isFixnum() or v.toFixnum() < 0) return Error.TypeError;
    return @intCast(v.toFixnum());
}

fn eltFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 2) return Error.WrongArgCount;
    const i = try eltIndex(args[1]);
    if (args[0].isCons() or isNil(args[0])) {
        var cur = args[0];
        var n = i;
        while (cur.isCons()) {
            if (n == 0) return heap.car(cur);
            n -= 1;
            cur = heap.cdr(cur);
        }
        return Error.TypeError;
    }
    return elementOf(args[0], args[1]);
}

fn setEltFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 3) return Error.WrongArgCount;
    const i = try eltIndex(args[1]);
    if (args[0].isCons()) {
        var cur = args[0];
        var n = i;
        while (cur.isCons()) {
            if (n == 0) {
                heap.setCar(ev.heap, cur, args[2]);
                return args[2];
            }
            n -= 1;
            cur = heap.cdr(cur);
        }
        return Error.TypeError;
    }
    return setElementOf(ev, args[0], args[1], args[2]);
}

/// One element of a vector or a string, bounds-checked.
fn elementOf(seq: Value, index_v: Value) Error!Value {
    const i = try eltIndex(index_v);
    if (heap.isString(seq)) {
        const chars = heap.asString(seq).constSlice();
        if (i >= chars.len) return Error.TypeError;
        return Value.fromChar(@intCast(chars[i]));
    }
    if (!heap.isArray(seq)) return Error.TypeError;
    const slots = heap.arrayActive(seq);
    if (i >= slots.len) return Error.TypeError;
    return slots[i];
}

fn setElementOf(ev: *Evaluator, seq: Value, index_v: Value, new_value: Value) Error!Value {
    const i = try eltIndex(index_v);
    if (heap.isString(seq)) {
        if (i >= heap.asString(seq).len) return Error.TypeError;
    } else {
        if (!heap.isArray(seq)) return ev.typeMismatch(seq, "SEQUENCE");
        if (i >= heap.arrayActive(seq).len) return Error.TypeError;
    }
    try arrays.storeAt(ev.heap, seq, i, new_value);
    return new_value;
}

// --- structures (the runtime half of `defstruct`) ---

fn makeStructureFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len == 0) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return Error.TypeError;
    return ev.heap.allocStructure(args[0], args[1..]);
}

fn structurePFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return if (heap.isStructure(args[0])) value.T else value.NIL;
}

fn structureNameFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    if (!heap.isStructure(args[0])) return Error.TypeError;
    return heap.asStructure(args[0]).name;
}

fn structureSlotIndex(args: []const Value) Error!usize {
    if (!heap.isStructure(args[0])) return Error.TypeError;
    const i = try eltIndex(args[1]);
    const obj = heap.asStructure(args[0]);
    if (i >= obj.len) return Error.TypeError;
    return i;
}

fn structureRefFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 2) return Error.WrongArgCount;
    const index = try structureSlotIndex(args);
    return heap.asStructure(args[0]).slice()[index];
}

fn setStructureRefFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 3) return Error.WrongArgCount;
    heap.setSlot(ev.heap, args[0], try structureSlotIndex(args[0..2]), args[2]);
    return args[2];
}

fn copyStructureFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    if (!heap.isStructure(args[0])) return Error.TypeError;
    const obj = heap.asStructure(args[0]);
    return ev.heap.allocStructure(obj.name, obj.slice());
}

// --- member ---

/// The `:test`, `:test-not` and `:key` arguments of `member` and `assoc`.
/// The leftmost occurrence of a repeated keyword is the one used.
const TestAndKey = struct {
    test_fn: ?Value = null,
    test_not_fn: ?Value = null,
    key_fn: ?Value = null,

    fn parse(ev: *Evaluator, opts: []const Value) Error!TestAndKey {
        if (opts.len % 2 != 0) return Error.ProgramError;
        const test_kw = try ev.interner.internKeyword("TEST");
        const test_not_kw = try ev.interner.internKeyword("TEST-NOT");
        const key_kw = try ev.interner.internKeyword("KEY");
        const allow_kw = try ev.interner.internKeyword("ALLOW-OTHER-KEYS");
        var allow_other_keys = false;
        var i: usize = 0;
        while (i < opts.len) : (i += 2) {
            if (opts[i].equalsRaw(allow_kw)) {
                allow_other_keys = !isNil(opts[i + 1]);
                break;
            }
        }
        var result = TestAndKey{};
        var test_seen = false;
        var test_not_seen = false;
        var key_seen = false;
        i = 0;
        while (i < opts.len) : (i += 2) {
            const designator = opts[i + 1];
            if (opts[i].equalsRaw(test_kw)) {
                if (test_seen) continue;
                test_seen = true;
                result.test_fn = try resolveCallee(ev, designator);
            } else if (opts[i].equalsRaw(test_not_kw)) {
                if (test_not_seen) continue;
                test_not_seen = true;
                result.test_not_fn = try resolveCallee(ev, designator);
            } else if (opts[i].equalsRaw(key_kw)) {
                if (key_seen) continue;
                key_seen = true;
                if (!isNil(designator)) result.key_fn = try resolveCallee(ev, designator);
            } else if (!opts[i].equalsRaw(allow_kw) and !allow_other_keys) {
                return Error.ProgramError;
            }
        }
        return result;
    }

    fn matches(self: TestAndKey, ev: *Evaluator, item: Value, elem_in: Value) Error!bool {
        var elem = elem_in;
        if (self.key_fn) |k| elem = try ev.callFunction(k, &.{elem});
        if (self.test_fn) |t| {
            return !isNil(try ev.callFunction(t, &.{ item, elem }));
        }
        if (self.test_not_fn) |t| {
            return isNil(try ev.callFunction(t, &.{ item, elem }));
        }
        return equality.eql(item, elem);
    }
};

fn assocFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const opts = try TestAndKey.parse(ev, args[2..]);

    var cur = args[1];
    while (cur.isCons()) : (cur = heap.cdr(cur)) {
        const pair = heap.car(cur);
        if (isNil(pair)) continue;
        if (!pair.isCons()) return ev.typeMismatch(pair, "LIST");
        if (try opts.matches(ev, args[0], heap.car(pair))) return pair;
    }
    if (!isNil(cur)) return ev.typeMismatch(cur, "LIST");
    return value.NIL;
}

fn memberFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const opts = try TestAndKey.parse(ev, args[2..]);

    var cur = args[1];
    while (cur.isCons()) : (cur = heap.cdr(cur)) {
        if (try opts.matches(ev, args[0], heap.car(cur))) return cur;
    }
    if (!isNil(cur)) return ev.typeMismatch(cur, "LIST");
    return value.NIL;
}

const prelude_source = @embedFile("../lisp/prelude.lisp");
const iteration_source = @embedFile("../lisp/iteration.lisp");
const lists_source = @embedFile("../lisp/lists.lisp");
const loop_source = @embedFile("../lisp/loop.lisp");
const sequences_source = @embedFile("../lisp/sequences.lisp");
const files_source = @embedFile("../lisp/files.lisp");
const streams_source = @embedFile("../lisp/streams.lisp");
const environment_source = @embedFile("../lisp/environment.lisp");
const clos_source = @embedFile("../lisp/clos.lisp");
const conditions_source = @embedFile("../lisp/conditions.lisp");
const types_source = @embedFile("../lisp/types.lisp");
const numbers_source = @embedFile("../lisp/numbers.lisp");
const arrays_source = @embedFile("../lisp/arrays.lisp");
const symbols_source = @embedFile("../lisp/symbols.lisp");
const debugger_source = @embedFile("../lisp/debugger.lisp");
const ffi_source = @embedFile("../lisp/ffi.lisp");
const zig_source = @embedFile("../lisp/zig.lisp");

/// `(error datum args...)` as the prelude needs it before the condition
/// system is loaded. `conditions.lisp` replaces it with the one that
/// builds a condition and signals it.
fn errorFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len == 0) return Error.WrongArgCount;
    return Error.ProgramError;
}

/// `(%last-error-symbol)` names what the most recent unbound-variable,
/// undefined-function or not-callable failure was about, which is the
/// one piece of a native failure's payload the evaluator records.
fn lastErrorSymbolFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 0) return Error.WrongArgCount;
    return if (ev.error_symbol.raw == 0) value.NIL else ev.error_symbol;
}

/// `(%last-type-mismatch)` is the datum and expected type the last
/// recorded type mismatch named, as a two-element list, or nil where none
/// was recorded. Reading it clears it, so a later failure that records
/// nothing is not handed a stale datum.
/// The stream the last native end-of-file or reader failure was reading,
/// or NIL, which is taken so it is reported once.
fn lastErrorStreamFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 0) return Error.WrongArgCount;
    const stream = ev.error_stream;
    ev.error_stream = .{ .raw = 0 };
    return if (stream.raw == 0) value.NIL else stream;
}

/// The object the last print-not-readable failure could not print, or
/// NIL, which is taken so it is reported once.
fn lastErrorObjectFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 0) return Error.WrongArgCount;
    const object = ev.error_object;
    ev.error_object = .{ .raw = 0 };
    return if (object.raw == 0) value.NIL else object;
}

/// The pathname designator the last native file failure was about, or
/// NIL, which is taken so it is reported once.
fn lastErrorPathnameFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 0) return Error.WrongArgCount;
    const pathname = ev.error_pathname;
    ev.error_pathname = .{ .raw = 0 };
    return if (pathname.raw == 0) value.NIL else pathname;
}

fn lastTypeMismatchFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 0) return Error.WrongArgCount;
    // The expected type says whether anything was recorded, since the
    // datum may be the fixnum zero the slots start out holding.
    if (ev.error_expected.raw == 0) return value.NIL;
    const datum = ev.error_datum;
    const expected = ev.error_expected;
    ev.error_datum = .{ .raw = 0 };
    ev.error_expected = .{ .raw = 0 };
    var held = ev.heap.protect();
    defer held.close();
    try held.push(datum);
    try held.push(expected);
    try held.push(try ev.heap.allocCons(held.items()[1], value.NIL));
    return ev.heap.allocCons(held.items()[0], held.items()[2]);
}

/// `(%raise-condition condition kind)` unwinds carrying `condition`.
/// `kind` names the Zig error to raise, which is what decides how the
/// driver reports the failure when nothing catches it.
fn raiseConditionFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    ev.error_condition = args[0];
    if (!args[1].isSymbol()) return Error.ProgramError;
    const name = symbol_mod.symbol(args[1]).name;
    inline for (@typeInfo(Error).error_set.error_names.?) |member_name| {
        if (std.ascii.eqlIgnoreCase(member_name, name)) return @field(Error, member_name);
    }
    return Error.ProgramError;
}

// --- cons accessors ---

fn carOf(v: Value) Error!Value {
    if (isNil(v)) return value.NIL;
    if (v.isCons()) return heap.car(v);
    return Error.TypeError;
}

fn listMismatch(p: *anyopaque, datum: Value) Error {
    return evaluator(p).typeMismatch(datum, "LIST");
}

fn cdrOf(v: Value) Error!Value {
    if (isNil(v)) return value.NIL;
    if (v.isCons()) return heap.cdr(v);
    return Error.TypeError;
}

fn consFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 2) return Error.WrongArgCount;
    return evaluator(p).heap.allocCons(args[0], args[1]);
}

fn carFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    return carOf(args[0]) catch listMismatch(p, args[0]);
}

fn cdrFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    return cdrOf(args[0]) catch listMismatch(p, args[0]);
}

fn makeCxr(comptime seq: []const u8) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            if (args.len != 1) return Error.WrongArgCount;
            var v = args[0];
            var i: usize = seq.len;
            while (i > 0) {
                i -= 1;
                v = (if (seq[i] == 'a') carOf(v) else cdrOf(v)) catch return listMismatch(p, v);
            }
            return v;
        }
    }.f;
}

fn nthOf(ev: *Evaluator, n: i64, list: Value) Error!Value {
    var v = list;
    var i: i64 = 0;
    while (i < n) : (i += 1) {
        if (isNil(v)) return value.NIL;
        if (!v.isCons()) return ev.typeMismatch(v, "LIST");
        v = heap.cdr(v);
    }
    if (isNil(v)) return value.NIL;
    if (!v.isCons()) return ev.typeMismatch(v, "LIST");
    return heap.car(v);
}

fn makeNth(comptime idx: i64) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            if (args.len != 1) return Error.WrongArgCount;
            return nthOf(evaluator(p), idx, args[0]);
        }
    }.f;
}

/// The index argument of `nth` and `nthcdr`, which is a non-negative
/// integer. A bignum index is past the end of any list, so it is clamped.
fn listIndex(ev: *Evaluator, index: Value) Error!i64 {
    if (index.isFixnum()) {
        if (index.toFixnum() < 0) return ev.typeMismatch(index, "UNSIGNED-BYTE");
        return index.toFixnum();
    }
    if (heap.isBignum(index) and heap.asBignum(index).positive) return std.math.maxInt(i64);
    return ev.typeMismatch(index, "UNSIGNED-BYTE");
}

fn nthFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    return nthOf(ev, try listIndex(ev, args[0]), args[1]);
}

fn nthcdrFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 2) return Error.WrongArgCount;
    var n = try listIndex(ev, args[0]);
    var v = args[1];
    while (n > 0) : (n -= 1) {
        if (isNil(v)) return value.NIL;
        if (!v.isCons()) return ev.typeMismatch(v, "LIST");
        v = heap.cdr(v);
    }
    return v;
}

// --- list construction ---

fn makeList(ev: *Evaluator, items: []const Value, tail: Value) Error!Value {
    // The part of the list already built is reachable from nothing else
    // while the next cell is allocated.
    var held = ev.heap.protect();
    defer held.close();
    try held.push(tail);
    var result = tail;
    var i: usize = items.len;
    while (i > 0) {
        i -= 1;
        result = try ev.heap.allocCons(items[i], result);
        held.setItem(0, result);
    }
    return result;
}

fn listFn(p: *anyopaque, args: []const Value) Error!Value {
    return makeList(evaluator(p), args, value.NIL);
}

fn listStarFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len == 0) return Error.WrongArgCount;
    return makeList(evaluator(p), args[0 .. args.len - 1], args[args.len - 1]);
}

fn appendFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len == 0) return value.NIL;
    var result = args[args.len - 1];
    var i: usize = args.len - 1;
    var buffer: [1024]u8 align(16) = undefined;
    var buffer_first = std.heap.BufferFirstAllocator.init(&buffer, ev.allocator);
    const allocator = buffer_first.allocator();
    while (i > 0) {
        i -= 1;
        var elems: std.ArrayList(Value) = .empty;
        defer elems.deinit(allocator);
        var v = args[i];
        while (!isNil(v)) {
            if (!v.isCons()) return Error.TypeError;
            try elems.append(allocator, heap.car(v));
            v = heap.cdr(v);
        }
        result = try makeList(ev, elems.items, result);
    }
    return result;
}

fn lengthFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const v = args[0];
    if (isNil(v) or v.isCons()) {
        var count: i64 = 0;
        var cur = v;
        while (!isNil(cur)) {
            if (!cur.isCons()) return ev.typeMismatch(cur, "LIST");
            count += 1;
            cur = heap.cdr(cur);
        }
        return Value.fromFixnum(count);
    }
    if (v.tag() == .heap) {
        switch (heap.heapType(v)) {
            .string => return Value.fromFixnum(@intCast(heap.asString(v).len)),
            .vector => if (heap.asArray(v).rank == 1) return Value.fromFixnum(@intCast(heap.asArray(v).activeLen())),
            else => {},
        }
    }
    return ev.typeMismatch(v, "SEQUENCE");
}

// --- equality ---

fn eqFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 2) return Error.WrongArgCount;
    return boolv(args[0].equalsRaw(args[1]));
}

fn eqlFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 2) return Error.WrongArgCount;
    return boolv(equality.eql(args[0], args[1]));
}

fn equalFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 2) return Error.WrongArgCount;
    return boolv(equality.equal(args[0], args[1]));
}

fn equalpFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 2) return Error.WrongArgCount;
    return boolv(equality.equalp(args[0], args[1]));
}

// --- type predicates ---

fn atomFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(!args[0].isCons());
}

fn conspFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(args[0].isCons());
}

fn listpFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(isNil(args[0]) or args[0].isCons());
}

fn nullFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(isNil(args[0]));
}

fn endpFn(p: *anyopaque, args: []const Value) Error!Value {
    if (args.len != 1) return Error.WrongArgCount;
    if (isNil(args[0])) return value.T;
    if (args[0].isCons()) return value.NIL;
    return listMismatch(p, args[0]);
}

fn symbolpFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(args[0].isSymbol());
}

fn functionpFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(function.isFunction(args[0]));
}

fn numberpFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(equality.isNumber(args[0]));
}

fn stringpFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(args[0].tag() == .heap and heap.heapType(args[0]) == .string);
}

fn notFn(p: *anyopaque, args: []const Value) Error!Value {
    _ = p;
    if (args.len != 1) return Error.WrongArgCount;
    return boolv(isNil(args[0]));
}

// --- application ---

fn resolveCallee(ev: *Evaluator, designator: Value) Error!Value {
    if (function.isFunction(designator)) return designator;
    if (designator.isSymbol()) {
        const callee = env_mod.Env.globalFunction(designator) orelse
            return ev.unbound(designator, Error.UnboundFunction);
        if (function.isMacro(callee)) return ev.unbound(designator, Error.UnboundFunction);
        return callee;
    }
    return Error.TypeError;
}

fn funcallFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len == 0) return Error.WrongArgCount;
    const callee = try resolveCallee(ev, args[0]);
    return ev.callFunction(callee, args[1..]);
}

fn evalFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    const previous = try ev.enterEnvironment(value.NIL);
    defer ev.leaveEnvironment(previous);
    return ev.evalTopLevel(args[0]);
}

/// `(gensym [prefix-string | nonnegative-fixnum])`. A string names the
/// prefix; a fixnum is used as the counter without touching
/// `*gensym-counter*`. Otherwise the counter is read and incremented.
fn isUnsignedInteger(v: Value) bool {
    if (v.isFixnum()) return v.toFixnum() >= 0;
    return heap.isBignum(v) and heap.asBignum(v).toConst().positive;
}

/// `(gensym &optional x)`: an uninterned symbol named a prefix and a
/// counter, the prefix X when it is a string and the counter X when it is
/// a non-negative integer. Otherwise the counter is `*gensym-counter*`,
/// which goes up by one.
fn gensymFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len > 1) return Error.WrongArgCount;

    var prefix: []const u8 = "G";
    var counter: ?Value = null;
    if (args.len == 1) {
        const a = args[0];
        if (isUnsignedInteger(a)) {
            counter = a;
        } else if (heap.isString(a)) {
            prefix = try heap.stringUtf8Alloc(ev.heap.allocator, a);
        } else {
            ev.error_expected = try ev.heap.list(&.{ try ev.interner.intern("OR"), try ev.interner.intern("STRING"), try ev.interner.intern("UNSIGNED-BYTE") });
            ev.error_datum = a;
            return Error.TypeError;
        }
    }

    var held = ev.heap.protect();
    defer held.close();
    if (counter == null) {
        const counter_sym = try ev.interner.intern("*GENSYM-COUNTER*");
        const cur = ev.env.lookupValue(counter_sym) orelse
            return ev.unbound(counter_sym, Error.UnboundVariable);
        if (!isUnsignedInteger(cur)) return ev.typeMismatch(cur, "UNSIGNED-BYTE");
        try held.push(cur);
        counter = cur;
        const one_plus = ev.env.lookupFunction(try ev.interner.intern("1+")) orelse return Error.UnboundFunction;
        symbol_mod.symbol(counter_sym).value_cell = try ev.callFunction(one_plus, &.{cur});
    }
    const digits = printer.writeToOwnedSlice(ev.allocator, counter.?, .{ .base = 10 }) catch return Error.OutOfMemory;
    defer ev.allocator.free(digits);
    const name = try std.fmt.allocPrint(ev.allocator, "{s}{s}", .{ prefix, digits });
    defer ev.allocator.free(name);
    return ev.interner.makeUninterned(name);
}

/// `(gentemp [prefix-string])`. Interns the first `PREFIXn` name that is
/// not already interned.
/// `(gentemp &optional prefix package)`: a symbol named PREFIX and a
/// counter, interned in PACKAGE (`*package*` by default) under a name
/// nothing there has yet.
fn gentempFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len > 2) return Error.WrongArgCount;

    var prefix: []const u8 = "T";
    if (args.len >= 1) {
        const a = args[0];
        if (!heap.isString(a)) return ev.typeMismatch(a, "STRING");
        prefix = try heap.stringUtf8Alloc(ev.heap.allocator, a);
    }
    if (args.len == 2) {
        const designator = args[1];
        const designates = designator.isSymbol() or designator.tag() == .char or heap.isString(designator) or
            @import("../runtime/package.zig").isPackage(designator);
        if (!designates) return ev.typeMismatch(designator, "PACKAGE");
    }
    const pkg = if (args.len == 2)
        try @import("../eval/special_forms.zig").resolvePackage(ev, args[1])
    else
        ev.interner.currentPackage();

    var n: i64 = 1;
    while (true) : (n += 1) {
        const name = try std.fmt.allocPrint(ev.allocator, "{s}{d}", .{ prefix, n });
        defer ev.allocator.free(name);
        if (pkg.findSymbol(name) == null) {
            return ev.interner.internIn(pkg, name);
        }
    }
}

fn macroFunctionFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 1 or args.len > 2) return Error.WrongArgCount;
    if (!args[0].isSymbol()) return Error.TypeError;
    const previous = if (args.len == 2) try ev.enterEnvironment(args[1]) else null;
    defer if (previous) |chains| ev.leaveEnvironment(chains);
    const f = ev.env.lookupFunction(args[0]) orelse return value.NIL;
    if (!function.isMacro(f)) return value.NIL;
    return f;
}

fn valuesFn(p: *anyopaque, args: []const Value) Error!Value {
    return evaluator(p).setValues(args);
}

fn valuesListFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len != 1) return Error.WrongArgCount;
    var collected = ev.heap.protect();
    defer collected.close();
    var rest = args[0];
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return ev.typeMismatch(rest, "LIST");
        try collected.push(heap.car(rest));
        rest = heap.cdr(rest);
    }
    return ev.setValues(collected.items());
}

fn applyFn(p: *anyopaque, args: []const Value) Error!Value {
    const ev = evaluator(p);
    if (args.len < 2) return Error.WrongArgCount;
    const callee = try resolveCallee(ev, args[0]);

    var collected = ev.heap.protect();
    defer collected.close();
    for (args[1 .. args.len - 1]) |arg| try collected.push(arg);

    var v = args[args.len - 1];
    while (!isNil(v)) {
        if (!v.isCons()) return Error.TypeError;
        try collected.push(heap.car(v));
        v = heap.cdr(v);
    }
    return ev.callFunction(callee, collected.items());
}

// --- mapping ---

const MapKind = enum { car, c, can };

fn mapDriver(ev: *Evaluator, args: []const Value, comptime kind: MapKind) Error!Value {
    if (args.len < 2) return Error.WrongArgCount;
    const callee = try resolveCallee(ev, args[0]);
    const lists = args[1..];

    // The cursors, the arguments of the call in flight, and the list
    // built so far all go on the Lisp stack: calling the function
    // allocates, and nothing else refers to any of them.
    var held = ev.heap.protect();
    defer held.close();
    try held.push(value.NIL);
    try held.push(value.NIL);

    var cursors_held = ev.heap.protect();
    defer cursors_held.close();
    for (lists) |list| try cursors_held.push(list);
    const cursors = cursors_held.items();

    var call_held = ev.heap.protect();
    defer call_held.close();
    for (lists) |_| try call_held.push(value.NIL);
    const call_args = call_held.items();

    var head = value.NIL;
    var tail = value.NIL;

    while (true) {
        for (cursors) |c| {
            if (isNil(c)) return finishMap(kind, args, head);
            if (!c.isCons()) return ev.typeMismatch(c, "LIST");
        }
        for (cursors, 0..) |c, i| {
            call_args[i] = heap.car(c);
            cursors[i] = heap.cdr(c);
        }
        const r = try ev.callFunction(callee, call_args);
        switch (kind) {
            .c => {},
            .car => {
                held.setItem(1, r);
                const cell = try ev.heap.allocCons(r, value.NIL);
                if (isNil(head)) {
                    head = cell;
                    held.setItem(0, head);
                } else {
                    heap.setCdr(ev.heap, tail, cell);
                }
                tail = cell;
            },
            .can => {
                var seg = r;
                if (isNil(seg)) continue;
                if (isNil(head)) {
                    head = seg;
                    held.setItem(0, head);
                } else {
                    heap.setCdr(ev.heap, tail, seg);
                }
                while (seg.isCons() and !isNil(heap.cdr(seg))) seg = heap.cdr(seg);
                tail = seg;
            },
        }
    }
}

fn finishMap(comptime kind: MapKind, args: []const Value, head: Value) Value {
    return switch (kind) {
        .c => args[1],
        else => head,
    };
}

fn mapcarFn(p: *anyopaque, args: []const Value) Error!Value {
    return mapDriver(evaluator(p), args, .car);
}

fn mapcFn(p: *anyopaque, args: []const Value) Error!Value {
    return mapDriver(evaluator(p), args, .c);
}

fn mapcanFn(p: *anyopaque, args: []const Value) Error!Value {
    return mapDriver(evaluator(p), args, .can);
}
