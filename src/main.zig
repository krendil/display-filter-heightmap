const std = @import("std");

const babl = @import("babl");
const gegl = @import("gegl");
const gobject = @import("gobject");
const gimp = @import("gimp");
const gimpui = @import("gimpui");

var positiveColours: [19]*gegl.Color = undefined;
var negativeColours: [10]*gegl.Color = undefined; 

const DisplayHeightmap = extern struct {
    parent_instance: gimpui.ColorDisplay,

    resolution: c_uint,

    seaLevel: f64,

    private: *Private,

    const Private = struct {
        alloc: std.mem.Allocator = std.heap.c_allocator,
        buffer: ?[][3]f32 = null,

        var offset: c_int = @sizeOf(Private);
    };

    pub const Parent = gimpui.ColorDisplay;

    pub const properties = struct {

        pub const resolution = struct {
            pub const name = "resolution";
            const impl = gobject.ext.defineProperty(name, DisplayHeightmap, c_uint, .{
                .nick = "Gradient Resolution",
                .blurb = "How many samples are taken from the gradient when mapping values",
                .default = 1024,
                .minimum = 2,
                .maximum = 65536,
                .accessor = .{ .getter = &getResolution, .setter = &setResolution },
                .construct = true,
            });
        };

        pub const seaLevel = struct {
            pub const name = "seaLevel";
            const impl = gobject.ext.defineProperty(name, DisplayHeightmap, f64, .{
                .nick = "Sea Level",
                .blurb = "What lightness level is considered sea level (0.0–1.0)",
                .default = 0.369,
                .minimum = 0.0,
                .maximum = 1.0,
                .accessor = .{ .getter = &getSeaLevel, .setter = &setSeaLevel },
                .construct = true,
            });
        };

    };

    fn getResolution(self: *const DisplayHeightmap) c_uint {
        return self.resolution;
    }

    fn setResolution(self: *DisplayHeightmap, value: c_uint) void {
        if(self.resolution != value) {
            self.resolution = value;
            self.rebuildBuffer();
        }
    }

    fn getSeaLevel(self: *const DisplayHeightmap) f64 {
        return self.seaLevel;
    }

    fn setSeaLevel(self: *DisplayHeightmap, value: f64) void {
        if(self.seaLevel != value) {
            self.seaLevel = value;
            self.resampleGradient();
        }
    }

    pub fn new() *DisplayHeightmap {
        return gobject.ext.newInstance(DisplayHeightmap, .{ });
    }

    pub fn as(self: *DisplayHeightmap, comptime T: type) *T {
        return gobject.ext.as(T, self);
    }

    fn init(instance: *gobject.TypeInstance, _: *gobject.TypeClass) callconv(.c) void {
        const self: *DisplayHeightmap = @ptrCast(instance);
        self.private = std.heap.c_allocator.create(Private) catch @panic("Out of Memory");
        self.private.* = .{};
    }

    fn finalize(self: *DisplayHeightmap) callconv(.c) void {
        if(self.private.buffer) |buffer| {
            self.private.alloc.free(buffer);
        }
        self.private.alloc.destroy(self.private);
    }

    fn constructed(self: *DisplayHeightmap) callconv(.c) void {
        gobject.Object.virtual_methods.constructed.call(Class.parent, &self.parent_instance);
    }

    fn convertBuffer(
        self: *DisplayHeightmap,
        buffer: *gegl.Buffer,
        area: *gegl.Rectangle
    ) callconv(.c) void {
        if(self.private.buffer) |gradient| {
            const it: *gegl.BufferIterator = buffer.iteratorNew(
                area, 0, babl.format("R'G'B'A float"),
                gegl.AccessMode.flags_readwrite, .none, 1);

            while(it.next() != 0) {
                if(it.f_items) |items| {
                    const dataPtr: [*c][4]f32 = @ptrCast(items);
                    const dataSlice = dataPtr[0..@intCast(it.f_length)];
                    for(dataSlice) |*pixel| {
                        const i: usize = @intFromFloat(std.math.round(pixel[0] * @as(f32, @floatFromInt(self.resolution - 1))));
                        pixel[0..3].* = gradient[i];
                    }
                } else {
                    break;
                }
            }
        }
    }

    // Reallocate the buffer and build a new one at the new resolution
    fn rebuildBuffer(self: *DisplayHeightmap) void {
        if(self.resolution > 0) {
            if(self.private.buffer) |buffer| {
                self.private.alloc.free(buffer);
            }
            self.private.buffer = self.private.alloc.alloc([3]f32, self.resolution) catch @panic("Out of Memory");
            self.resampleGradient();
        }
    }
    
    // Resample the gradient at the same resolution, without reallocating the buffer
    fn resampleGradient(self: *DisplayHeightmap) void {
        if(self.private.buffer) |buffer| {
            const format = babl.format("R'G'B' float");
            var hsv0: [4]f64 = undefined;
            var hsv1: [4]f64 = undefined;
            const mixed = gegl.Color.new("#FFFFFFFF");
            defer mixed.unref();
            for(buffer, 0..) |*sample, i| {
                const p: f64 = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(self.resolution - 1));
                var mix: f64 = undefined;
                if(p < self.seaLevel) {
                    const point: f64 = (p / self.seaLevel) * @as(f64, @floatFromInt(negativeColours.len - 1));
                    const lower = std.math.floor(point);
                    const upper = std.math.ceil(point);
                    mix = point - lower;
                    negativeColours[@intFromFloat(lower)].getHsva(&hsv0[0], &hsv0[1], &hsv0[2], &hsv1[3], null);
                    negativeColours[@intFromFloat(upper)].getHsva(&hsv1[0], &hsv1[1], &hsv1[2], &hsv1[3], null);
                } else {
                    const point: f64 = ((p - self.seaLevel) / (1 - self.seaLevel)) * @as(f64, @floatFromInt(positiveColours.len - 1));
                    const lower = std.math.floor(point);
                    const upper = std.math.ceil(point);
                    mix = point - lower;
                    positiveColours[@intFromFloat(lower)].getHsva(&hsv0[0], &hsv0[1], &hsv0[2], &hsv1[3], null);
                    positiveColours[@intFromFloat(upper)].getHsva(&hsv1[0], &hsv1[1], &hsv1[2], &hsv1[3], null);
                }
                mixed.setHsva(
                    std.math.lerp(hsv0[0], hsv1[0], mix), // TODO handle hue properly
                    std.math.lerp(hsv0[1], hsv1[1], mix),
                    std.math.lerp(hsv0[2], hsv1[2], mix),
                    1, null
                );
                mixed.getPixel(format, sample);
            }
        }
    }

    pub const Class = extern struct {
        parent_class: Parent.Class,

        var parent: *Parent.Class = undefined;


        pub const Instance = DisplayHeightmap;

        pub fn as(class: *Class, comptime T: type) *T {
            return gobject.ext.as(T, class);
        }

        fn init(ptr: *gobject.TypeClass, _: ?*anyopaque) callconv(.c) void {

            // gobject.TypeClass.adjustPrivateOffset(ptr, &Private.offset);
            const class: *Class = @ptrCast(@alignCast(ptr));

            gobject.ext.registerProperties(class, &.{
                properties.resolution.impl,
                properties.seaLevel.impl,
            });

            gobject.Object.virtual_methods.constructed.implement(class, &constructed);
            gobject.Object.virtual_methods.finalize.implement(class, &finalize);

            gimpui.ColorDisplay.virtual_methods.convert_buffer.implement(class, &convertBuffer);
            // gimpui.ColorDisplay.virtual_methods.configure.implement(class, &configure);
            // gimpui.ColorDisplay.virtual_methods.changed.implement(class, &changed);


            class.parent_class.f_name = "Heightmap";
            class.parent_class.f_help_id = "gimp-colordisplay-heightmap";
            class.parent_class.f_icon_name = "gimp-display-filter";

            parent = @ptrCast(gobject.TypeClass.peekParent(ptr));

            @memcpy(&positiveColours, &[_]*gegl.Color{

		gegl.Color.new("#81a87a"),
		gegl.Color.new("#90c086"),
		gegl.Color.new("#a3ca84"),
		gegl.Color.new("#c1cd88"),
		gegl.Color.new("#d1d392"),
		gegl.Color.new("#e2e0a6"),
		gegl.Color.new("#f2ebbc"),
		gegl.Color.new("#fcf1c6"),
		gegl.Color.new("#fceeb6"),
		gegl.Color.new("#f5dea2"),
		gegl.Color.new("#e4c98f"),
		gegl.Color.new("#d3b67d"),
		gegl.Color.new("#c1955c"),
		gegl.Color.new("#b58350"),
		gegl.Color.new("#ad8e69"),
		gegl.Color.new("#baae9a"),
		gegl.Color.new("#cac3b8"),
		gegl.Color.new("#e0ded8"),
                gegl.Color.new("#F5F4F2"),

                // gegl.Color.new("#ACD0A5"),
                // gegl.Color.new("#94BF8B"),
                // gegl.Color.new("#A8C68F"),
                // gegl.Color.new("#BDCC96"),
                // gegl.Color.new("#D1D7AB"),
                // gegl.Color.new("#E1E4B5"),
                // gegl.Color.new("#EFEBC0"),
                // gegl.Color.new("#E8E1B6"),
                // gegl.Color.new("#DED6A3"),
                // gegl.Color.new("#D3CA9D"),
                // gegl.Color.new("#CAB982"),
                // gegl.Color.new("#C3A76B"),
                // gegl.Color.new("#B9985A"),
                // gegl.Color.new("#AA8753"),
                // gegl.Color.new("#AC9A7C"),
                // gegl.Color.new("#BAAE9A"),
                // gegl.Color.new("#CAC3B8"),
                // gegl.Color.new("#E0DED8"),
                // gegl.Color.new("#F5F4F2")
            });

            @memcpy(&negativeColours, &[_]*gegl.Color{
                gegl.Color.new("#133d56"),
                gegl.Color.new("#1b5070"),
                gegl.Color.new("#2b6387"),
                gegl.Color.new("#4c87af"),
                gegl.Color.new("#71abd8"),
                gegl.Color.new("#84b9e3"),
                gegl.Color.new("#96c9f0"),
                gegl.Color.new("#acdbfb"),
                gegl.Color.new("#c7ebff"),
                gegl.Color.new("#d8f2fe"),
            });

        }

    };
};


