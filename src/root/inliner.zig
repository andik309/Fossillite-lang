const std = @import("std");
const utils = @import("utils.zig");

const lexer = @import("lexer.zig");
const parser = @import("parser.zig");
const lowerer = @import("lowerer.zig");

const Span = utils.Span;
const Instruction = lowerer.Instruction;

// namespaced types - struct, enum, union (can contain StaticDecls)



pub const TypeInfo = union(enum) {
    @"int": Int,

    @"int_literal": void,
    @"type": void,

    @"void": void,
    @"noreturn": void,

    @"struct": Struct,

    @"func": Func,

    pub const Int = struct {
        bits: u16,
        signedness: Signedness,

        pub const Signedness = enum(u1) { signed = 0, unsigned = 1 };


        pub fn fromZigIntType(comptime T: type) Int {
            const info = @typeInfo(T).@"int";

            return .{
                .bits = info.bits,
                .signedness = switch (info.signedness) {
                    .signed => .signed,
                    .unsigned => .unsigned,
                },
            };
        }

        pub const ParseStringToIntError = error {
            LeadingZeros,
            BitWidthTooLarge,
        };

        pub fn parseStringToInt(str: []const u8) ?ParseStringToIntError!Int {
            if (str.len < 2) return null;
            if (str[0] != 'u' and str[0] != 's') return null;
            if (std.mem.findNone(u8, str[1..], "0123456789") != null) return null;
            if (str[1] == '0' and str.len > 2) return error.LeadingZeros;

            const bits: u16 = std.fmt.parseInt(u16, str[1..], 10) catch |err| switch (err) {
                error.Overflow => return error.BitWidthTooLarge,
                error.InvalidCharacter => unreachable,
            };

            return Int{
                .bits = bits,
                .signedness = switch (str[0]) { 'u' => .unsigned, 's' => .signed, else => unreachable },
            };
        }
    };

    pub const Struct = struct {
        parent: DeclsParent,
        decls: []StaticDecl,

        // fields: []const Field,

        // pub const Field = struct { name: []const u8, ty: u32 };

        pub fn deinit(self: Struct, allocator: std.mem.Allocator) void {
            for (self.decls) |decl| decl.deinit(allocator);
            allocator.free(self.decls);
        }

        pub fn getDeclByName(self: Struct, name: []const u8) ?StaticDecl {
            for (self.decls) |decl| if (std.mem.eql(u8, decl.name, name)) return decl;
            return null;
        }
    };
    pub const StaticDecl = struct {
        name: []const u8, static_value_index: usize,

        pub fn deinit(self: StaticDecl, allocator: std.mem.Allocator) void {
            allocator.free(self.name);
        }
    };

    pub const Func = struct {
        param_tys: []TypeIndex,
        ret_ty: TypeIndex,

        pub fn deinit(self: Func, allocator: std.mem.Allocator) void {
            allocator.free(self.param_tys);
        }

        pub fn eql(self: Func, other: Func) bool {
            if (self.ret_ty != other.ret_ty) return false;

            if (self.param_tys.len != other.param_tys.len) return false;
            for (self.param_tys, other.param_tys) |self_param_ty, other_param_ty| if (self_param_ty != other_param_ty) return false;

            return true;
        }
    };


    pub fn deinit(self: TypeInfo, allocator: std.mem.Allocator) void {
        switch (self) {
            .@"int" => {},

            .@"int_literal" => {},
            .@"type" => {},

            .@"void" => {},
            .@"noreturn" => {},

            .@"struct" => |d| d.deinit(allocator),

            .@"func" => |d| allocator.free(d.param_tys),
        }
    }
};
/// (MAYBE_RENAME)
pub const DeclsParent = union(enum) {
    /// for imported structs
    none,

    /// index of type in pool
    ty: TypeIndex,

    // ///               struct { `index`, `call index` }
    // subst_macro_call: struct {  usize,      usize    },

    pub fn getDecl(self: DeclsParent, inliner: Inliner, decl_name: []const u8) ?DeclInfo {
        step: switch (self) {
            .none => return null,
            .ty => |d| switch (inliner.pool.get(d)) {
                .@"struct" => |struct_d| {
                    if (struct_d.getDeclByName(decl_name)) |muu| return .{ .static_value = muu.static_value_index }
                    else continue :step struct_d.parent;
                },
                else => unreachable,
            },
        }
    }
};
pub const DeclInfo = union(enum) {
    static_value: usize,
};

pub const TypeIndex = u30;
pub const Type = packed struct(u32) {
    index: TypeIndex,
    modifier: Modifier,

    pub const Modifier = enum(u2) {
        none,

        ref,
        ref_mut,

        pub fn refFromBool(mutable: bool) Modifier {
            return if (mutable) .ref_mut else .ref;
        }
    };

    pub fn from_index(index: TypeIndex) Type {
        return .{
            .index = index,
            .modifier = .none,
        };
    }

    pub fn from_u32(data: u32) Type {
        return @bitCast(data);
    }

    pub fn to_u32(self: Type) u32 {
        return @bitCast(self);
    }

    pub fn unwrap_to_index(self: Type) TypeIndex {
        std.debug.assert(self.modifier == .none);
        return self.index;
    }

    /// (MAYBE_RENAME)
    pub fn toFormatter(self: Type, pool: *const TypePool) Formatter {
        return .{
            .ty = self,
            .pool = pool,
        };
    }

    /// (MAYBE_RENAME)
    pub const Formatter = struct {
        ty: Type,
        pool: *const TypePool,

        pub fn format(self: Formatter, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            switch (self.ty.modifier) {
                .none => {},
                .ref => try writer.print("#ref ", .{}),
                .ref_mut => try writer.print("#refmut ", .{}),
            }

            if (self.pool.getOptional(self.ty.index)) |type_info| switch (type_info) {
                .@"int" => |type_d| {
                    switch (type_d.signedness) {
                        .signed => try writer.print("s{}", .{ type_d.bits }),
                        .unsigned => try writer.print("u{}", .{ type_d.bits }),
                    }
                },

                .@"int_literal" => {
                    try writer.print("int_literal", .{});
                },
                .@"type" => {
                    try writer.print("#Type", .{});
                },

                .@"void" => {
                    try writer.print("void", .{});
                },
                .@"noreturn" => {
                    try writer.print("noreturn", .{});
                },

                .@"struct" => {
                    try writer.print("struct_{}", .{ self.ty.index });
                },

                .@"func" => {
                    try writer.print("func_{}", .{ self.ty.index });
                },
            } else {
                try writer.print("unregistered_{}", .{ self.ty.index });
            }
        }
    };
};



