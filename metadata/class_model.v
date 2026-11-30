// Native fd-classes model. Inferred roles/layouts retain their evidence and status.
module metadata

pub struct ClassOptions {
pub:
	use_rtti bool = true
}

pub const class_edge_store_order = u8(1)
pub const class_edge_structor_call = u8(2)
pub const class_edge_shape = u8(4)
pub const class_edge_subobject = u8(8)
pub const class_edge_destructor = u8(16)
pub const structor_installs = u8(1)
pub const structor_slot = u8(2)
pub const structor_called_by_dtor = u8(4)
pub const structor_frees = u8(8)
pub const structor_returns_this = u8(16)
pub const structor_after_alloc = u8(32)
pub const structor_symbol = u8(64)

pub enum MethodKind {
	introduced
	override_
	inherited
	pure
	destructor
	deleting_destructor
	thunk
	unknown
}

pub enum StructorKind {
	constructor
	destructor
	deleting_destructor
}

pub struct ClassTable {
pub:
	class      int
	address    u64
	offset     i64
	vtable     int
	first_slot int
	len        int
}

pub struct ClassSlot {
pub mut:
	function u64
	owner    int = -1
	kind     MethodKind
	likely   bool
	target   u64
	adjust   i64
	folded   bool
}

pub struct Structor {
pub mut:
	function u64
	class    int
	kind     StructorKind
	evidence u8
	number   u32
}

pub enum ClassRoleKind {
	slot
	structor
}

pub struct ClassRole {
pub:
	function u64
	kind     ClassRoleKind
	class    int
	table    int
	slot     int
	structor int = -1
}

pub struct TableReference {
pub:
	table    int
	function u64
}

pub struct ClassStats {
pub mut:
	classes             u64
	with_rtti           u64
	rtti_only           u64
	tables              u64
	edges_rtti          u64
	edges_likely        u64
	methods             [8]u64
	folded_slots        u64
	constructors        u64
	destructors         u64
	sizes               u64
	construction_tables u64
	duplicate_tables    u64
	walked              u64
	walk_skipped        u64
	rtti_rejected       u64
	cycles_broken       u64
}

struct ClassTableInfo {
mut:
	vtable      int
	address     u64
	offset      i64
	type_info   u64
	referenced  bool
	symbol      bool
	layout_only bool
	primary     u64
	from_code   bool
	first       int
	len         int
}

struct ClassProto implements IClone {
mut:
	type_info u64
	tables    []ClassProtoTable
}

struct ClassProtoTable {
	offset i64
	table  int
}

struct ClassTableOwner {
	class  int = -1
	offset i64
}

struct ClassEdge {
mut:
	class    int
	offset   i64
	known    bool
	virtual  bool
	public   bool
	likely   bool
	evidence u8
}

struct ClassEdges implements IClone {
mut:
	items []ClassEdge
}

struct ClassFuncs {
mut:
	alloc           map[u64]bool
	dealloc         map[u64]bool
	alloc_imports   map[int]bool
	dealloc_imports map[int]bool
	sized_dealloc   map[u64]bool
	sized_imports   map[int]bool
}

struct ClassContext {
mut:
	infos         []ClassTableInfo
	protos        []ClassProto
	table_classes []ClassTableOwner
	facts         ClassCodeFacts
	entries       []u64
	flags         []u8
	funcs         ClassFuncs
	msvc          bool
}

const class_installs = u8(1)
const class_frees = u8(2)
const class_returns_this = u8(4)
const class_calls_this = u8(8)

fn (ctx &ClassContext) primary(class int) ?int {
	if class < 0 || class >= ctx.protos.len { return none }
	for t in ctx.protos[class].tables { if t.offset == 0 { return t.table } }
	return none
}

fn (ctx &ClassContext) entry(table int, slot int) ?u64 {
	if table < 0 || table >= ctx.infos.len { return none }
	t := ctx.infos[table]
	if slot < 0 || slot >= t.len { return none }
	return ctx.entries[t.first + slot]
}

fn (ctx &ClassContext) function_flags(address u64) u8 {
	i := ctx.facts.index(address) or { return 0 }
	return ctx.flags[i]
}

fn (f &ClassFuncs) is_alloc(callee ClassCallee) bool {
	return match callee.kind {
		.function { callee.address in f.alloc }
		.import_ { callee.index in f.alloc_imports }
		else { false }
	}
}

fn (f &ClassFuncs) is_dealloc(callee ClassCallee) bool {
	return match callee.kind {
		.function { callee.address in f.dealloc }
		.import_ { callee.index in f.dealloc_imports }
		else { false }
	}
}

fn (f &ClassFuncs) is_sized(callee ClassCallee) bool {
	return match callee.kind {
		.function { callee.address in f.sized_dealloc }
		.import_ { callee.index in f.sized_imports }
		else { false }
	}
}
