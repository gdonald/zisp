const std = @import("std");
const value = @import("../runtime/value.zig");
const heap = @import("../runtime/heap.zig");
const symbol_mod = @import("../runtime/symbol.zig");
const eval_mod = @import("eval.zig");
const function = @import("function.zig");
const lambda_list = @import("lambda_list.zig");
const env_mod = @import("env.zig");
const quasiquote = @import("quasiquote.zig");
const package_mod = @import("../runtime/package.zig");

const Value = value.Value;
const Evaluator = eval_mod.Evaluator;
const Error = eval_mod.Error;

pub fn registerStandard(ev: *Evaluator) !void {
    try ev.registerSpecialForm("QUOTE", &quote);
    try ev.registerSpecialForm("IF", &ifForm);
    try ev.registerSpecialForm("PROGN", &progn);
    try ev.registerSpecialForm("SETQ", &setq);
    try ev.registerSpecialForm("LET", &letForm);
    try ev.registerSpecialForm("LET*", &letStar);
    try ev.registerSpecialForm("LAMBDA", &lambda);
    try ev.registerSpecialForm("FUNCTION", &functionForm);
    try ev.registerSpecialForm("FLET", &flet);
    try ev.registerSpecialForm("LABELS", &labels);
    try ev.registerSpecialForm("MACROLET", &macrolet);
    try ev.registerSpecialForm("SYMBOL-MACROLET", &symbolMacrolet);
    try ev.registerSpecialForm("BLOCK", &block);
    try ev.registerSpecialForm("RETURN-FROM", &returnFrom);
    try ev.registerSpecialForm("RETURN", &returnForm);
    try ev.registerSpecialForm("TAGBODY", &tagbody);
    try ev.registerSpecialForm("GO", &goForm);
    try ev.registerSpecialForm("CATCH", &catchForm);
    try ev.registerSpecialForm("THROW", &throwForm);
    try ev.registerSpecialForm("UNWIND-PROTECT", &unwindProtect);
    try ev.registerSpecialForm("%IGNORE-ERRORS", &ignoreErrors);
    try ev.registerSpecialForm("%CATCH-ERROR", &catchError);
    try ev.registerSpecialForm("THE", &theForm);
    try ev.registerSpecialForm("PROGV", &progvForm);
    try ev.registerSpecialForm("LOAD-TIME-VALUE", &loadTimeValueForm);
    try ev.registerSpecialForm("DECLARE", &declareForm);
    try ev.registerSpecialForm("VALUES", &valuesForm);
    try ev.registerSpecialForm("VALUES-LIST", &valuesListForm);
    try ev.registerSpecialForm("MULTIPLE-VALUE-LIST", &multipleValueList);
    try ev.registerSpecialForm("MULTIPLE-VALUE-CALL", &multipleValueCall);
    try ev.registerSpecialForm("MULTIPLE-VALUE-PROG1", &multipleValueProg1);
    try ev.registerSpecialForm("MULTIPLE-VALUE-BIND", &multipleValueBind);
    try ev.registerSpecialForm("EVAL-WHEN", &evalWhen);
    try ev.registerSpecialForm("DEFUN", &defun);
    try ev.registerSpecialForm("DEFMACRO", &defmacro);
    try ev.registerSpecialForm("DESTRUCTURING-BIND", &destructuringBind);
    try ev.registerSpecialForm("QUASIQUOTE", &quasiquoteForm);
    try ev.registerSpecialForm("UNQUOTE", &unquoteForm);
    try ev.registerSpecialForm("UNQUOTE-SPLICING", &unquoteForm);
    try ev.registerSpecialForm("DEFVAR", &defvar);
    try ev.registerSpecialForm("DEFPARAMETER", &defparameter);
    try ev.registerSpecialForm("DEFCONSTANT", &defconstant);
    try ev.registerSpecialForm("DECLAIM", &declaim);
    try ev.registerSpecialForm("IN-PACKAGE", &inPackage);
    try ev.registerSpecialForm("MACROEXPAND-1", &macroexpand1Form);
    try ev.registerSpecialForm("MACROEXPAND", &macroexpandForm);
    // The same operators called as functions, through funcall or apply,
    // take the environment as an argument.
    function.asFunction(try ev.defineNative("MACROEXPAND-1", macroexpandFn(true))).preserves_values = true;
    function.asFunction(try ev.defineNative("MACROEXPAND", macroexpandFn(false))).preserves_values = true;

    // The standard macros implemented here as special operators are
    // macros too (CLHS 3.1.2.1.2.2), whose expansion is the same operator
    // under a `%` name.
    inline for (MACROS_AS_SPECIAL_FORMS) |name| {
        try ev.registerSpecialForm("%" ++ name, ev.lookupSpecialForm(try ev.interner.intern(name)) orelse unreachable);
    }

    ev.sym_if = try ev.interner.intern("IF");
    ev.sym_progn = try ev.interner.intern("PROGN");
    ev.sym_declare = try ev.interner.intern("DECLARE");
    ev.sym_special = try ev.interner.intern("SPECIAL");

    const hook_sym = try ev.interner.intern("*MACROEXPAND-HOOK*");
    if (symbol_mod.symbol(hook_sym).value_cell.equalsRaw(value.SPECIAL_UNBOUND)) {
        symbol_mod.symbol(hook_sym).value_cell = try ev.interner.intern("FUNCALL");
    }
}

/// `(defvar name [init [doc]])` — proclaim special, assign only when the
/// variable has no value yet.
/// The property `documentation` reads a variable's documentation from.
pub const VARIABLE_DOCUMENTATION_KEY = "%DOCUMENTATION-VARIABLE";