pub const TypePool = struct {
    pool: std.ArrayList(PoolItem),
    layouts: std.AutoHashMap(TypeIndex, TypeLayout),

    pub const TypeLayout = struct {
        comptime_size: ?std.math.big.int.Managed,
        runtime_size: ?std.math.big.int.Managed,
        runtime_alignment: ?std.math.big.int.Managed,

        pub fn deinit(self: *TypeLayout) void {
            if (self.comptime_size) |*ct_size| ct_size.deinit();
            if (self.runtime_size) |*rt_size| rt_size.deinit();
            if (self.runtime_alignment) |*rt_align| rt_align.deinit();
        }
    };

    pub const indexOfFirstPoolItem: TypeIndex = 131076;

    pub fn deinit(self: *TypePool, allocator: std.mem.Allocator) void {
        for (self.pool.items) |pool_item| pool_item.deinit(allocator);
        self.pool.deinit(allocator);

        var it = self.layouts.valueIterator();
        while (it.next()) |layout| layout.deinit();
        self.layouts.deinit();
    }

    /// callee owns the result
    pub fn getOptional(self: TypePool, index: TypeIndex) ?TypeInfo {
        return switch (index) {
            0...65535      => .{ .@"int" = .{ .bits = @truncate(index-0),     .signedness = .signed   } },
            65536...131071 => .{ .@"int" = .{ .bits = @truncate(index-65536), .signedness = .unsigned } },

            131072 => .@"int_literal",

            131073 => .@"type",

            131074 => .@"void",
            131075 => .@"noreturn",

            else => {
                if (self.pool.items.len <= index-131076) return null;

                switch (self.pool.items[index-131076]) {
                    .@"struct" => |d| return .{ .@"struct" = d },
                    .@"func" => |d| return .{ .@"func" = d },
                }
            },
        };
    }

    /// callee owns the result
    pub fn get(self: TypePool, index: TypeIndex) TypeInfo {
        return self.getOptional(index).?;
    }

    /// callee owns `info`
    pub fn put(self: *TypePool, info: TypeInfo, gpa: std.mem.Allocator) !TypeIndex {
        switch (info) {
            .@"int" => |d| return @as(TypeIndex, @intFromEnum(d.signedness))*65536 + @as(TypeIndex, d.bits),

            .@"int_literal" => return 131072,

            .@"type" => return 131073,

            .@"void" => return 131074,
            .@"noreturn" => return 131075,

            .@"struct" => |d| {
                const result = self.pool.items.len+131076;

                try self.pool.append(gpa, .{ .@"struct" = d });
                return @truncate(result);
            },

            .@"func" => |d| {
                for (self.pool.items, 131076..) |pool_type_info, i| {
                    if (pool_type_info == .@"func" and
                        d.ret_ty == pool_type_info.@"func".ret_ty
                        and std.mem.eql(TypeIndex, d.param_tys, pool_type_info.@"func".param_tys)
                    ) {
                        d.deinit(gpa);
                        return @truncate(i);
                    }
                }

                const result = self.pool.items.len+131076;

                try self.pool.append(gpa, .{ .@"func" = d });
                return @truncate(result);
            }
        }
    }

    /// works only on TypeInfos that dont require pool to exist
    pub fn getStatic(info: TypeInfo) TypeIndex {
        return switch (info) {
            .@"int" => |d| return @as(TypeIndex, @intFromEnum(d.signedness))*65536 + @as(TypeIndex, d.bits),

            .@"int_literal" => return 131072,

            .@"type" => return 131073,

            .@"void" => return 131074,
            .@"noreturn" => return 131075,

            inline else => |_, tag| {
                if (@inComptime()) {
                    @compileError("TypeInfo " ++ @tagName(tag) ++ " requires pool to exist");
                } else {
                    std.debug.panic("TypeInfo {s} requires pool to exist", .{ @tagName(tag) });
                }
            },
        };
    }


    pub const PoolItem = union(enum) {
        @"struct": TypeInfo.Struct,
        @"func": TypeInfo.Func,

        pub fn deinit(self: PoolItem, allocator: std.mem.Allocator) void {
            switch (self) {
                .@"struct" => |d| d.deinit(allocator),
                .@"func"   => |d| d.deinit(allocator),
            }
        }
    };
};
pub const Inliner = struct {
    cwd: std.Io.Dir,
    io: std.Io,
    gpa: std.mem.Allocator,

    pool: TypePool,
    cached_files: std.ArrayList(struct { file_path: []const u8, file_code: [:0]const u8, type_index: TypeIndex, span: Span }) = .empty,

    static_values: std.ArrayList(StaticValue) = .empty,
    func_defs: std.ArrayList(FuncDef) = .empty,
    // subst_macroses: 0,

    instructions: std.ArrayList(Instruction) = .empty,
    instructions__source_locs: std.ArrayList(InstructionsSourceLoc) = .empty,

    inst_infos: std.AutoHashMap(usize, InstInfo),


    /// bridge beetwen inliner and restricter stages + caching previously computed things in inliner (~)  (MAYBE_RENAME)
    pub const InstInfo = struct {
        value_info: ?ValueInfo = null,
        inst_specific: ?InstSpecific = null,
        coerse_to: ?TypeIndex = null,

        pub const ValueInfo = union(enum) {
            known_value: ValueContainer,
            known_ty: Type,

            /// index of static_value
            static_value: usize,
            // /// index of instruction
            // local_decl: usize,

            pub fn deinit(self: ValueInfo, allocator: std.mem.Allocator) void {
                switch (self) {
                    .known_value => |d| {
                        d.deinitFull(allocator);
                    },
                    .known_ty => {},
                    .static_value => {},
                }
            }
        };
        pub const InstSpecific = union(enum) {
            call: Call,
            block: Block,
            decl: Decl,


            pub const Call = union(enum) {
                direct_call: u32,
                ptr_call,
            };

            pub const Block = struct {
                child_decls: []const usize
            };

            pub const Decl = struct {
                parent_block: usize,
            };

            pub fn deinit(self: InstSpecific, allocator: std.mem.Allocator) void {
                switch (self) {
                    .call => {},
                    .block => |d| {
                        allocator.free(d.child_decls);
                    },
                    .decl => {},
                }
            }
        };

        pub fn deinit(self: InstInfo, allocator: std.mem.Allocator) void {
            if (self.value_info) |value_info| value_info.deinit(allocator);
            if (self.inst_specific) |inst_specific| inst_specific.deinit(allocator);
        }
    };


    pub const InstructionsSourceLoc = struct {
        instructions: Span,
        file_index: usize,
    };

    // pub const LabelInfo = struct {
    //     name: []const u8,
    //
    //     breaks_at: std.ArrayList(usize),
    //     // continues_at: std.ArrayList(usize),
    //
    //     pub fn deinit(self: *LabelInfo, allocator: std.mem.Allocator) void {
    //         allocator.free(self.name);
    //         self.breaks_at.deinit(allocator);
    //     }
    // };

    pub const StaticValue = struct {
        parent_ty: TypeIndex,
        value: Value,

        pub const Value = union(enum) {
            unevaluated: struct { ty: ?Span, value: Span },
            evaluated: ValueContainer,
        };

        pub fn deinit(self: StaticValue, allocator: std.mem.Allocator) void {
            switch (self.value) {
                .unevaluated => {},
                .evaluated => |d| d.deinitFull(allocator),
            }
        }
    };

    pub const FuncDef = struct {
        params: []Param,
        ret_ty: TypeIndex,
        body: Span,

        parent: DeclsParent,

        checked: bool = false,

        pub const Param = struct { name: []const u8, ty: TypeIndex };


        pub fn deinit(self: FuncDef, allocator: std.mem.Allocator) void {
            for (self.params) |param| {
                allocator.free(param.name);
            }
            allocator.free(self.params);
        }

        pub fn getTypeInfo(self: FuncDef, allocator: std.mem.Allocator) !TypeInfo {
            const result: TypeInfo.Func = .{
                .param_tys = try allocator.alloc(TypeIndex, self.params.len),
                .ret_ty = self.ret_ty,
            };

            for (self.params, result.param_tys) |param, *out| {
                out.* = param.ty;
            }

            return .{ .@"func" = result };
        }


    };


    pub fn deinit(self: *Inliner) void {
        self.cwd.close(self.io);


        for (self.instructions.items) |instruction| {
            instruction.tag.deinit(self.gpa);
        }
        self.instructions.deinit(self.gpa);

        self.instructions__source_locs.deinit(self.gpa);


        for (self.cached_files.items) |cached_file| {
            self.gpa.free(cached_file.file_code);
            self.gpa.free(cached_file.file_path);
        }
        self.cached_files.deinit(self.gpa);


        self.pool.deinit(self.gpa);


        for (self.static_values.items) |static_value| {
            static_value.deinit(self.gpa);
        }
        self.static_values.deinit(self.gpa);


        for (self.func_defs.items) |func_def| {
            func_def.deinit(self.gpa);
        }
        self.func_defs.deinit(self.gpa);

        var it = self.inst_infos.iterator();
        while (it.next()) |inst_info| {
            inst_info.value_ptr.deinit(self.gpa);
        }
        self.inst_infos.deinit();
    }

    pub fn getFileIndexByInstructionIndex(self: *Inliner, instruction_index: usize) error{ InstructionIndexIsNotRegistered }!usize {
        for (self.instructions__source_locs.items) |source_loc| {
            if (source_loc.instructions.start <= instruction_index and instruction_index < source_loc.instructions.end) return source_loc.file_index;
        }

        return error.InstructionIndexIsNotRegistered;
    }



    pub fn putTypeToInstInfos(self: *Inliner, instruction_index: usize, ty: Type) !void {
        const entry = try self.inst_infos.getOrPutValue(instruction_index, .{});

        if (entry.value_ptr.value_info) |value_info| {
            switch (value_info) {
                .known_ty => {
                    std.log.err("Inliner.putValueToInstInfos(): attempt to replace type with another type at {}", .{ instruction_index });

                    return error.AlreadyKnown;
                },
                .known_value => |known_value| {
                    if (known_value.ty != ty) {
                        std.log.err("Inliner.putValueToInstInfos(): mismatch between given type and type of already known value at {}", .{ instruction_index });

                        return error.TypeMismatch;
                    } else {
                        std.log.debug("Inliner.putValueToInstInfos(): attempt to replace value with type at {}", .{ instruction_index });
                    }
                },

                .static_value => {
                    std.log.err("Inliner.putValueToInstInfos(): attempt to replace static_decl_origin with type at {}", .{ instruction_index });

                    return error.AlreadyKnown;
                },
            }
        } else {
            std.log.debug("Inliner.putTypeToInstInfos(): put type to {}", .{ instruction_index });

            entry.value_ptr.value_info = .{ .known_ty = ty };
        }
    }

    /// callee owns `value`
    pub fn putValueToInstInfos(self: *Inliner, instruction_index: usize, value: ValueContainer) !void {
        errdefer value.deinitFull(self.gpa);

        const entry = try self.inst_infos.getOrPutValue(instruction_index, .{});

        if (entry.value_ptr.value_info) |*value_info| {
            switch (value_info.*) {
                .known_ty => |known_ty| {
                    if (known_ty != value.ty) {
                        std.log.err("Inliner.putValueToInstInfos(): mismatch between type of given value and already known type at {}", .{ instruction_index });

                        return error.TypeMismatch;
                    } else {
                        std.log.debug("Inliner.putValueToInstInfos(): put value to {}", .{ instruction_index });

                        value_info.* = .{ .known_value = value };
                    }
                },
                .known_value => {
                    std.log.err("Inliner.putValueToInstInfos(): attempt to replace value with another value at {}", .{ instruction_index });

                    return error.AlreadyKnown;
                },

                .static_value => {
                    std.log.err("Inliner.putValueToInstInfos(): attempt to replace static_decl_origin with value at {}", .{ instruction_index });

                    return error.AlreadyKnown;
                },
            }
        } else {
            std.log.debug("Inliner.putValueToInstInfos(): put value to {}", .{ instruction_index });

            entry.value_ptr.value_info = .{ .known_value = value };
        }
    }


    pub fn getTypeFromInstInfos(self: *Inliner, instruction_index: usize) ?Type {
        if (self.inst_infos.get(instruction_index)) |inst_info| {
            if (inst_info.value_info) |value_info| {
                switch (value_info) {
                    .known_ty => |known_ty| {
                        std.log.debug("Inliner.getTypeFromInstInfos(): got type from {}", .{ instruction_index });

                        return known_ty;
                    },
                    .known_value => |known_value| {
                        std.log.debug("Inliner.getTypeFromInstInfos(): got type from {} (from value)", .{ instruction_index });

                        return known_value.ty;
                    },

                    .static_value => |static_value_index| switch (self.static_values.items[static_value_index].value) { // maybe it will always be .evaluated (TODO)
                        .evaluated => |value| {
                            std.log.debug("Inliner.getTypeFromInstInfos(): got type from {} (from static_decl_origin)", .{ instruction_index });

                            return value.ty;
                        },
                        .unevaluated => {
                            std.log.debug("Inliner.getTypeFromInstInfos(): attempt to get type from {} (from static_decl_origin)", .{ instruction_index });

                            return null;
                        },
                    }
                }
            } else {
                std.log.debug("Inliner.getTypeFromInstInfos(): attempt to get type from {}", .{ instruction_index });

                return null;
            }
        } else {
            std.log.debug("Inliner.getTypeFromInstInfos(): attempt to get type from {}", .{ instruction_index });

            return null;
        }
    }

    /// callee owns the result
    pub fn getValueFromInstInfos(self: *Inliner, instruction_index: usize) ?ValueContainer {
        if (self.inst_infos.get(instruction_index)) |inst_info| {
            if (inst_info.value_info) |value_info| {
                switch (value_info) {
                    .known_ty => {
                        std.log.debug("Inliner.getValueFromInstInfos(): attempt to get value from {} (from type)", .{ instruction_index });

                        return null;
                    },
                    .known_value => |known_value| {
                        std.log.debug("Inliner.getValueFromInstInfos(): got value from {}", .{ instruction_index });

                        return known_value;
                    },

                    .static_value => |static_value_index| switch (self.static_values.items[static_value_index].value) { // maybe it will always be .evaluated (TODO)
                        .evaluated => |value| {
                            std.log.debug("Inliner.getValueFromInstInfos(): got value from {} (from static decl origin)", .{ instruction_index });

                            return value;
                        },
                        .unevaluated => {
                            std.log.debug("Inliner.getValueFromInstInfos(): attempt to get value from {} (from static decl origin)", .{ instruction_index });

                            return null;
                        },
                    },
                }
            } else {
                std.log.debug("Inliner.getValueFromInstInfos(): attempt to get value from {}", .{ instruction_index });

                return null;
            }
        } else {
            std.log.debug("Inliner.getValueFromInstInfos(): attempt to get value from {}", .{ instruction_index });

            return null;
        }
    }

    pub fn getStaticDeclOriginFromInstInfos(self: *Inliner, instruction_index: usize) ?usize {
        if (self.inst_infos.get(instruction_index)) |inst_info| {
            if (inst_info.value_info) |value_info| {
                switch (value_info) {
                    .known_ty => {
                        std.log.debug("Inliner.getDeclOriginFromInstInfos(): attempt to get static decl origin from {} (from type)", .{ instruction_index });

                        return null;
                    },
                    .known_value => {
                        std.log.debug("Inliner.getDeclOriginFromInstInfos(): attempt to get static decl origin from {} (from value)", .{ instruction_index });

                        return null;
                    },

                    .static_value => |static_value_index| {
                        std.log.debug("Inliner.getDeclOriginFromInstInfos(): got static decl origin from {}", .{ instruction_index });

                        return static_value_index;
                    },
                }
            } else {
                std.log.debug("Inliner.getDeclOriginFromInstInfos(): attempt to get value from {}", .{ instruction_index });

                return null;
            }
        } else {
            std.log.debug("Inliner.getDeclOriginFromInstInfos(): attempt to get value from {}", .{ instruction_index });

            return null;
        }
    }
};
pub const InlineTimeInterpreter = struct {
    inliner: *Inliner,
    jobs: std.ArrayList(*Job) = .empty,


    pub const Job = struct {
        parent: ?*Job,
        values: std.ArrayList(ValueContainer) = .empty,
        specific: JobSpecific,


        pub fn deinit(self: *Job, allocator: std.mem.Allocator) void {
            for (self.values.items) |value| value.deinitFull(allocator);
            self.values.deinit(allocator);

            self.specific.deinit(allocator);
        }

        pub fn step(self: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
            return try self.specific.step(self, it_interpretator);
        }
    };

    pub const JobSpecific = union(enum) {
        start: Start,

        compute: Compute,
        compute_ty: ComputeType,

        drop: Drop,
        // (MAYBE_RENAME)
        broadcast: Broadcast,

        get_member: GetMember,
        get_static_value: GetStaticValue, // long jump

        ty_check_func_body: TypeCheckFuncBody, // long jump
        ty_check_func_body_obj: TypeCheckFuncBodyObj,

        remove_ref_opt: RemoveRefOpt,

        size_of: SizeOf,

        import: Import, // long jump

        // resolve_field_tys: ResolveFieldTypes, // long jump


        pub const Start = struct {
            pub fn step(self: *Start, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                _ = &self;

                const result = job.values.pop().?;
                it_interpretator.finishJobAssumeDrained();

                return result;
            }
        };

        pub const Compute = struct {
            index: usize,
            coerce_to: ?TypeIndex = null,
            remove_ref: bool = false,

            state: State = .start,

            pub const State = enum {
                start,
                asking_for_values,
                computing,
                returning_result,
            };

            pub fn step(self: *Compute, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                const gpa = it_interpretator.inliner.gpa;
                const instruction = it_interpretator.inliner.instructions.items[self.index];

                if (self.coerce_to != null) return utils.todoAsError();

                if (self.state == .start) {

                    if (it_interpretator.inliner.getValueFromInstInfos(self.index)) |known_value| {
                        try job.parent.?.values.append(gpa, try known_value.clone(gpa));
                        it_interpretator.finishJobAssumeDrained();
                    } else {
                        self.state = .asking_for_values;
                    }

                } else if (self.state == .returning_result and (instruction.tag != .identifier)) {

                    const result = job.values.pop().?;

                    try it_interpretator.inliner.putValueToInstInfos(self.index, try result.clone(gpa));

                    try job.parent.?.values.append(gpa, result);

                    it_interpretator.finishJobAssumeDrained();

                } else switch (instruction.tag) {
                    .struct_def => |d| switch (self.state) {
                        .asking_for_values => self.state = .computing,
                        .computing => {
                            if (d.fields.len != 0) return utils.todoAsError();

                            const result: TypeInfo.Struct = .{
                                .decls = try gpa.alloc(TypeInfo.StaticDecl, d.decls.len),
                                .parent = .none,
                            };

                            for (d.decls, result.decls) |decl, *out| {
                                out.name = try gpa.dupe(u8, decl.name);

                                out.static_value_index = it_interpretator.inliner.static_values.items.len;
                                try it_interpretator.inliner.static_values.append(gpa, .{ .parent_ty = undefined, .value = .{ .unevaluated = .{
                                    .ty = decl.ty,
                                    .value = decl.value,
                                } } });
                            }

                            const type_index = try it_interpretator.inliner.pool.put(.{ .@"struct" = result }, gpa);

                            for (it_interpretator.inliner.pool.pool.items[type_index-TypePool.indexOfFirstPoolItem].@"struct".decls) |decl| {
                                it_interpretator.inliner.static_values.items[decl.static_value_index].parent_ty = type_index;
                            }


                            try job.values.append(gpa, try .fromType(.from_index(type_index), gpa));
                            self.state = .returning_result;
                        },
                        else => unreachable,
                    },

                    .func_def => |d| switch (self.state) {
                        .asking_for_values => {
                            for (d.params) |param_d| {
                                _ = try it_interpretator.appendJob(.{
                                    .parent = job,
                                    .specific = .{ .compute = .{
                                        .index = param_d.ty.start,
                                    } },
                                });
                            }

                            _ = try it_interpretator.appendJob(.{
                                .parent = job,
                                .specific = .{ .compute = .{
                                    .index = d.ret_ty.start,
                                } },
                            });

                            self.state = .computing;
                        },
                        .computing => {
                            var result: Inliner.FuncDef = .{
                                .params = try gpa.alloc(Inliner.FuncDef.Param, d.params.len),
                                .ret_ty = undefined,

                                .parent = it_interpretator.getDeclsParent(job),

                                .body = d.body,
                            };

                            for (d.params, result.params) |param, *out| {
                                out.name = try gpa.dupe(u8, param.name);
                                out.ty = (try job.values.pop().?.toTypeDeinitFull(gpa)).index; // TODO checks
                            }
                            result.ret_ty = (try job.values.pop().?.toTypeDeinitFull(gpa)).unwrap_to_index(); // TODO checks

                            const result_index: u32 = @truncate(it_interpretator.inliner.func_defs.items.len); // TODO checks
                            try it_interpretator.inliner.func_defs.append(gpa, result);

                            const result_ty_index: TypeIndex = try it_interpretator.inliner.pool.put(try result.getTypeInfo(gpa), gpa);


                            try job.values.append(gpa, (try ValueContainer.fromInt(u32, result_index, gpa)).withTy(.from_index(result_ty_index)));
                            self.state = .returning_result;
                        },
                        else => unreachable,
                    },

                    .identifier => |d| switch (self.state) {
                        .asking_for_values => {
                            if (std.mem.eql(u8, d, "void")) {
                                // TODO: @builtin
                                try job.values.append(gpa, try .fromType(.from_index(comptime TypePool.getStatic(.@"void")), gpa));
                            } else if (TypeInfo.Int.parseStringToInt(d)) |int_info| {
                                try job.values.append(gpa, try .fromType(.from_index(TypePool.getStatic(.{
                                    .@"int" = int_info catch |err| switch (err) {
                                        error.LeadingZeros => {
                                            const file_index = try it_interpretator.inliner.getFileIndexByInstructionIndex(self.index);

                                            const file_code = it_interpretator.inliner.cached_files.items[file_index].file_code;
                                            const file_path = it_interpretator.inliner.cached_files.items[file_index].file_path;

                                            const code_span = Span{ .start = instruction.loc.start+1, .end = instruction.loc.start+2 };

                                            // TODO: detecting multiple leading zeros

                                            utils.highlightCode(file_code, file_path, code_span, "error: bit width contains leading zeros", .{});
                                            return err;
                                        },
                                        error.BitWidthTooLarge => {
                                            const file_index = try it_interpretator.inliner.getFileIndexByInstructionIndex(self.index);

                                            const file_code = it_interpretator.inliner.cached_files.items[file_index].file_code;
                                            const file_path = it_interpretator.inliner.cached_files.items[file_index].file_path;

                                            const code_span = Span{ .start = instruction.loc.start+1, .end = instruction.loc.end };

                                            utils.highlightCode(file_code, file_path, code_span, "error: bit width exceeds maximum of 65535", .{});
                                            return err;
                                        },
                                    }
                                })), gpa));
                            } else if (it_interpretator.getDeclsParent(job).getDecl(it_interpretator.inliner.*, d)) |decl| {
                                switch (decl) {
                                    .static_value => |static_value_index| {
                                        _ = try it_interpretator.appendJob(.{
                                            .parent = job,
                                            .specific = .{ .get_static_value = .{
                                                .index = static_value_index
                                            } }
                                        });

                                        const entry = try it_interpretator.inliner.inst_infos.getOrPutValue(self.index, .{});
                                        entry.value_ptr.value_info = .{ .static_value = static_value_index };
                                    },
                                }
                            } else {
                                const file_index = try it_interpretator.inliner.getFileIndexByInstructionIndex(self.index);

                                const file_code = it_interpretator.inliner.cached_files.items[file_index].file_code;
                                const file_path = it_interpretator.inliner.cached_files.items[file_index].file_path;

                                const code_span = instruction.loc;

                                utils.highlightCode(file_code, file_path, code_span, "error: use of undeclarated identifier `{f}`", .{ std.fmt.Alt([]const u8, utils.formatRawString){ .data = d } });
                                return error.UseOfUndeclaratedIdentifier;
                            }

                            self.state = .computing;
                        },
                        .computing => {
                            self.state = .returning_result;
                        },
                        .returning_result => {
                            const result = job.values.pop().?;

                            try job.parent.?.values.append(gpa, result);

                            it_interpretator.finishJobAssumeDrained();
                        },
                        else => unreachable,
                    },

                    inline else => |_, tag| {
                        std.debug.print("todo: {s}\n", .{ @tagName(tag) });
                        return utils.todoAsError();
                    },
                }

                return null;
            }
        };
        pub const ComputeType = struct {
            index: usize,
            coerce_to: ?TypeIndex = null,
            remove_ref: bool = false,

            state: State = .start,

            pub const State = enum {
                start,

                stage0,
                stage1,
                stage2,
                stage3,
                stage4,

                returning_value,
            };

            pub fn step(self: *ComputeType, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                const gpa = it_interpretator.inliner.gpa;
                const instruction = it_interpretator.inliner.instructions.items[self.index];

                if (self.state == .start) {

                    if (it_interpretator.inliner.getTypeFromInstInfos(self.index)) |known_ty| {
                        try job.parent.?.values.append(gpa, try .fromType(known_ty, gpa));
                        it_interpretator.finishJobAssumeDrained();
                    } else {
                        self.state = .stage0;
                    }

                } if (self.state == .returning_value and (instruction.tag != .identifier and instruction.tag != .int)) {

                    const result = job.values.pop().?;

                    try it_interpretator.inliner.putTypeToInstInfos(self.index, try result.toType());

                    try job.parent.?.values.append(gpa, result);

                    it_interpretator.finishJobAssumeDrained();

                } else switch (instruction.tag) {
                    .struct_def => switch (self.state) {
                        .stage0 => {
                            if (self.coerce_to != null) return utils.todoAsError(); // TODO

                            _ = try it_interpretator.appendJob(.{
                                .parent = job,
                                .specific = .{ .compute = .{
                                    .index = self.index,
                                } },
                            });

                            self.state = .stage1;
                        },
                        .stage1 => {
                            const result = job.values.pop().?;

                            try job.values.append(gpa, try .fromType(result.typeOfDeinitFull(gpa), gpa)); // it's guaranteed that .type == comptime TypePool.getStatic(.@"type"); Just for the sake of clarity

                            self.state = .returning_value;
                        },

                        else => unreachable,
                    },

                    .func_def => switch (self.state) {
                        .stage0 => {
                            if (self.coerce_to != null) return utils.todoAsError(); // TODO

                            _ = try it_interpretator.appendJob(.{
                                .parent = job,
                                .specific = .{ .compute = .{
                                    .index = self.index,
                                } },
                            });

                            self.state = .stage1;
                        },
                        .stage1 => {
                            const result = job.values.pop().?;

                            try job.values.append(gpa, try .fromType(result.typeOfDeinitFull(gpa), gpa));

                            self.state = .returning_value;
                        },

                        else => unreachable,
                    },

                    .block => |instruction_d| switch (self.state) {
                        .stage0 => {
                            if (self.coerce_to != null) return utils.todoAsError(); // TODO

                            for (0..instruction_d.body.len) |body_part_i| {
                                _ = try it_interpretator.appendJob(.{
                                    .parent = job,
                                    .specific = .{ .compute_ty = .{
                                        .index = instruction_d.body[instruction_d.body.len-1-body_part_i].start,
                                    } },
                                });
                            }

                            var child_decls: std.ArrayList(usize) = .empty;

                            for (instruction_d.body, 0..) |body_part, i| {
                                if (it_interpretator.inliner.instructions.items[body_part.start].tag == .decl) {
                                    const entry = try it_interpretator.inliner.inst_infos.getOrPutValue(self.index, .{});
                                    entry.value_ptr.inst_specific = .{ .decl = .{ .parent_block = self.index } };

                                    try child_decls.append(gpa, i);
                                }
                            }

                            const entry = try it_interpretator.inliner.inst_infos.getOrPutValue(self.index, .{});
                            entry.value_ptr.inst_specific = .{ .block = .{ .child_decls = try child_decls.toOwnedSlice(gpa) } };

                            self.state = .stage1;
                        },

                        .stage1 => {
                            var is_noreturn = false;

                            for (0..instruction_d.body.len) |i| {
                                // warnings/errors like 'unreachable code' (TODO)

                                switch (job.values.items[i].toType() catch unreachable) {
                                    .from_index(comptime TypePool.getStatic(.@"void")) => {},
                                    .from_index(comptime TypePool.getStatic(.@"noreturn")) => {
                                        is_noreturn = true;
                                    },

                                    else => return utils.todoAsError(), // warnings/errors like 'ignored non-void value' (TODO)
                                }
                            }

                            for (0..instruction_d.body.len) |_| job.values.pop().?.deinitFull(gpa);

                            if (is_noreturn) {
                                try job.values.append(gpa, try .fromType(.from_index(comptime TypePool.getStatic(.@"noreturn")), gpa));
                            } else {
                                try job.values.append(gpa, try .fromType(.from_index(comptime TypePool.getStatic(.@"void")), gpa));
                            }

                            self.state = .returning_value;
                        },

                        else => unreachable,
                    },

                    .call => |instruction_d| switch (self.state) {
                        .stage0 => {
                            if (self.coerce_to != null) return utils.todoAsError(); // TODO

                            _ = try it_interpretator.appendJob(.{
                                .parent = job,
                                .specific = .{ .compute_ty = .{
                                    .index = instruction_d.callee.start,
                                } },
                            });

                            if (instruction_d.args.len != 0) return utils.todoAsError();

                            for (instruction_d.args) |arg| {
                                _ = try it_interpretator.appendJob(.{
                                    .parent = job,
                                    .specific = .{ .compute_ty = .{
                                        .index = arg.start,
                                        .remove_ref = true,
                                    } }
                                });
                            }

                            self.state = .stage1;
                        },
                        .stage1 => {
                            const func_ty = try job.values.pop().?.toTypeDeinitFull(gpa);

                            if (it_interpretator.inliner.pool.get(func_ty.index) == .@"func") {
                                const job1 = try it_interpretator.appendJob(.{
                                    .parent = job,
                                    .specific = .{ .remove_ref_opt = .{} },
                                });

                                _ = try it_interpretator.appendJob(.{
                                    .parent = job1,
                                    .specific = .{ .compute = .{
                                        .index = instruction_d.callee.start,
                                    } },
                                });

                                self.state = .stage2;
                            } else {
                                const file_index = try it_interpretator.inliner.getFileIndexByInstructionIndex(self.index);

                                const file_code = it_interpretator.inliner.cached_files.items[file_index].file_code;
                                const file_path = it_interpretator.inliner.cached_files.items[file_index].file_path;

                                const code_span = instruction.loc;

                                utils.highlightCode(file_code, file_path, code_span, "error: call of uncallable (or pointer call, which is not implemented yet)", .{});
                                return error.CallOfUncallable; // TODO error + pointer call
                            }
                        },
                        .stage2 => {
                            const func = job.values.pop().?;
                            const func_index: u32 = try func.withTy(.from_index(comptime TypePool.getStatic(.{ .@"int" = .fromZigIntType(u32) }))).toIntDeinitFull(u32, gpa);

                            if (it_interpretator.inliner.func_defs.items[func_index].params.len != 0) return utils.todoAsError(); // TODO

                            try job.values.append(gpa, try .fromType(.from_index(it_interpretator.inliner.func_defs.items[func_index].ret_ty), gpa));

                            const entry = try it_interpretator.inliner.inst_infos.getOrPutValue(self.index, .{});
                            entry.value_ptr.inst_specific = .{ .call = .{ .direct_call = func_index } };

                            _ = try it_interpretator.appendJob(.{
                                .parent = job,
                                .specific = .{ .ty_check_func_body = .{
                                    .func_index = func_index,
                                } }
                            });

                            self.state = .returning_value;
                        },

                        else => unreachable,
                    },

                    .identifier => |instruction_d| switch (self.state) {
                        .stage0 => {
                            if (self.coerce_to != null) return utils.todoAsError(); // TODO

                            if (std.mem.eql(u8, instruction_d, "void")) {
                                // TODO: @builtin
                                try job.values.append(gpa, try .fromType(.from_index(comptime TypePool.getStatic(.@"void")), gpa));
                            } else if (it_interpretator.getDeclsParent(job).getDecl(it_interpretator.inliner.*, instruction_d)) |decl| {
                                switch (decl) {
                                    .static_value => |static_value_index| {
                                        _ = try it_interpretator.appendJob(.{
                                            .parent = job,
                                            .specific = .{ .get_static_value = .{
                                                .index = static_value_index
                                            } }
                                        });

                                        const entry = try it_interpretator.inliner.inst_infos.getOrPutValue(self.index, .{});
                                        entry.value_ptr.value_info = .{ .static_value = static_value_index };
                                    },
                                }
                            } else {
                                const file_index = try it_interpretator.inliner.getFileIndexByInstructionIndex(self.index);

                                const file_code = it_interpretator.inliner.cached_files.items[file_index].file_code;
                                const file_path = it_interpretator.inliner.cached_files.items[file_index].file_path;

                                const code_span = instruction.loc;

                                utils.highlightCode(file_code, file_path, code_span, "error: use of undeclarated identifier `{f}`", .{ std.fmt.Alt([]const u8, utils.formatRawString){ .data = instruction_d } });
                                return error.UseOfUndeclaratedIdentifier;
                            }

                            self.state = .stage1;
                        },
                        .stage1 => {
                            try job.values.append(gpa, try .fromType(job.values.pop().?.typeOfDeinitFull(gpa), gpa));

                            self.state = .returning_value;
                        },
                        .returning_value => {
                            const result = job.values.pop().?;

                            try job.parent.?.values.append(gpa, result);

                            it_interpretator.finishJobAssumeDrained();
                        },
                        else => unreachable,
                    },

                    .decl => |instruction_d| switch (self.state) {
                        .stage0 => {
                            if (self.coerce_to != null) return utils.todoAsError(); // TODO

                            if (instruction_d.ty) |ty| {
                                _ = try it_interpretator.appendJob(.{
                                    .parent = job,
                                    .specific = .{ .compute = .{
                                        .index = ty.start,
                                        .remove_ref = true,
                                    } },
                                });

                                self.state = .stage1;
                            } else {
                                _ = try it_interpretator.appendJob(.{
                                    .parent = job,
                                    .specific = .{ .compute_ty = .{
                                        .index = instruction_d.value.start,
                                        .remove_ref = true,
                                    } },
                                });

                                self.state = .stage2;
                            }
                        },
                        .stage1 => {
                            const spec_ty = try job.values.pop().?.toTypeDeinitFull(gpa); // TODO: errors

                            _ = try it_interpretator.appendJob(.{
                                .parent = job,
                                .specific = .{ .compute_ty = .{
                                    .index = instruction_d.value.start,
                                    .remove_ref = true,
                                    .coerce_to = spec_ty.unwrap_to_index(), // TODO
                                } },
                            });

                            _ = try it_interpretator.appendJob(.{
                                .parent = job,
                                .specific = .{ .size_of = .{
                                    .ty_index = spec_ty.unwrap_to_index(), // TODO
                                } },
                            });

                            self.state = .stage3;
                        },
                        .stage2 => {
                            const value_ty = try job.values.getLast().toType();

                            _ = try it_interpretator.appendJob(.{
                                .parent = job,
                                .specific = .{ .size_of = .{
                                    .ty_index = value_ty.unwrap_to_index(),
                                } },
                            });

                            self.state = .stage3;
                        },
                        .stage3 => {
                            const value_ty = try job.values.pop().?.toTypeDeinitFull(gpa);

                            if (it_interpretator.inliner.pool.layouts.get(value_ty.unwrap_to_index()).?.runtime_size == null) {
                                if (instruction_d.ty) |ty| {
                                    const file_index = try it_interpretator.inliner.getFileIndexByInstructionIndex(instruction_d.value.start);

                                    const file_code = it_interpretator.inliner.cached_files.items[file_index].file_code;
                                    const file_path = it_interpretator.inliner.cached_files.items[file_index].file_path;

                                    const code_span = it_interpretator.inliner.instructions.items[ty.start].loc;

                                    utils.highlightCode(file_code, file_path, code_span, "error: specified type ({f}) has no runtime size", .{ value_ty.toFormatter(&it_interpretator.inliner.pool) });
                                    return error.TypeWithNoRuntimeSize;
                                } else {
                                    const file_index = try it_interpretator.inliner.getFileIndexByInstructionIndex(instruction_d.value.start);

                                    const file_code = it_interpretator.inliner.cached_files.items[file_index].file_code;
                                    const file_path = it_interpretator.inliner.cached_files.items[file_index].file_path;

                                    const code_span = it_interpretator.inliner.instructions.items[instruction_d.value.start].loc;

                                    utils.highlightCode(file_code, file_path, code_span, "error: this value has a type ({f}) with no runtime size", .{ value_ty.toFormatter(&it_interpretator.inliner.pool) });
                                    return error.TypeWithNoRuntimeSize;
                                }
                            }

                            try job.values.append(gpa, try .fromType(.from_index(comptime TypePool.getStatic(.@"void")), gpa));

                            self.state = .returning_value;
                        },
                        else => unreachable,
                    },

                    .int => |instruction_d| switch (self.state) {
                        .stage0 => {
                            var data = try std.math.big.int.Managed.init(gpa);
                            errdefer data.deinit();

                            var base: u8 = 10;
                            var has_base_prefix: bool = false;

                            if (instruction_d.len > 2 and instruction_d[0] == '0') switch (std.ascii.toLower(instruction_d[0])) {
                                'b' => {
                                    base = 2;
                                    has_base_prefix = true;
                                },
                                'x' => {
                                    base = 16;
                                    has_base_prefix = true;
                                },
                                else => {},
                            };

                            data.setString(base, if (has_base_prefix) instruction_d[2..] else instruction_d) catch |err| switch (err) {
                                std.mem.Allocator.Error.OutOfMemory => return err,
                                error.InvalidBase => unreachable,
                                error.InvalidCharacter => unreachable,
                            };

                            if (self.coerce_to) |coerce_to| switch (it_interpretator.inliner.pool.get(coerce_to)) {
                                .@"int" => |type_d| {
                                    if (type_d.signedness != .unsigned) return utils.todoAsError();

                                    const result = try gpa.alloc(u8, std.math.divCeil(usize, data.bitCountAbs(), 8) catch unreachable);

                                    data.toConst().writeTwosComplement(result, .little);

                                    try job.values.append(gpa, .{
                                        .data = result,
                                        .ty = .from_index(coerce_to)
                                    });
                                    data.deinit();
                                },
                                .@"int_literal" => {
                                    try job.values.append(gpa, try .fromBigInt(data, gpa));
                                },
                                else => {
                                    std.log.err("unable to coerce integer literal to type_{} (not an integer type)", .{ coerce_to });
                                    return utils.todoAsError();
                                },
                            } else {
                                try job.values.append(gpa, try .fromBigInt(data, gpa));
                            }

                            self.state = .returning_value;
                        },
                        .returning_value => {
                            const value = job.values.pop().?;
                            try it_interpretator.inliner.putValueToInstInfos(self.index, value);

                            try job.parent.?.values.append(gpa, try .fromType(value.ty, gpa));

                            it_interpretator.finishJobAssumeDrained();
                        },
                        else => unreachable,
                    },


                    inline else => |_, tag| {
                        std.debug.print("todo: {t}\n", .{ tag });
                        return utils.todoAsError();
                    },
                }

                return null;
            }
        };

        pub const Drop = struct {
            pub fn step(self: *Drop, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                _ = self;

                job.values.pop().?.deinitFull(it_interpretator.inliner.gpa);

                it_interpretator.finishJobAssumeDrained();

                return null;
            }
        };
        pub const Broadcast = struct {
            extra_parents: []const *Job,

            pub fn step(self: *Broadcast, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                const gpa = it_interpretator.inliner.gpa;

                const value = job.values.pop().?;

                try job.parent.?.values.append(gpa, try value.clone(gpa));
                for (self.extra_parents) |extra_parent| try extra_parent.values.append(gpa, try value.clone(gpa));

                value.deinitFull(gpa);

                it_interpretator.finishJobAssumeDrained();

                return null;
            }
        };

        pub const GetMember = struct {
            member: []const u8,

            state: State = .start,

            pub const State = enum {
                start,

                checking_ty_of_operand,

                type__computing_member,

                returning_result,
            };

            pub fn step(self: *GetMember, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                const gpa = it_interpretator.inliner.gpa;

                switch (self.state) {
                    .start => {
                        if (job.values.getLast().ty == Type.from_index(comptime TypePool.getStatic(.@"type"))) { // TODO type modificators inheritance
                            self.state = .checking_ty_of_operand;
                        } else {
                            return utils.todoAsError();
                        }
                    },

                    .checking_ty_of_operand => {
                        self.state = .type__computing_member;
                    },

                    .type__computing_member => {
                        const index = (try job.values.pop().?.toTypeDeinitFull(gpa)).unwrap_to_index(); // TODO type modificators inheritance
                        const ty = it_interpretator.inliner.pool.get(index);

                        const d: TypeInfo.Struct = switch (ty) {
                            .@"struct" => |d| d,
                            else => return utils.todoAsError(),
                        };

                        const static_value_index = (d.getDeclByName(self.member) orelse return error.NoSuchDecl).static_value_index;

                        _ = try it_interpretator.appendJob(.{
                            .parent = job,
                            .specific = .{ .get_static_value = .{
                                .index = static_value_index,
                            } },
                        });

                        self.state = .returning_result;
                    },

                    .returning_result => {
                        try job.parent.?.values.append(gpa, job.values.pop().?);
                        it_interpretator.finishJobAssumeDrained();
                    },
                }

                return null;
            }
        };
        pub const GetStaticValue = struct {
            index: usize,

            state: State = .start,

            pub const State = union(enum) {
                start,
                checking_if_evaluated,
                // computing_type,
                computing_value,
                // coercing_value,
                saving_value,
                returning_value,
            };


            pub fn step(self: *GetStaticValue, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                _ = &self;
                _ = &job;
                _ = &it_interpretator;

                const gpa = it_interpretator.inliner.gpa;

                switch (self.state) {
                    .start => {
                        self.state = .checking_if_evaluated;
                    },
                    .checking_if_evaluated => {
                        switch (it_interpretator.inliner.static_values.items[self.index].value) {
                            .evaluated => {
                                self.state = .returning_value;
                            },
                            .unevaluated => {
                                self.state = .computing_value;
                            },
                        }
                    },
                    // .computing_type,
                    .computing_value => {
                        _ = try it_interpretator.appendJob(.{ .parent = job, .specific = .{ .compute = .{
                            .index = it_interpretator.inliner.static_values.items[self.index].value.unevaluated.value.start,
                        } } });

                        self.state = .saving_value;
                    },
                    // .coercing_value,
                    .saving_value => {
                        it_interpretator.inliner.static_values.items[self.index].value = .{ .evaluated = job.values.pop().? };

                        self.state = .returning_value;
                    },
                    .returning_value => {
                        std.debug.assert(it_interpretator.inliner.static_values.items[self.index].value.evaluated.ty.modifier == .none); // TODO

                        try job.parent.?.values.append(gpa, try .fromReference(it_interpretator.inliner.static_values.items[self.index].value.evaluated.ty.index, .{
                            .place = .{ .static_value = self.index }, .offset = 0,
                        }, false, gpa));

                        it_interpretator.finishJobAssumeDrained();
                    },
                }

                return null;
            }
        };

        pub const TypeCheckFuncBody = struct {
            state: State = .start,
            func_index: u32,

            pub const State = union(enum) {
                start,
                checking,
                returning_result,
            };

            pub fn step(self: *TypeCheckFuncBody, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                _ = &job;
                _ = &it_interpretator;

                switch (self.state) {
                    .start => {
                        if (it_interpretator.inliner.func_defs.items[self.func_index].checked) self.state = .returning_result
                        else self.state = .checking;
                    },
                    .checking => {
                        const job0 = try it_interpretator.appendJob(.{
                            .parent = job,
                            .specific = .{ .drop = .{} },
                        });

                        _ = try it_interpretator.appendJob(.{
                            .parent = job0,
                            .specific = .{ .compute_ty = .{
                                .index = it_interpretator.inliner.func_defs.items[self.func_index].body.start,
                                .remove_ref = true,
                            } },
                        });

                        it_interpretator.inliner.func_defs.items[self.func_index].checked = true;

                        self.state = .returning_result;
                    },
                    .returning_result => {
                        it_interpretator.finishJobAssumeDrained();
                    },
                }

                return null;
            }
        };
        pub const TypeCheckFuncBodyObj = struct {
            state: State = .start,

            pub const State = union(enum) {
                start,
                stage0,
                returning_result,
            };

            pub fn step(self: *TypeCheckFuncBodyObj, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                _ = &job;
                _ = &it_interpretator;

                const gpa = it_interpretator.inliner.gpa;

                switch (self.state) {
                    .start => {
                        const value = job.values.getLast();

                        std.debug.assert(it_interpretator.inliner.pool.get(value.ty.index) == .@"func");
                        std.debug.assert(value.ty.modifier == .none);

                        self.state = .stage0;
                    },
                    .stage0 => {
                        const value = job.values.pop().?;

                        const func_index = try value.withTy(.from_index(comptime TypePool.getStatic(.{ .@"int" = .fromZigIntType(u32) }))).toIntDeinitFull(u32, gpa);

                        _ = try it_interpretator.appendJob(.{
                            .parent = job,
                            .specific = .{ .ty_check_func_body = .{
                                .func_index = func_index,
                            } },
                        });

                        self.state = .returning_result;
                    },
                    .returning_result => {
                        it_interpretator.finishJobAssumeDrained();
                    },
                }

                return null;
            }
        };

        pub const RemoveRefOpt = struct {
            state: State = .start,

            pub const State = enum {
                start,
                stage0,
                stage1,
                returning_result,
            };

            pub fn step(self: *RemoveRefOpt, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                _ = &job;
                _ = &it_interpretator;

                const gpa = it_interpretator.inliner.gpa;

                switch (self.state) {
                    .start => {
                        std.debug.assert(job.values.items.len == 1);

                        if (job.values.getLast().ty.modifier == .none) self.state = .returning_result
                        else self.state = .stage0;
                    },
                    .stage0 => {
                        const ty_index = job.values.getLast().ty.index;

                        _ = try it_interpretator.appendJob(.{
                            .parent = job,
                            .specific = .{ .size_of = .{
                                .ty_index = ty_index,
                            } },
                        });

                        self.state = .stage1;
                    },
                    .stage1 => {
                        const ty_index = job.values.getLast().ty.index;
                        const ref = try job.values.pop().?.toReferenceDeinitFull(gpa);

                        const size_of = computing_size_of: {
                            const ct_size = it_interpretator.inliner.pool.layouts.get(ty_index).?.comptime_size orelse {
                                return error.AttemptToRemoveReferenceFromValueWithNoCtSize;
                            };
                            break :computing_size_of ct_size.toInt(usize) catch {
                                return error.SizeExceedsHostLimits;
                            };
                        };


                        const result = ValueContainer{
                            .data = switch (ref.place) {
                                .static_value => |static_value_index| try gpa.dupe(u8, it_interpretator.inliner.static_values.items[static_value_index].value.evaluated.data[ref.offset..][0..size_of]),
                            },
                            .ty = .from_index(ty_index),
                        };

                        try job.values.append(gpa, result);

                        self.state = .returning_result;
                    },
                    .returning_result => {
                        try job.parent.?.values.append(gpa, job.values.pop().?);
                        it_interpretator.finishJobAssumeDrained();
                    },
                }

                return null;
            }
        };

        pub const SizeOf = struct {
            ty_index: TypeIndex,

            pub fn step(self: *SizeOf, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                _ = &job;

                const gpa = it_interpretator.inliner.gpa;

                if (!it_interpretator.inliner.pool.layouts.contains(self.ty_index)) {
                    const type_info = it_interpretator.inliner.pool.get(self.ty_index);

                    switch (type_info) {
                        .@"int" => |d| {
                            const byte_count: u16 = std.math.divCeil(u16, d.bits, 8) catch unreachable;

                            const alignment: u16 = switch (d.bits) {
                                0 => 1,
                                else => std.math.ceilPowerOfTwo(u16, byte_count) catch unreachable,
                            };

                            const rt_size: u16 = std.mem.alignForward(u16, byte_count, alignment);

                            try it_interpretator.inliner.pool.layouts.putNoClobber(self.ty_index, .{
                                .comptime_size = try .initSet(gpa, byte_count),
                                .runtime_size = try .initSet(gpa, rt_size),
                                .runtime_alignment = try .initSet(gpa, alignment),
                            });

                            // TODO: follow target ABI
                        },

                        .@"int_literal" => {
                            try it_interpretator.inliner.pool.layouts.putNoClobber(self.ty_index, .{
                                .comptime_size = try .initSet(gpa, @sizeOf(std.math.big.int.Managed)),
                                .runtime_size = null,
                                .runtime_alignment = null,
                            });
                        },
                        .@"type" => {
                            try it_interpretator.inliner.pool.layouts.putNoClobber(self.ty_index, .{
                                .comptime_size = try .initSet(gpa, 4),
                                .runtime_size = null,
                                .runtime_alignment = null,
                            });
                        },

                        .@"void" => return utils.todoAsError(),
                        .@"noreturn" => return utils.todoAsError(),

                        .@"struct" => return utils.todoAsError(),

                        .@"func" => {
                            try it_interpretator.inliner.pool.layouts.putNoClobber(self.ty_index, .{
                                .comptime_size = try .initSet(gpa, 4),
                                .runtime_size = null,
                                .runtime_alignment = null,
                            });
                        },
                    }
                }

                it_interpretator.finishJobAssumeDrained();

                return null;
            }
        };

        pub const Import = struct {
            file_path: []const u8,

            state: State = .start,
            cached_file_index: usize = undefined,

            pub const State = enum {
                start,

                checking_if_cached,

                computing,
                continuing_computing,

                returning,
            };

            pub fn step(self: *Import, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
                const gpa = it_interpretator.inliner.gpa;

                switch (self.state) {
                    .start => {
                        self.state = .checking_if_cached;
                    },

                    .checking_if_cached => {
                        var cached = false;
                        for (it_interpretator.inliner.cached_files.items) |cached_file| {
                            if (std.mem.eql(u8, self.file_path, cached_file.file_path)) {
                                try job.values.append(it_interpretator.inliner.gpa, try .fromType(.from_index(cached_file.type_index), it_interpretator.inliner.gpa));

                                cached = true;
                                self.state = .returning;

                                break;
                            }
                        }

                        if (!cached) {
                            self.state = .computing;
                        }
                    },

                    .computing => {
                        const file_code = try it_interpretator.inliner.cwd.readFileAllocOptions(it_interpretator.inliner.io, self.file_path, it_interpretator.inliner.gpa, .unlimited, .of(u8), 0);
                        errdefer it_interpretator.inliner.gpa.free(file_code);

                        const instructions_span = blk0: {
                            const file_ir = blk1: {
                                const file_tokens = try lexer.lexFile(file_code, self.file_path, it_interpretator.inliner.gpa, .only_invalid);
                                defer it_interpretator.inliner.gpa.free(file_tokens);

                                const file_node, var arena = try parser.parseFile(file_code, file_tokens, self.file_path, it_interpretator.inliner.gpa);
                                defer _ = arena.reset(.free_all);

                                const file_ir = try lowerer.lowerFile(file_code, self.file_path, file_node, it_interpretator.inliner.gpa);

                                break :blk1 file_ir;
                            };
                            errdefer {
                                for (file_ir) |instruction| {
                                    instruction.tag.deinit(it_interpretator.inliner.gpa);
                                }
                                it_interpretator.inliner.gpa.free(file_ir);
                            }

                            for (file_ir) |*instr| instr.tag.shiftMut(it_interpretator.inliner.instructions.items.len, .forward);


                            var instructions_span: Span = .{ .start = it_interpretator.inliner.instructions.items.len, .end = undefined };
                            try it_interpretator.inliner.instructions.appendSlice(it_interpretator.inliner.gpa, file_ir);
                            instructions_span.end = it_interpretator.inliner.instructions.items.len;

                            it_interpretator.inliner.gpa.free(file_ir);


                            break :blk0 instructions_span;
                        };

                        _ = try it_interpretator.appendJob(.{
                            .parent = job,
                            .specific = .{ .compute = .{
                                .index = instructions_span.start,
                            } },
                        });


                        self.cached_file_index = it_interpretator.inliner.cached_files.items.len;
                        try it_interpretator.inliner.cached_files.append(it_interpretator.inliner.gpa, .{
                            .file_path = try it_interpretator.inliner.gpa.dupe(u8, self.file_path),
                            .file_code = file_code,
                            .type_index = undefined,
                            .span = instructions_span,
                        });

                        try it_interpretator.inliner.instructions__source_locs.append(it_interpretator.inliner.gpa, .{
                            .instructions = instructions_span,
                            .file_index = self.cached_file_index,
                        });

                        self.state = .continuing_computing;
                    },

                    .continuing_computing => {
                        it_interpretator.inliner.cached_files.items[self.cached_file_index].type_index = (try job.values.getLast().toType()).unwrap_to_index();
                        self.state = .returning;
                    },

                    .returning => {
                        try job.parent.?.values.append(gpa, job.values.pop().?);
                        it_interpretator.finishJobAssumeDrained();
                    },
                }

                return null;
            }
        };

        // pub const ResolveFieldTypes = struct {
        //
        // };


        pub fn step(self: *JobSpecific, job: *Job, it_interpretator: *InlineTimeInterpreter) !?ValueContainer {
            switch (self.*) { inline else => |*d| {
                return try d.step(job, it_interpretator);
            } }
        }

        pub fn deinit(self: JobSpecific, allocator: std.mem.Allocator) void {
            switch (self) {
                .start => {},

                .compute => {},
                .compute_ty => {},

                .drop => {},
                .broadcast => |d| {
                    allocator.free(d.extra_parents);
                },

                .get_member => |d| {
                    allocator.free(d.member);
                },
                .get_static_value => {},

                .ty_check_func_body => {},
                .ty_check_func_body_obj => {},

                .remove_ref_opt => {},

                .size_of => {},

                .import => |d| {
                    allocator.free(d.file_path);
                },
            }
        }
    };


    pub fn deinit(self: *InlineTimeInterpreter) void {
        for (self.jobs.items) |job| self.deinitJob(job);
        self.jobs.deinit(self.inliner.gpa);
    }

    pub fn step(self: *InlineTimeInterpreter) !?ValueContainer {
        return try self.jobs.getLast().step(self);
    }

    /// (MAYBE_RENAME)
    pub fn stepBool(self: *InlineTimeInterpreter, result: *ValueContainer) !bool {
        result.* = (try self.step()) orelse return true;
        return false;
    }


    pub fn finishJob(self: *InlineTimeInterpreter) void {
        self.deinitJob(self.jobs.pop().?);
    }

    pub fn finishJobAssumeDrained(self: *InlineTimeInterpreter) void {
        std.debug.assert(self.jobs.getLast().values.items.len == 0);
        self.finishJob();
    }

    pub fn appendJob(self: *InlineTimeInterpreter, job: Job) !*Job {
        try self.jobs.append(self.inliner.gpa, try utils.createAndCopy(Job, self.inliner.gpa, job));

        return self.jobs.getLast();
    }


    pub fn deinitJob(self: InlineTimeInterpreter, job: *Job) void {
        job.deinit(self.inliner.gpa);
        self.inliner.gpa.destroy(job);
    }


    pub fn getDeclsParent(self: InlineTimeInterpreter, job: *Job) DeclsParent {
        var curr_job: *Job = job.parent orelse return .none;

        while (true) {
            switch (curr_job.specific) {
                .get_static_value => |d| {
                    return .{ .ty = self.inliner.static_values.items[d.index].parent_ty };
                },
                .ty_check_func_body => |d| {
                    return self.inliner.func_defs.items[d.func_index].parent;
                },
                .import => {
                    return .none;
                },
                else => {}
            }

            if (curr_job.parent) |parent| curr_job = parent
            else return .none;
        }
    }
};