// GimpModuleInfo declares these non-const for some reason
var purpose = "False colour display filter with heightmap gradient".*;
var author = "David Osborne <david.osborne@protonmail.com>".*;
var version = "v0.1".*;
var copyright = "(c) 2025, released under the GPL".*;
var date = "May 23, 2025".*;
var display_falsecolour_info: gimp.ModuleInfo =
.{
    .f_abi_version = gimp.MODULE_ABI_VERSION,
    .f_purpose = &purpose,
    .f_author = &author,
    .f_version = &version,
    .f_copyright = &copyright,
    .f_date = &date,
};


export fn gimp_module_query (_: *gobject.TypeModule) callconv(.C) *gimp.ModuleInfo
{
    return &display_falsecolour_info;
}

export fn gimp_module_register(module: *gobject.TypeModule) callconv(.C) bool
{
    const typeInfo = gobject.TypeInfo{
        .f_class_size = @sizeOf(DisplayHeightmap.Class),
        .f_base_init = null,
        .f_base_finalize = null,
        .f_class_init = &DisplayHeightmap.Class.init,
        .f_class_finalize = null,
        .f_class_data = null,
        .f_instance_size = @sizeOf(DisplayHeightmap),
        .f_n_preallocs = 0,      // n_preallocs
        .f_instance_init = &DisplayHeightmap.init,
        .f_value_table = null    // value_table
      };

    _ = module.registerType(
        gobject.ext.typeFor(gimpui.ColorDisplay),
        "DisplayHeightmap",
        &typeInfo,
        .{}
    );


    return true;
}