/// Record the documentation string that follows the initial value form.
fn recordVariableDocumentation(ev: *Evaluator, name_sym: Value, rest: Value) Error!void {
    if (!rest.isCons()) return;
    const doc_tail = heap.cdr(rest);
    if (!doc_tail.isCons()) return;
    try symbol_mod.plistPut(ev.heap, name_sym, try ev.interner.intern(VARIABLE_DOCUMENTATION_KEY), heap.car(doc_tail));
}

fn defvar(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const name_sym = heap.car(args);
    if (!name_sym.isSymbol()) return Error.TypeError;
    symbol_mod.symbol(name_sym).special = true;
    const rest = heap.cdr(args);
    if (rest.isCons() and symbol_mod.symbol(name_sym).value_cell.equalsRaw(value.SPECIAL_UNBOUND)) {
        symbol_mod.symbol(name_sym).value_cell = try ev.eval(heap.car(rest));
    }
    try recordVariableDocumentation(ev, name_sym, rest);
    return ev.set1(name_sym);
}

/// `(defparameter name init [doc])` — proclaim special and always assign.
fn defparameter(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const name_sym = heap.car(args);
    if (!name_sym.isSymbol()) return Error.TypeError;
    const rest = heap.cdr(args);
    if (!rest.isCons()) return Error.BadArgList;
    symbol_mod.symbol(name_sym).special = true;
    symbol_mod.symbol(name_sym).value_cell = try ev.eval(heap.car(rest));
    try recordVariableDocumentation(ev, name_sym, rest);
    return ev.set1(name_sym);
}

fn defconstant(ev: *Evaluator, args: Value) Error!Value {
    const result = try defparameter(ev, args);
    symbol_mod.symbol(result).constant = true;
    return ev.set1(result);
}

/// `(declaim decl...)`: each declaration proclaimed, as `proclaim` does.
fn declaim(ev: *Evaluator, args: Value) Error!Value {
    var rest = args;
    while (rest.isCons()) : (rest = heap.cdr(rest)) try proclaim(ev, heap.car(rest));
    return ev.set1(value.NIL);
}

/// Proclaim one declaration. `special` makes variables special,
/// `optimize` sets the qualities compiled code is made with from here on,
/// and `inline` and `notinline` say whether calls to the functions named
/// are expanded in place. The rest say nothing this implementation acts
/// on.
pub fn proclaim(ev: *Evaluator, decl: Value) Error!void {
    if (!decl.isCons()) return;
    const head = heap.car(decl);
    if (!head.isSymbol()) return;
    const kind = symbol_mod.symbol(head).name;
    var names = heap.cdr(decl);
    if (std.mem.eql(u8, kind, "SPECIAL")) {
        while (names.isCons()) : (names = heap.cdr(names)) {
            const n = heap.car(names);
            if (!n.isSymbol()) return Error.TypeError;
            symbol_mod.symbol(n).special = true;
        }
    } else if (std.mem.eql(u8, kind, "OPTIMIZE")) {
        while (names.isCons()) : (names = heap.cdr(names)) {
            try applyOptimize(&ev.policy, heap.car(names));
        }
    } else if (std.mem.eql(u8, kind, "INLINE") or std.mem.eql(u8, kind, "NOTINLINE")) {
        const status = try ev.interner.internKeyword(kind);
        const key = try ev.interner.intern("%INLINE");
        while (names.isCons()) : (names = heap.cdr(names)) {
            const sym = try ev.functionNameSymbol(heap.car(names));
            try symbol_mod.plistPut(ev.heap, sym, key, status);
        }
    }
}

/// Set the quality one `optimize` entry names: `(speed 3)`, or `speed`
/// alone, which means 3.
pub fn applyOptimize(policy: *eval_mod.Policy, entry: Value) Error!void {
    var name = entry;
    var level: i64 = 3;
    if (entry.isCons()) {
        name = heap.car(entry);
        const rest = heap.cdr(entry);
        if (!rest.isCons() or !heap.car(rest).isFixnum()) return Error.TypeError;
        level = heap.car(rest).toFixnum();
    }
    if (!name.isSymbol() or level < 0 or level > 3) return Error.TypeError;
    const n: u2 = @intCast(level);
    const quality = symbol_mod.symbol(name).name;
    if (std.mem.eql(u8, quality, "SPEED")) policy.speed = n;
    if (std.mem.eql(u8, quality, "SAFETY")) policy.safety = n;
    if (std.mem.eql(u8, quality, "DEBUG")) policy.debug = n;
    if (std.mem.eql(u8, quality, "SPACE")) policy.space = n;
}

/// `(in-package name)` — name is a string, symbol, or keyword designator.
fn inPackage(ev: *Evaluator, args: Value) Error!Value {
    const designator = try expectOneArg(args);
    const pkg = try resolvePackage(ev, designator);
    ev.interner.setCurrentPackage(pkg);
    return ev.set1(pkg.toValue());
}

/// Text of a string designator: a string, a symbol (its name), or a
/// character. A symbol's name is borrowed; a string is encoded to UTF-8
/// through `allocator`, which the callers back with the heap's arena.
/// The text a string designator names: a symbol's name, a string, or a
/// character as a string of one.
pub fn stringDesignator(allocator: std.mem.Allocator, v: Value) Error![]const u8 {
    if (v.isSymbol()) return symbol_mod.symbol(v).name;
    if (heap.isString(v)) return heap.stringUtf8Alloc(allocator, v);
    if (v.tag() == .char) {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(v.toChar(), &buf) catch return Error.TypeError;
        return allocator.dupe(u8, buf[0..n]);
    }
    return Error.TypeError;
}

/// Resolve a package designator to a live package, or signal.
pub fn resolvePackage(ev: *Evaluator, v: Value) Error!*package_mod.Package {
    if (package_mod.isPackage(v)) return package_mod.asPackage(v);
    const name = stringDesignator(ev.heap.allocator, v) catch |err| return switch (err) {
        Error.TypeError => ev.typeMismatch(v, "PACKAGE"),
        else => err,
    };
    return ev.interner.registry.find(name) orelse Error.NoSuchPackage;
}