pub const ValueContainer = struct {
    data: []u8, ty: Type,



    pub const Reference = struct {
        place: Place,
        offset: usize,

        pub const Place = union(enum) {
            static_value: usize,
        };
    };

    pub fn deinit(self: ValueContainer, allocator: std.mem.Allocator) void {
        allocator.free(self.data);
    }
    pub fn deinitFull(self: ValueContainer, allocator: std.mem.Allocator) void {
        if (self.ty == Type.from_index(comptime TypePool.getStatic(.@"int_literal"))) {
            var muu = (self.toBigInt() catch unreachable);
            muu.deinit();
        }
        allocator.free(self.data);
    }

    pub fn clone(self: ValueContainer, allocator: std.mem.Allocator) !ValueContainer {
        return .{
            .data = try allocator.dupe(u8, self.data),
            .ty = self.ty,
        };
    }


    pub fn fromInt(comptime T: type, value: T, allocator: std.mem.Allocator) !ValueContainer {
        const byte_count = comptime @divExact(@as(usize, @typeInfo(T).int.bits), @as(usize, 8));
        const data = try allocator.alloc(u8, byte_count);

        std.mem.writeInt(T, data[0..byte_count], value, .native);

        return .{
            .data = data,
            .ty = .from_index(comptime TypePool.getStatic(.{ .@"int" = .fromZigIntType(T) })),
        };
    }

    pub fn fromType(value: Type, allocator: std.mem.Allocator) !ValueContainer {
        return (try ValueContainer.fromInt(u32, value.to_u32(), allocator)).withTy(.from_index(comptime TypePool.getStatic(.@"type")));
    }

    /// callee owns `value`
    pub fn fromBigInt(value: std.math.big.int.Managed, allocator: std.mem.Allocator) !ValueContainer {
        const data = try allocator.alloc(u8, @sizeOf(std.math.big.int.Managed));

        @memcpy(
            data,
            @as(  *const [@sizeOf(std.math.big.int.Managed)]u8,  @ptrCast(&value)  ),
        );

        return .{
            .data = data,
            .ty = .from_index(comptime TypePool.getStatic(.@"int_literal")),
        };
    }

    pub fn fromReference(ty_index: TypeIndex, ref: Reference, mutable: bool, allocator: std.mem.Allocator) !ValueContainer {
        const data = try allocator.alloc(u8, @sizeOf(Reference));

        @memcpy(data, @as([*]const u8, @ptrCast(&ref)));

        return .{
            .data = data,
            .ty = .{ .index = ty_index, .modifier = .refFromBool(mutable) },
        };
    }


    pub fn toInt(self: ValueContainer, comptime T: type) !T {
        if (self.ty != Type.from_index(comptime TypePool.getStatic(.{ .@"int" = .fromZigIntType(T) }))) return error.MismatchedType;

        const byte_count = comptime (std.math.ceilPowerOfTwo(usize, std.math.divCeil(usize, @typeInfo(T).int.bits, 8) catch unreachable) catch unreachable);

        const result = std.mem.readInt(T, self.data[0..byte_count], .native);

        return result;
    }
    pub fn toIntDeinitFull(self: ValueContainer, comptime T: type, allocator: std.mem.Allocator) !T {
        const result = try self.toInt(T);
        self.deinitFull(allocator);

        return result;
    }

    /// `self` owns the result
    pub fn toBigInt(self: ValueContainer) !std.math.big.int.Managed {
        if (self.ty != Type.from_index(comptime TypePool.getStatic(.@"int_literal"))) {
            // std.debug.print("expected type 'int_literal', found {}\n", .{ self.ty });
            return error.MismatchedType;
        }
        var result: std.math.big.int.Managed = undefined;

        @memcpy(
            @as(  *[@sizeOf(std.math.big.int.Managed)]u8,  @ptrCast(&result)  ),
            self.data,
        );

        return result;
    }
    pub fn toBigIntDeinitFull(self: ValueContainer, allocator: std.mem.Allocator) !std.math.big.int.Managed {
        const result = (try self.toBigInt()).clone();
        self.deinitFull(allocator);

        return result;
    }

    pub fn toType(self: ValueContainer) !Type {
        if (self.ty != Type.from_index(comptime TypePool.getStatic(.@"type"))) {
            // std.debug.print("expected type 'type', found {}\n", .{ self.ty });
            return error.MismatchedType;
        }

        return .from_u32(try self.withTy(
            .from_index(comptime TypePool.getStatic(.{ .@"int" = .fromZigIntType(u32) }))
        ).toInt(u32));
    }
    pub fn toTypeDeinitFull(self: ValueContainer, allocator: std.mem.Allocator) !Type {
        const result = try self.toType();
        self.deinitFull(allocator);

        return result;
    }

    pub fn toReference(self: ValueContainer) !Reference {
        if (self.ty.modifier != .ref and self.ty.modifier != .ref_mut) {
            return error.MismatchedType;
        }

        var result: Reference = undefined;

        @memcpy(@as([*]u8, @ptrCast(&result)), self.data);

        return result;
    }
    pub fn toReferenceDeinitFull(self: ValueContainer, allocator: std.mem.Allocator) !Reference {
        const result = try self.toReference();
        self.deinitFull(allocator);

        return result;
    }


    pub fn withTy(self: ValueContainer, ty: Type) ValueContainer {
        return .{
            .data = self.data,
            .ty = ty,
        };
    }
    pub fn typeOfDeinitFull(self: ValueContainer, allocator: std.mem.Allocator) Type {
        const result = self.ty;
        self.deinitFull(allocator);

        return result;
    }


    pub fn empty(allocator: std.mem.Allocator) !ValueContainer {
        return .{ .data = try allocator.alloc(u8, 0), .ty = comptime TypePool.getStatic(.@"void") };
    }
};



