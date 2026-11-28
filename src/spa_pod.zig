const std = @import("std");

// SPA POD, the format every PipeWire message is written in: values out of a
// block of bytes and into one.
//
// Section names below are those of PipeWire's "SPA POD" page, as generated for
// 1.6.11. "POD Layout": a value is a size and a type, each a uint32 in native
// order, then `size` bytes, then padding to a multiple of eight.
//
// Every byte read is the peer's. A size is checked against what is left before
// anything is taken by it, and a value is read as a type only after its type
// and its size have been compared with that type's.

pub const ReadError = error{
    // The block ends before the value does.
    Truncated,
    // The bytes are there and are not the value that was asked for.
    Malformed,
};

pub const WriteError = error{NoSpace};

// "POD Types", by number.
pub const Type = enum(u32) {
    none = 1,
    boolean = 2,
    id = 3,
    int = 4,
    long = 5,
    float = 6,
    double = 7,
    string = 8,
    bytes = 9,
    rectangle = 10,
    fraction = 11,
    bitmap = 12,
    array = 13,
    structure = 14,
    object = 15,
    sequence = 16,
    pointer = 17,
    fd = 18,
    choice = 19,
    pod = 20,
    _,
};

const header_len = 8;

fn word(bytes: []const u8) u32 {
    return @bitCast(bytes[0..4].*);
}

// One value: its type and its bytes, without the padding.
pub const Value = struct {
    type: Type,
    body: []const u8,

    fn fixed(self: Value, wanted: Type, comptime T: type) ReadError!T {
        if (self.type != wanted) return error.Malformed;
        if (self.body.len != @sizeOf(T)) return error.Malformed;
        return @bitCast(self.body[0..@sizeOf(T)].*);
    }

    pub fn int(self: Value) ReadError!i32 {
        return self.fixed(.int, i32);
    }

    pub fn id(self: Value) ReadError!u32 {
        return self.fixed(.id, u32);
    }

    pub fn long(self: Value) ReadError!i64 {
        return self.fixed(.long, i64);
    }

    pub fn float(self: Value) ReadError!f32 {
        return self.fixed(.float, f32);
    }

    // "Bool (2)": an int32, where zero is false and anything else is true.
    pub fn boolean(self: Value) ReadError!bool {
        return try self.fixed(.boolean, i32) != 0;
    }

    // "String (8)": the size counts the nul that ends it, and the text need
    // not be UTF-8. What is answered is the text before the first nul, which
    // is all a C reader of the same bytes would see.
    pub fn string(self: Value) ReadError![]const u8 {
        if (self.type != .string) return error.Malformed;
        if (self.body.len == 0 or self.body[self.body.len - 1] != 0) return error.Malformed;
        return std.mem.sliceTo(self.body, 0);
    }

    // The members of a struct, to be read in order.
    pub fn fields(self: Value) ReadError!Reader {
        if (self.type != .structure) return error.Malformed;
        return .{ .bytes = self.body };
    }

    // "Object (15)": an object type, an id, then the properties.
    pub fn object(self: Value) ReadError!Object {
        if (self.type != .object) return error.Malformed;
        if (self.body.len < 8) return error.Truncated;
        return .{
            .type = word(self.body[0..4]),
            .id = word(self.body[4..8]),
            .properties = .{ .bytes = self.body[8..] },
        };
    }

    // "Array (13)": the size and the type of one child, then the children
    // with no headers of their own and no padding between them.
    pub fn array(self: Value) ReadError!Array {
        if (self.type != .array) return error.Malformed;
        if (self.body.len < 8) return error.Truncated;
        const child_size: usize = word(self.body[0..4]);
        const items = self.body[8..];
        if (child_size == 0) {
            if (items.len != 0) return error.Malformed;
        } else if (items.len % child_size != 0) return error.Malformed;
        return .{
            .child = @fromBackingInt(word(self.body[4..8])),
            .child_size = child_size,
            .items = items,
        };
    }
};

pub const Object = struct {
    type: u32,
    id: u32,
    properties: Properties,
};

pub const Property = struct {
    key: u32,
    flags: u32,
    value: Value,
};

pub const Properties = struct {
    bytes: []const u8,
    at: usize = 0,

    // The next property, or null after the last. Each is a key and flags,
    // then one value.
    pub fn next(self: *Properties) ReadError!?Property {
        const left = self.bytes[self.at..];
        if (left.len == 0) return null;
        if (left.len < 8) return error.Truncated;
        var value: Reader = .{ .bytes = left[8..] };
        const read = try value.next();
        self.at += 8 + value.at;
        return .{ .key = word(left[0..4]), .flags = word(left[4..8]), .value = read };
    }
};