fn quote(ev: *Evaluator, args: Value) Error!Value {
    return ev.set1(try expectOneArg(args));
}

fn lambda(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const params = heap.car(args);
    const body = heap.cdr(args);
    try validateParams(ev, params);
    try ev.env.captureCurrent();
    return ev.set1(try function.allocHeapClosure(
        ev.heap,
        null,
        params,
        body,
        ev.env.top_value,
        ev.env.top_function,
    ));
}

fn flet(ev: *Evaluator, args: Value) Error!Value {
    return localFunctions(ev, args, false);
}

fn labels(ev: *Evaluator, args: Value) Error!Value {
    return localFunctions(ev, args, true);
}

fn localFunctions(ev: *Evaluator, args: Value, recursive: bool) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const definitions = heap.car(args);
    const body = heap.cdr(args);

    const frame = try ev.env.pushFunctionFrame();
    defer ev.env.popFunctionFrame();

    // For LABELS the local functions see each other (and themselves), so they
    // capture the new frame. For FLET they capture the surrounding function
    // environment, so the definitions are invisible to one another.
    const captured_fenv = if (recursive) frame else frame.parent;

    var rest = definitions;
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return Error.BadArgList;
        const def = heap.car(rest);
        if (!def.isCons()) return Error.BadArgList;
        const given = heap.car(def);
        const name = try ev.functionNameSymbol(given);
        const after_name = heap.cdr(def);
        if (!after_name.isCons()) return Error.BadArgList;
        const params = heap.car(after_name);
        try validateParams(ev, params);
        const fn_body = try blockBody(ev, blockName(given), heap.cdr(after_name));
        try ev.env.retainChain(ev.env.top_value);
        try ev.env.retainChain(captured_fenv);
        const closure = try function.allocHeapClosure(
            ev.heap,
            symbol_mod.symbol(name).name,
            params,
            fn_body,
            ev.env.top_value,
            captured_fenv,
        );
        try frame.bind(ev.env.frameAllocator(), name, closure);
        rest = heap.cdr(rest);
    }

    return prognBody(ev, body);
}

fn macrolet(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const definitions = heap.car(args);
    const body = heap.cdr(args);

    const frame = try ev.env.pushFunctionFrame();
    defer ev.env.popFunctionFrame();
    const captured_fenv = frame.parent;

    var rest = definitions;
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return Error.BadArgList;
        const def = heap.car(rest);
        if (!def.isCons()) return Error.BadArgList;
        const name = heap.car(def);
        if (!name.isSymbol()) return Error.TypeError;
        const after_name = heap.cdr(def);
        if (!after_name.isCons()) return Error.BadArgList;
        const params = heap.car(after_name);
        try lambda_list.validate(ev, params, true);
        try ev.env.retainChain(ev.env.top_value);
        try ev.env.retainChain(captured_fenv);
        const expander = try function.allocMacro(
            ev.heap.allocator,
            symbol_mod.symbol(name).name,
            params,
            try blockBody(ev, name, heap.cdr(after_name)),
            ev.env.top_value,
            captured_fenv,
            null,
        );
        try frame.bind(ev.env.frameAllocator(), name, expander);
        rest = heap.cdr(rest);
    }

    const values = try ev.env.pushValueFrame();
    defer ev.env.popValueFrame();
    try lambda_list.markFreeSpecials(ev, values, body);
    return prognBody(ev, body);
}

fn symbolMacrolet(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const definitions = heap.car(args);
    const body = heap.cdr(args);

    const frame = try ev.env.pushValueFrame();
    defer ev.env.popValueFrame();
    const marker_name = try ev.interner.intern(Evaluator.SYMBOL_MACRO_NAME);

    var rest = definitions;
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return Error.BadArgList;
        const def = heap.car(rest);
        if (!def.isCons()) return Error.BadArgList;
        const name = heap.car(def);
        if (!name.isSymbol()) return Error.TypeError;
        if (symbol_mod.symbol(name).special or symbol_mod.symbol(name).constant) return Error.ProgramError;
        if (lambda_list.declaresSpecial(ev, body, name)) return Error.ProgramError;
        const after_name = heap.cdr(def);
        if (!after_name.isCons() or !heap.cdr(after_name).equalsRaw(value.NIL)) return Error.BadArgList;
        const marker = try ev.heap.allocStructure(marker_name, &.{heap.car(after_name)});
        try frame.bind(ev.env.frameAllocator(), name, marker);
        rest = heap.cdr(rest);
    }
    try lambda_list.markFreeSpecials(ev, frame, body);

    return prognBody(ev, body);
}

fn functionForm(ev: *Evaluator, args: Value) Error!Value {
    const arg = try expectOneArg(args);
    if (arg.isSymbol()) {
        const f = ev.env.lookupFunction(arg) orelse
            return ev.unbound(arg, Error.UnboundFunction);
        return ev.set1(f);
    }
    if (!arg.isCons()) return Error.TypeError;
    const head = heap.car(arg);
    if (!head.isSymbol()) return Error.TypeError;
    const head_sym = symbol_mod.symbol(head);
    if (std.mem.eql(u8, head_sym.name, "SETF")) {
        const name = try ev.functionNameSymbol(arg);
        const f = ev.env.lookupFunction(name) orelse
            return ev.unbound(arg, Error.UnboundFunction);
        return ev.set1(f);
    }
    if (!std.mem.eql(u8, head_sym.name, "LAMBDA")) return Error.TypeError;
    return lambda(ev, heap.cdr(arg));
}