pub fn inlineFile(cwd: std.Io.Dir, io: std.Io, gpa: std.mem.Allocator, file_path: []const u8) !Inliner {
    var inliner: Inliner = .{
        .cwd = cwd,
        .io = io,
        .gpa = gpa,

        .pool = .{ .pool = .empty, .layouts = .init(gpa) },

        .inst_infos = .init(gpa),
    };
    errdefer inliner.deinit();

    var it_interpretator: InlineTimeInterpreter = .{
        .inliner = &inliner,
    };
    defer it_interpretator.deinit();


    const job0 = try it_interpretator.appendJob(.{
        .parent = null,
        .specific = .{ .start = .{} },
    });
    const job1 = try it_interpretator.appendJob(.{
        .parent = job0,
        .specific = .{ .remove_ref_opt = .{} },
    });

    const job2 = try it_interpretator.appendJob(.{
        .parent = job0,
        .specific = .{ .ty_check_func_body_obj = .{} },
    });
    const job3 = try it_interpretator.appendJob(.{
        .parent = job2,
        .specific = .{ .remove_ref_opt = .{} },
    });

    const job4 = try it_interpretator.appendJob(.{
        .parent = job1,
        .specific = .{ .broadcast = .{
            .extra_parents = try gpa.dupe(*InlineTimeInterpreter.Job, &.{ job3 }),
        } },
    });

    const job5 = try it_interpretator.appendJob(.{
        .parent = job4,
        .specific = .{ .get_member = .{
            .member = try gpa.dupe(u8, "main"),
        } },
    });
    _ = try it_interpretator.appendJob(.{
        .parent = job5,
        .specific = .{ .import = .{
            .file_path = try gpa.dupe(u8, file_path),
        } },
    });

    var step_count: usize = 0;

    var result: ValueContainer = undefined;
    while (try it_interpretator.stepBool(&result)) {
        std.debug.print("{:0>3}  {s}", .{ it_interpretator.jobs.items.len, @tagName(it_interpretator.jobs.getLast().specific) });
        switch (it_interpretator.jobs.getLast().specific) {
            .get_static_value => |d| {
                std.debug.print(" : {}", .{ d.index });
            },
            .import => |d| {
                std.debug.print(" : {s}", .{ d.file_path });
            },
            .compute => |d| {
                std.debug.print(" : {}", .{ d.index });
            },
            .compute_ty => |d| {
                std.debug.print(" : {} (.remove_ref={}, .coerce_to={?})", .{ d.index, d.remove_ref, d.coerce_to });
            },
            else => {},
        }
        std.debug.print("\n", .{});

        step_count += 1;
    }
    defer result.deinitFull(gpa);

    std.debug.print("{x} : {any}\n", .{ result.data, inliner.pool.get(result.ty.index) });
    std.debug.print("step count: {}\n", .{ step_count });

    return inliner;
}