pub const Array = struct {
    child: Type,
    child_size: usize,
    items: []const u8,

    pub fn len(self: Array) usize {
        return if (self.child_size == 0) 0 else self.items.len / self.child_size;
    }

    // The child at `index`, which the caller has below `len`, as a float.
    pub fn float(self: Array, index: usize) ReadError!f32 {
        if (self.child != .float or self.child_size != @sizeOf(f32)) return error.Malformed;
        return @bitCast(self.items[index * 4 ..][0..4].*);
    }
};

// Values in a row, as a message's payload and a struct's members are.
pub const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    pub fn done(self: *const Reader) bool {
        return self.at == self.bytes.len;
    }

    pub fn next(self: *Reader) ReadError!Value {
        const left = self.bytes[self.at..];
        if (left.len < header_len) return error.Truncated;
        // The size is the peer's, so it is compared with what is left and
        // only then added to.
        const size: usize = word(left[0..4]);
        if (size > left.len - header_len) return error.Truncated;
        const padded = std.mem.alignForward(usize, size, 8);
        if (padded > left.len - header_len) return error.Truncated;
        self.at += header_len + padded;
        return .{ .type = @fromBackingInt(word(left[4..8])), .body = left[header_len..][0..size] };
    }
};

// Values into a block of bytes.
pub const Writer = struct {
    buffer: []u8,
    len: usize = 0,

    pub fn written(self: *const Writer) []const u8 {
        return self.buffer[0..self.len];
    }

    fn put(self: *Writer, bytes: []const u8) WriteError!void {
        if (bytes.len > self.buffer.len - self.len) return error.NoSpace;
        @memcpy(self.buffer[self.len..][0..bytes.len], bytes);
        self.len += bytes.len;
    }

    fn putWord(self: *Writer, value: u32) WriteError!void {
        const bytes: [4]u8 = @bitCast(value);
        return self.put(&bytes);
    }

    fn pad(self: *Writer) WriteError!void {
        const aligned = std.mem.alignForward(usize, self.len, 8);
        if (aligned > self.buffer.len) return error.NoSpace;
        @memset(self.buffer[self.len..aligned], 0);
        self.len = aligned;
    }

    fn whole(self: *Writer, kind: Type, body: []const u8) WriteError!void {
        try self.putWord(std.math.cast(u32, body.len) orelse return error.NoSpace);
        try self.putWord(@backingInt(kind));
        try self.put(body);
        return self.pad();
    }

    pub fn none(self: *Writer) WriteError!void {
        return self.whole(.none, "");
    }

    pub fn int(self: *Writer, value: i32) WriteError!void {
        const bytes: [4]u8 = @bitCast(value);
        return self.whole(.int, &bytes);
    }

    pub fn long(self: *Writer, value: i64) WriteError!void {
        const bytes: [8]u8 = @bitCast(value);
        return self.whole(.long, &bytes);
    }

    pub fn id(self: *Writer, value: u32) WriteError!void {
        const bytes: [4]u8 = @bitCast(value);
        return self.whole(.id, &bytes);
    }

    pub fn boolean(self: *Writer, value: bool) WriteError!void {
        const bytes: [4]u8 = @bitCast(@as(i32, @intFromBool(value)));
        return self.whole(.boolean, &bytes);
    }

    pub fn string(self: *Writer, value: []const u8) WriteError!void {
        try self.putWord(std.math.cast(u32, value.len + 1) orelse return error.NoSpace);
        try self.putWord(@backingInt(Type.string));
        try self.put(value);
        try self.put(&.{0});
        return self.pad();
    }

    // An array of `T`, each child `@sizeOf(T)` bytes of the type `child`.
    pub fn array(self: *Writer, child: Type, comptime T: type, values: []const T) WriteError!void {
        const size = 8 + values.len * @sizeOf(T);
        try self.putWord(std.math.cast(u32, size) orelse return error.NoSpace);
        try self.putWord(@backingInt(Type.array));
        try self.putWord(@sizeOf(T));
        try self.putWord(@backingInt(child));
        try self.put(std.mem.sliceAsBytes(values));
        return self.pad();
    }

    // Opens a struct, whose members are written next and which `end` closes.
    pub fn beginStruct(self: *Writer) WriteError!usize {
        const open = self.len;
        try self.putWord(0);
        try self.putWord(@backingInt(Type.structure));
        return open;
    }

    // Opens an object. Each property is `property` and then one value.
    pub fn beginObject(self: *Writer, object_type: u32, object_id: u32) WriteError!usize {
        const open = self.len;
        try self.putWord(0);
        try self.putWord(@backingInt(Type.object));
        try self.putWord(object_type);
        try self.putWord(object_id);
        return open;
    }

    pub fn property(self: *Writer, key: u32) WriteError!void {
        try self.putWord(key);
        return self.putWord(0);
    }

    // Closes what `open` began. Every value inside ended on a multiple of
    // eight, so the container needs no padding of its own.
    pub fn end(self: *Writer, open: usize) WriteError!void {
        const size = std.math.cast(u32, self.len - open - header_len) orelse return error.NoSpace;
        self.buffer[open..][0..4].* = @bitCast(size);
    }
};