/// The block a function body named `given` is wrapped in: `(setf name)`
/// gets a block named `name`.
fn blockName(given: Value) Value {
    if (given.isCons()) return heap.car(heap.cdr(given));
    return given;
}

fn validateParams(ev: *Evaluator, params: Value) Error!void {
    try lambda_list.validate(ev, params, false);
}

/// Whether `symbol` appears anywhere in `tree`.
fn mentions(tree: Value, symbol: Value) bool {
    var rest = tree;
    while (rest.isCons()) : (rest = heap.cdr(rest)) {
        if (mentions(heap.car(rest), symbol)) return true;
    }
    return rest.equalsRaw(symbol);
}

/// `body` inside the block named `name` that a function or macro body
/// carries, with its docstring and declarations left ahead of the block.
/// A body that never mentions `return-from` is returned as it is: a block
/// would take its last form out of tail position, and with it the call
/// trampoline that keeps deep tail recursion off the host stack.
fn blockBody(ev: *Evaluator, name: Value, body: Value) Error!Value {
    if (!mentions(body, try ev.cachedSymbol(&ev.sym_return_from, "RETURN-FROM"))) return body;

    var held = ev.heap.protect();
    defer held.close();
    var prefix_len: usize = 0;
    var rest = body;
    while (rest.isCons()) : (rest = heap.cdr(rest)) {
        const form = heap.car(rest);
        const docstring = heap.isString(form) and heap.cdr(rest).isCons();
        const declaration = form.isCons() and heap.car(form).equalsRaw(ev.sym_declare);
        if (!docstring and !declaration) break;
        try held.push(form);
        prefix_len += 1;
    }
    try held.push(try ev.heap.allocCons(name, rest));
    try held.push(try ev.heap.allocCons(try ev.interner.intern("BLOCK"), held.items()[prefix_len]));
    try held.push(try ev.heap.allocCons(held.items()[prefix_len + 1], value.NIL));
    return ev.heap.listWithTail(held.items()[0..prefix_len], held.items()[prefix_len + 2]);
}

fn defun(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const given = heap.car(args);
    const name = try ev.functionNameSymbol(given);
    const after_name = heap.cdr(args);
    if (!after_name.isCons()) return Error.BadArgList;
    const params = heap.car(after_name);
    try lambda_list.validate(ev, params, false);
    const body = try blockBody(ev, blockName(given), heap.cdr(after_name));

    try ev.env.captureCurrent();
    const closure = try function.allocClosure(
        ev.heap.allocator,
        symbol_mod.symbol(name).name,
        params,
        body,
        ev.env.top_value,
        ev.env.top_function,
    );
    ev.env.defineGlobalFunction(name, closure);
    // A function proclaimed inline keeps what its calls are expanded
    // into, as a compiled `defun` does.
    if (ev.env.top_value == null and ev.env.top_function == null) {
        if (symbol_mod.plistGet(name, try ev.interner.intern("%INLINE"))) |status| {
            if (status.isSymbol() and std.mem.eql(u8, symbol_mod.symbol(status).name, "INLINE")) {
                var held = ev.heap.protect();
                defer held.close();
                try held.push(try ev.heap.allocCons(params, body));
                try held.push(try ev.heap.allocCons(try ev.interner.intern("LAMBDA"), held.items()[0]));
                try symbol_mod.plistPut(ev.heap, name, try ev.interner.intern("%INLINE-EXPANSION"), held.items()[1]);
            }
        }
    }
    return ev.set1(given);
}

fn defmacro(ev: *Evaluator, args: Value) Error!Value {
    // The dispatcher stashed the full (defmacro ...) form before calling
    // this handler; its position becomes the macro's definition position.
    const def_form = ev.current_form;
    if (!args.isCons()) return Error.BadArgList;
    const name = heap.car(args);
    if (!name.isSymbol()) return Error.TypeError;
    const after_name = heap.cdr(args);
    if (!after_name.isCons()) return Error.BadArgList;
    const params = heap.car(after_name);
    try lambda_list.validate(ev, params, true);
    const body = try blockBody(ev, name, heap.cdr(after_name));

    const def_pos = if (ev.positions) |table| table.lookup(def_form) else null;
    try ev.env.captureCurrent();
    const expander = try function.allocMacro(
        ev.heap.allocator,
        symbol_mod.symbol(name).name,
        params,
        body,
        ev.env.top_value,
        ev.env.top_function,
        def_pos,
    );
    ev.env.defineGlobalFunction(name, expander);
    return ev.set1(name);
}

fn quasiquoteForm(ev: *Evaluator, args: Value) Error!Value {
    const template = try expectOneArg(args);
    const expansion = try quasiquote.expand(ev, template);
    return ev.eval(expansion);
}

/// `unquote` / `unquote-splicing` outside a backquote template.
fn unquoteForm(ev: *Evaluator, args: Value) Error!Value {
    _ = ev;
    _ = args;
    return Error.ProgramError;
}

fn destructuringBind(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const pattern = heap.car(args);
    if (!pattern.isCons() and !pattern.equalsRaw(value.NIL)) return Error.BadArgList;
    const rest = heap.cdr(args);
    if (!rest.isCons()) return Error.BadArgList;
    const expr_val = try ev.eval(heap.car(rest));
    const body = heap.cdr(rest);
    // Init forms run while the value is taken apart, and what of it is
    // not bound yet is reachable from nowhere else.
    var held = ev.heap.protect();
    defer held.close();
    try held.push(expr_val);

    const mark = ev.dynamicMark();
    defer ev.unwindSpecials(mark);
    _ = try ev.env.pushValueFrame();
    defer ev.env.popValueFrame();
    try lambda_list.bindPattern(ev, pattern, expr_val, ev.env.top_value.?, body);
    return prognBody(ev, body);
}

