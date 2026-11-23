//! Hand-written support code: not produced by codegen.
//!
//! `src/` is generated output and can be deleted and regenerated with
//! `zig build -Dmode=codegen codegen`; everything callers need that is not
//! generated lives here.

pub const diag = @import("diag.zig");
pub const caps = @import("caps.zig");