fn macroexpand1Form(ev: *Evaluator, args: Value) Error!Value {
    const given = try evalMacroexpandArgs(ev, args);
    const previous = try ev.enterEnvironment(given.environment);
    defer ev.leaveEnvironment(previous);
    if (try ev.macroexpand1(given.form)) |expansion| {
        return ev.setValues(&.{ expansion, value.T });
    }
    return ev.setValues(&.{ given.form, value.NIL });
}

fn macroexpandForm(ev: *Evaluator, args: Value) Error!Value {
    const given = try evalMacroexpandArgs(ev, args);
    const previous = try ev.enterEnvironment(given.environment);
    defer ev.leaveEnvironment(previous);
    var held = ev.heap.protect();
    defer held.close();
    try held.push(given.form);
    var expanded = false;
    while (try ev.macroexpand1(held.items()[0])) |expansion| {
        held.items()[0] = expansion;
        expanded = true;
    }
    return ev.setValues(&.{ held.items()[0], if (expanded) value.T else value.NIL });
}

const MACROS_AS_SPECIAL_FORMS = [_][]const u8{
    "DECLAIM",             "DEFCONSTANT",         "DEFMACRO",           "DEFPARAMETER",
    "DEFUN",               "DEFVAR",              "DESTRUCTURING-BIND", "IN-PACKAGE",
    "MULTIPLE-VALUE-BIND", "MULTIPLE-VALUE-LIST",
};

/// `macroexpand-1` and `macroexpand` called as functions, with the
/// environment given or the global one.
fn macroexpandFn(comptime once: bool) function.NativeFn {
    return struct {
        fn f(p: *anyopaque, args: []const Value) Error!Value {
            const ev = Evaluator.fromOpaque(p);
            if (args.len < 1 or args.len > 2) return Error.WrongArgCount;
            const previous = try ev.enterEnvironment(if (args.len == 2) args[1] else value.NIL);
            defer ev.leaveEnvironment(previous);
            var held = ev.heap.protect();
            defer held.close();
            try held.push(args[0]);
            var expanded = false;
            while (try ev.macroexpand1(held.items()[0])) |expansion| {
                held.items()[0] = expansion;
                expanded = true;
                if (once) break;
            }
            return ev.setValues(&.{ held.items()[0], if (expanded) value.T else value.NIL });
        }
    }.f;
}

const MacroexpandArgs = struct { form: Value, environment: Value };

/// Both macroexpand forms take `form` plus an optional environment
/// argument. Without one, the expansion sees the lexical environment the
/// call itself is in.
fn evalMacroexpandArgs(ev: *Evaluator, args: Value) Error!MacroexpandArgs {
    if (!args.isCons()) return Error.BadArgList;
    var held = ev.heap.protect();
    defer held.close();
    try held.push(try ev.eval(heap.car(args)));
    const after_form = heap.cdr(args);
    if (after_form.isCons()) {
        if (!heap.cdr(after_form).equalsRaw(value.NIL)) return Error.BadArgList;
        const environment = try ev.eval(heap.car(after_form));
        return .{ .form = held.items()[0], .environment = environment };
    } else if (!after_form.equalsRaw(value.NIL)) {
        return Error.BadArgList;
    }
    return .{ .form = held.items()[0], .environment = try ev.captureEnvironment() };
}

fn ifForm(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const test_form = heap.car(args);
    const rest = heap.cdr(args);
    if (!rest.isCons()) return Error.BadArgList;
    const then_form = heap.car(rest);
    const after_then = heap.cdr(rest);

    var else_form = value.NIL;
    var has_else = false;
    if (after_then.isCons()) {
        else_form = heap.car(after_then);
        has_else = true;
        if (!heap.cdr(after_then).equalsRaw(value.NIL)) return Error.BadArgList;
    } else if (!after_then.equalsRaw(value.NIL)) {
        return Error.BadArgList;
    }

    const test_val = try ev.eval(test_form);
    if (!test_val.equalsRaw(value.NIL)) {
        return ev.eval(then_form);
    }
    if (has_else) return ev.eval(else_form);
    return ev.set1(value.NIL);
}

fn progn(ev: *Evaluator, args: Value) Error!Value {
    return prognBody(ev, args);
}

fn prognBody(ev: *Evaluator, body: Value) Error!Value {
    if (!body.isCons()) {
        if (body.equalsRaw(value.NIL)) return ev.set1(value.NIL);
        return Error.BadArgList;
    }
    var result = value.NIL;
    var rest = body;
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return Error.BadArgList;
        result = try ev.eval(heap.car(rest));
        rest = heap.cdr(rest);
    }
    return result;
}

fn setq(ev: *Evaluator, args: Value) Error!Value {
    var result = value.NIL;
    var rest = args;
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return Error.BadArgList;
        const sym = heap.car(rest);
        if (!sym.isSymbol()) return Error.TypeError;
        const after_sym = heap.cdr(rest);
        if (!after_sym.isCons()) return Error.BadArgList;
        if (ev.env.lookupValue(sym)) |binding| {
            if (ev.symbolMacroExpansion(binding)) |expansion| {
                const setf_form = try ev.heap.list(&.{ try ev.interner.intern("SETF"), expansion, heap.car(after_sym) });
                result = try ev.eval(setf_form);
                rest = heap.cdr(after_sym);
                continue;
            }
        }
        const val = try ev.eval(heap.car(after_sym));
        ev.env.assignValue(sym, val);
        result = val;
        rest = heap.cdr(after_sym);
    }
    return ev.set1(result);
}

fn letForm(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const bindings = heap.car(args);
    const body = heap.cdr(args);

    // Symbol and value alternate in one run: an init already evaluated
    // is reachable from nothing else while the next one is evaluated.
    var pairs = ev.heap.protect();
    defer pairs.close();

    var bind_rest = bindings;
    while (!bind_rest.equalsRaw(value.NIL)) {
        if (!bind_rest.isCons()) return Error.BadArgList;
        const pair = try parseBinding(heap.car(bind_rest));
        const init_val = if (pair.has_init) try ev.eval(pair.init) else value.NIL;
        try pairs.push(pair.sym);
        try pairs.push(init_val);
        bind_rest = heap.cdr(bind_rest);
    }

    _ = try ev.env.pushValueFrame();
    defer ev.env.popValueFrame();
    const mark = ev.dynamicMark();
    defer ev.unwindSpecials(mark);
    const bound = pairs.items();
    var i: usize = 0;
    while (i < bound.len) : (i += 2) {
        try lambda_list.bindScoped(ev, ev.env.top_value.?, bound[i], bound[i + 1], body);
    }
    try lambda_list.markFreeSpecials(ev, ev.env.top_value.?, body);
    return prognBody(ev, body);
}

fn letStar(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const bindings = heap.car(args);
    const body = heap.cdr(args);

    _ = try ev.env.pushValueFrame();
    defer ev.env.popValueFrame();
    const mark = ev.dynamicMark();
    defer ev.unwindSpecials(mark);

    var bind_rest = bindings;
    while (!bind_rest.equalsRaw(value.NIL)) {
        if (!bind_rest.isCons()) return Error.BadArgList;
        const pair = try parseBinding(heap.car(bind_rest));
        const init_val = if (pair.has_init) try ev.eval(pair.init) else value.NIL;
        try lambda_list.bindScoped(ev, ev.env.top_value.?, pair.sym, init_val, body);
        bind_rest = heap.cdr(bind_rest);
    }
    try lambda_list.markFreeSpecials(ev, ev.env.top_value.?, body);

    return prognBody(ev, body);
}

const Binding = struct { sym: Value, init: Value, has_init: bool };

fn parseBinding(entry: Value) Error!Binding {
    if (entry.isSymbol()) {
        return .{ .sym = entry, .init = value.NIL, .has_init = false };
    }
    if (!entry.isCons()) return Error.BadArgList;
    const sym = heap.car(entry);
    if (!sym.isSymbol()) return Error.TypeError;
    const tail = heap.cdr(entry);
    if (tail.equalsRaw(value.NIL)) {
        return .{ .sym = sym, .init = value.NIL, .has_init = false };
    }
    if (!tail.isCons()) return Error.BadArgList;
    if (!heap.cdr(tail).equalsRaw(value.NIL)) return Error.BadArgList;
    return .{ .sym = sym, .init = heap.car(tail), .has_init = true };
}

fn block(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const name = heap.car(args);
    if (!name.isSymbol()) return Error.TypeError;
    const body = heap.cdr(args);

    const id = try ev.pushBlock(name);
    defer ev.popBlock();

    return prognBody(ev, body) catch |err| {
        if (err == Error.BlockReturn and ev.return_id == id) {
            return ev.unstashTransferValues();
        }
        return err;
    };
}

fn returnFrom(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const name = heap.car(args);
    if (!name.isSymbol()) return Error.TypeError;
    const after_name = heap.cdr(args);

    if (after_name.isCons()) {
        if (!heap.cdr(after_name).equalsRaw(value.NIL)) return Error.BadArgList;
        _ = try ev.eval(heap.car(after_name));
    } else if (!after_name.equalsRaw(value.NIL)) {
        return Error.BadArgList;
    } else {
        _ = try ev.set1(value.NIL);
    }

    const id = ev.findBlock(name) orelse return Error.ControlError;
    ev.return_id = id;
    try ev.stashTransferValues();
    return Error.BlockReturn;
}

/// `(return [value])` is `(return-from nil [value])`.
fn returnForm(ev: *Evaluator, args: Value) Error!Value {
    return returnFrom(ev, try ev.heap.allocCons(value.NIL, args));
}

fn tagbody(ev: *Evaluator, args: Value) Error!Value {
    var v = args;
    while (!v.equalsRaw(value.NIL)) {
        if (!v.isCons()) return Error.BadArgList;
        v = heap.cdr(v);
    }

    const id = try ev.pushTagbody(args);
    defer ev.popTagbody();

    var pc = args;
    while (!pc.equalsRaw(value.NIL)) {
        const stmt = heap.car(pc);
        if (stmt.isCons()) {
            _ = ev.eval(stmt) catch |err| {
                if (err == Error.Go and ev.go_id == id) {
                    pc = ev.go_target;
                    continue;
                }
                return err;
            };
        }
        pc = heap.cdr(pc);
    }
    return ev.set1(value.NIL);
}

pub fn isGoTag(tag: Value) bool {
    return tag.isSymbol() or tag.isFixnum() or heap.isBignum(tag);
}

fn goForm(ev: *Evaluator, args: Value) Error!Value {
    const tag = try expectOneArg(args);
    if (!isGoTag(tag)) return Error.TypeError;
    const target = ev.findTagbody(tag) orelse return Error.ControlError;
    ev.go_id = target.id;
    ev.go_target = target.pos;
    return Error.Go;
}

fn catchForm(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const tag = try ev.eval(heap.car(args));
    const body = heap.cdr(args);

    const id = try ev.pushCatch(tag);
    defer ev.popCatch();

    return prognBody(ev, body) catch |err| {
        if (err == Error.Throw and ev.throw_id == id) {
            return ev.unstashTransferValues();
        }
        return err;
    };
}

fn throwForm(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const tag = try ev.eval(heap.car(args));
    const after_tag = heap.cdr(args);
    if (!after_tag.isCons()) return Error.BadArgList;
    if (!heap.cdr(after_tag).equalsRaw(value.NIL)) return Error.BadArgList;
    _ = try ev.eval(heap.car(after_tag));

    const id = ev.findCatch(tag) orelse return Error.ControlError;
    ev.throw_id = id;
    try ev.stashTransferValues();
    return Error.Throw;
}

fn unwindProtect(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const protected = heap.car(args);
    const cleanup = heap.cdr(args);

    _ = ev.eval(protected) catch |err| {
        // A non-local exit is in flight. Snapshot the transfer destination
        // and its carried value list so a normally-completing cleanup can't
        // clobber them, run the cleanup, restore, and re-raise.
        const saved = ev.saveTransferState();
        var saved_tv = ev.heap.protect();
        defer saved_tv.close();
        for (ev.transfer_values.items) |v| try saved_tv.push(v);

        _ = try prognBody(ev, cleanup);

        ev.restoreTransferState(saved);
        ev.transfer_values.clearRetainingCapacity();
        try ev.transfer_values.appendSlice(ev.allocator, saved_tv.items());
        return err;
    };

    // Normal completion: the protected form's value list must survive the
    // cleanup forms, which are evaluated only for effect.
    var saved_vals = ev.heap.protect();
    defer saved_vals.close();
    for (ev.values.items) |v| try saved_vals.push(v);

    _ = try prognBody(ev, cleanup);

    return ev.setValues(saved_vals.items());
}

/// `(ignore-errors form*)` — evaluate the body, and on an error return
/// `(values nil <error-name>)`. Non-local exits (`return-from`, `go`,
/// `throw`) and `quit` pass through untouched. The second value becomes a
/// real condition object once the condition system exists.
/// `(%ignore-errors form*)` is the catcher `ignore-errors` is built on:
/// it hands back what failed without saying anything about its type,
/// which is what the Lisp side turns into a condition.
fn ignoreErrors(ev: *Evaluator, args: Value) Error!Value {
    return prognBody(ev, args) catch |err| switch (err) {
        Error.BlockReturn, Error.Go, Error.Throw, Error.Quit, Error.OutOfMemory => err,
        else => return ev.setValues(&.{ value.NIL, try caughtBy(ev, err) }),
    };
}

/// What a caught failure hands its catcher: the condition an `error` was
/// carrying, or the name of the Zig error where a native raised it.
fn caughtBy(ev: *Evaluator, err: Error) Error!Value {
    if (ev.error_condition.raw != 0) {
        const condition = ev.error_condition;
        ev.error_condition = .{ .raw = 0 };
        return condition;
    }
    return ev.interner.internKeyword(@errorName(err));
}

/// `(%catch-error form*)` — evaluate the body and report whether it failed.
/// The first value is the error name, or NIL on success; the body's own values
/// follow it, so a successful run keeps every value it produced.
/// Unlike `ignore-errors` the two outcomes stay distinguishable, which is what
/// `handler-case` expands into. Non-local exits pass through untouched.
fn catchError(ev: *Evaluator, args: Value) Error!Value {
    _ = prognBody(ev, args) catch |err| switch (err) {
        Error.BlockReturn, Error.Go, Error.Throw, Error.Quit, Error.OutOfMemory => return err,
        else => return ev.setValues(&.{try caughtBy(ev, err)}),
    };
    var outcome = ev.heap.protect();
    defer outcome.close();
    try outcome.push(value.NIL);
    for (ev.values.items) |v| try outcome.push(v);
    return ev.setValues(outcome.items());
}

/// `(progv symbols values form*)`: the body with each of SYMBOLS bound
/// dynamically to the value in the same place of VALUES, and the symbols
/// past the end of VALUES bound with no value at all.
fn progvForm(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons() or !heap.cdr(args).isCons()) return Error.BadArgList;
    var held = ev.heap.protect();
    defer held.close();
    try held.push(try ev.eval(heap.car(args)));
    try held.push(try ev.eval(heap.car(heap.cdr(args))));
    const mark = ev.dynamicMark();
    defer ev.unwindSpecials(mark);
    var symbols = held.items()[0];
    var values = held.items()[1];
    while (symbols.isCons()) : (symbols = heap.cdr(symbols)) {
        const sym = heap.car(symbols);
        if (!sym.isSymbol()) return Error.TypeError;
        if (symbol_mod.symbol(sym).constant) return Error.ProgramError;
        if (values.isCons()) {
            try ev.bindSpecial(sym, heap.car(values));
            values = heap.cdr(values);
        } else {
            try ev.bindSpecial(sym, value.SPECIAL_UNBOUND);
        }
    }
    return prognBody(ev, heap.cdr(heap.cdr(args)));
}

/// `(load-time-value form &optional read-only-p)`. What `eval` does with
/// one is evaluate FORM in the null lexical environment, each time.
fn loadTimeValueForm(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const previous = try ev.enterEnvironment(value.NIL);
    defer ev.leaveEnvironment(previous);
    return ev.set1(try ev.eval(heap.car(args)));
}

fn theForm(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const after_type = heap.cdr(args);
    if (!after_type.isCons()) return Error.BadArgList;
    if (!heap.cdr(after_type).equalsRaw(value.NIL)) return Error.BadArgList;
    // The type specifier is accepted and ignored for now.
    return ev.eval(heap.car(after_type));
}

fn declareForm(ev: *Evaluator, args: Value) Error!Value {
    _ = args;
    return ev.set1(value.NIL);
}

pub const Situations = struct {
    compile_toplevel: bool = false,
    load_toplevel: bool = false,
    execute: bool = false,
};

/// Parse an `eval-when` situation list. The deprecated `compile` / `load` /
/// `eval` names map to their modern equivalents with a warning; unknown
/// situations are an error.
pub fn parseSituations(ev: *Evaluator, list: Value) Error!Situations {
    var s: Situations = .{};
    var rest = list;
    while (rest.isCons()) {
        const item = heap.car(rest);
        if (!item.isSymbol()) return Error.TypeError;
        const name = symbol_mod.symbol(item).name;
        const keyword_situation = symbol_mod.isKeyword(item, ev.interner);
        if (keyword_situation and std.mem.eql(u8, name, "COMPILE-TOPLEVEL")) {
            s.compile_toplevel = true;
        } else if (keyword_situation and std.mem.eql(u8, name, "LOAD-TOPLEVEL")) {
            s.load_toplevel = true;
        } else if (keyword_situation and std.mem.eql(u8, name, "EXECUTE")) {
            s.execute = true;
        } else if (std.mem.eql(u8, name, "COMPILE")) {
            s.compile_toplevel = true;
            warnDeprecated(ev, name, ":COMPILE-TOPLEVEL");
        } else if (std.mem.eql(u8, name, "LOAD")) {
            s.load_toplevel = true;
            warnDeprecated(ev, name, ":LOAD-TOPLEVEL");
        } else if (std.mem.eql(u8, name, "EVAL")) {
            s.execute = true;
            warnDeprecated(ev, name, ":EXECUTE");
        } else {
            return Error.ProgramError;
        }
        rest = heap.cdr(rest);
    }
    if (!rest.equalsRaw(value.NIL)) return Error.BadArgList;
    return s;
}

fn warnDeprecated(ev: *Evaluator, old: []const u8, new: []const u8) void {
    const w = ev.warn_out orelse return;
    w.print("; WARNING: deprecated EVAL-WHEN situation {s}; use {s}\n", .{ old, new }) catch {};
}

/// Runtime `eval-when`: reached by `eval` for non-top-level occurrences and
/// at the REPL, where only the `:execute` situation applies. Top-level
/// occurrences during `compile-file` are intercepted by the file compiler's
/// top-level processor instead.
fn evalWhen(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const s = try parseSituations(ev, heap.car(args));
    if (s.execute) return prognBody(ev, heap.cdr(args));
    return ev.set1(value.NIL);
}

fn valuesForm(ev: *Evaluator, args: Value) Error!Value {
    var vals = ev.heap.protect();
    defer vals.close();
    var rest = args;
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return Error.BadArgList;
        try vals.push(try ev.eval(heap.car(rest)));
        rest = heap.cdr(rest);
    }
    return ev.setValues(vals.items());
}

fn valuesListForm(ev: *Evaluator, args: Value) Error!Value {
    const list = try ev.eval(try expectOneArg(args));
    var vals = ev.heap.protect();
    defer vals.close();
    var rest = list;
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return ev.typeMismatch(rest, "LIST");
        try vals.push(heap.car(rest));
        rest = heap.cdr(rest);
    }
    return ev.setValues(vals.items());
}

fn multipleValueList(ev: *Evaluator, args: Value) Error!Value {
    _ = try ev.eval(try expectOneArg(args));
    const list = try ev.heap.list(ev.values.items);
    return ev.set1(list);
}

fn multipleValueCall(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const callee = try resolveCallee(ev, try ev.eval(heap.car(args)));

    var collected = ev.heap.protect();
    defer collected.close();
    var rest = heap.cdr(args);
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return Error.BadArgList;
        _ = try ev.eval(heap.car(rest));
        for (ev.values.items) |v| try collected.push(v);
        rest = heap.cdr(rest);
    }
    return ev.callFunction(callee, collected.items());
}

fn resolveCallee(ev: *Evaluator, designator: Value) Error!Value {
    if (function.isFunction(designator)) return designator;
    if (designator.isSymbol()) {
        const callee = ev.env.lookupFunction(designator) orelse
            return ev.unbound(designator, Error.UnboundFunction);
        if (function.isMacro(callee)) return ev.unbound(designator, Error.UnboundFunction);
        return callee;
    }
    return Error.TypeError;
}

fn multipleValueProg1(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    _ = try ev.eval(heap.car(args));

    var saved = ev.heap.protect();
    defer saved.close();
    for (ev.values.items) |v| try saved.push(v);

    var rest = heap.cdr(args);
    while (!rest.equalsRaw(value.NIL)) {
        if (!rest.isCons()) return Error.BadArgList;
        _ = try ev.eval(heap.car(rest));
        rest = heap.cdr(rest);
    }
    return ev.setValues(saved.items());
}

fn multipleValueBind(ev: *Evaluator, args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    const vars = heap.car(args);
    const after_vars = heap.cdr(args);
    if (!after_vars.isCons()) return Error.BadArgList;
    const values_form = heap.car(after_vars);
    const body = heap.cdr(after_vars);

    _ = try ev.eval(values_form);
    var produced = ev.heap.protect();
    defer produced.close();
    for (ev.values.items) |v| try produced.push(v);

    const mark = ev.dynamicMark();
    defer ev.unwindSpecials(mark);
    _ = try ev.env.pushValueFrame();
    defer ev.env.popValueFrame();

    var i: usize = 0;
    var rest = vars;
    while (!rest.equalsRaw(value.NIL)) : (i += 1) {
        if (!rest.isCons()) return Error.BadArgList;
        const var_sym = heap.car(rest);
        if (!var_sym.isSymbol()) return Error.TypeError;
        const v = if (i < produced.items().len) produced.items()[i] else value.NIL;
        try lambda_list.bindScoped(ev, ev.env.top_value.?, var_sym, v, body);
        rest = heap.cdr(rest);
    }
    try lambda_list.markFreeSpecials(ev, ev.env.top_value.?, body);
    return prognBody(ev, body);
}

fn expectOneArg(args: Value) Error!Value {
    if (!args.isCons()) return Error.BadArgList;
    if (!heap.cdr(args).equalsRaw(value.NIL)) return Error.BadArgList;
    return heap.car(args);
}
