pub mod commands;
pub mod emacs_abi;
pub mod ffi;
pub mod latex;
pub mod layout;
pub mod minder_io;
pub mod model;
pub mod org_io;
pub mod render;

use crate::commands::apply_command;
use crate::emacs_abi::{EmacsEnv, EmacsRuntime, EmacsValue, Env};
use crate::latex::LatexCache;
use crate::layout::{center_on_node, hit_test, zoom_fit, AssetCache};
use crate::minder_io::{load_minder_file, save_minder_file};
use crate::model::{EditCommand, MapDocument, SourceFormat};
use crate::org_io::{load_org_file, save_org_file};
use crate::render::{
    drag_begin, drag_begin_tiled, drag_end, drag_step, drag_step_tiles, pan_fast, pan_offset,
    render_full_map_png, render_pan_surface, render_viewport_png_cached_dpr, zoom_fast,
    RenderBuffers,
};
use std::os::raw::c_int;
use std::path::Path;
use std::sync::{Arc, OnceLock};

#[no_mangle]
pub static plugin_is_GPL_compatible: c_int = 1;

static GLOBAL_LATEX: OnceLock<Arc<LatexCache>> = OnceLock::new();

fn shared_latex() -> Arc<LatexCache> {
    Arc::clone(GLOBAL_LATEX.get_or_init(|| Arc::new(LatexCache::new())))
}

pub struct MinderSession {
    pub doc: MapDocument,
    pub assets: AssetCache,
    pub latex: Arc<LatexCache>,
    pub last_latex_gen: u64,
    pub bufs: RenderBuffers,
}

impl MinderSession {
    pub fn from_doc(mut doc: MapDocument) -> Self {
        let latex = shared_latex();
        let gen = latex.generation();
        let mut assets = AssetCache::new();
        crate::render::prepare_document_for_render(&mut doc, &mut assets, &latex);
        Self {
            doc,
            assets,
            latex,
            last_latex_gen: gen,
            bufs: RenderBuffers::default(),
        }
    }
}

fn load_document_by_ext(path: &str) -> Result<MapDocument, String> {
    let lower = path.to_ascii_lowercase();
    if lower.ends_with(".org") {
        let mut doc = load_org_file(path)?;
        doc.viewport_w = 1280;
        doc.viewport_h = 840;
        Ok(doc)
    } else {
        let mut doc = load_minder_file(path)?;
        doc.viewport_w = 1280;
        doc.viewport_h = 840;
        Ok(doc)
    }
}

fn save_document_by_ext(doc: &mut MapDocument, path: &str) -> Result<(), String> {
    let lower = path.to_ascii_lowercase();
    if lower.ends_with(".org") {
        save_org_file(doc, path)?;
        doc.source_format = SourceFormat::Org;
    } else {
        save_minder_file(doc, path)?;
        if !doc.images.is_empty() {
            doc.source_format = SourceFormat::MinderTarGz;
        }
    }
    doc.file_path = Some(path.to_string());
    doc.dirty = false;
    Ok(())
}

unsafe extern "C" fn subr_new(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    let mut doc = MapDocument::new_empty();
    if nargs >= 1 {
        let arg0 = *args;
        if env.is_not_nil(arg0) {
            if let Ok(title) = env.extract_string(arg0) {
                if let Some(root) = doc.root_ids.first().copied().and_then(|id| doc.nodes.get_mut(&id)) {
                    root.text = title;
                }
            }
        }
    }
    let mut sess = MinderSession::from_doc(doc);
    center_on_node(&mut sess.doc, 0);
    env.make_user_ptr(sess)
}

unsafe extern "C" fn subr_open_file(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 1 {
        return env.signal_error("emacs-minder-core-open-file requires PATH");
    }
    let path = match env.extract_string(*args) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let doc = if Path::new(&path).exists() {
        match load_document_by_ext(&path) {
            Ok(d) => d,
            Err(e) => return env.signal_error(&e),
        }
    } else {
        let mut d = MapDocument::new_empty();
        d.file_path = Some(path.clone());
        d.source_format = if path.to_ascii_lowercase().ends_with(".org") {
            SourceFormat::Org
        } else {
            SourceFormat::MinderTarGz
        };
        d
    };
    let mut sess = MinderSession::from_doc(doc);
    zoom_fit(&mut sess.doc);
    env.make_user_ptr(sess)
}

unsafe extern "C" fn subr_save_file(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 2 {
        return env.signal_error("emacs-minder-core-save-file requires HANDLE and PATH");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let path = match env.extract_string(slice[1]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    match save_document_by_ext(&mut sess.doc, &path) {
        Ok(()) => env.t(),
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_render_png(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 3 {
        return env.signal_error("emacs-minder-core-render-png requires HANDLE WIDTH HEIGHT [DPR]");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let w = env.extract_integer(slice[1]).unwrap_or(1200) as i32;
    let h = env.extract_integer(slice[2]).unwrap_or(800) as i32;
    let dpr = if nargs >= 4 && env.is_not_nil(slice[3]) {
        env.extract_float_or_int(slice[3]).unwrap_or(1.0)
    } else {
        1.0
    };

    match render_viewport_png_cached_dpr(
        &mut sess.doc,
        &mut sess.assets,
        &sess.latex,
        &mut sess.bufs,
        w,
        h,
        dpr,
    ) {
        Ok((png, _actual_dpr)) => env.make_unibyte_string(png),
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_export_png(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 2 {
        return env.signal_error("emacs-minder-core-export-png requires HANDLE OUT_PATH");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let out_path = match env.extract_string(slice[1]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let max_dim = if nargs >= 3 && env.is_not_nil(slice[2]) {
        env.extract_integer(slice[2]).unwrap_or(2400) as i32
    } else {
        2400
    };
    let prev_gen = sess.latex.generation();
    crate::render::prepare_document_for_render(&mut sess.doc, &mut sess.assets, &sess.latex);
    sess.latex.wait_idle();
    let new_gen = sess.latex.generation();
    if new_gen != prev_gen {
        sess.last_latex_gen = new_gen;
        sess.doc.layout_dirty = true;
    }
    match render_full_map_png(&mut sess.doc, &mut sess.assets, &sess.latex, max_dim) {
        Ok(png) => match std::fs::write(&out_path, &png) {
            Ok(()) => env.t(),
            Err(e) => env.signal_error(&format!("Failed writing {out_path}: {e}")),
        },
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_set_viewport(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 3 {
        return env.signal_error("emacs-minder-core-set-viewport requires HANDLE WIDTH HEIGHT");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let w = env.extract_integer(slice[1]).unwrap_or(1200).clamp(64, 4096) as i32;
    let h = env.extract_integer(slice[2]).unwrap_or(800).clamp(64, 4096) as i32;
    sess.doc.viewport_w = w;
    sess.doc.viewport_h = h;
    let json = serde_json::to_string(&sess.doc.to_state_json()).unwrap_or_else(|_| "{}".into());
    env.make_string(&json)
}

unsafe extern "C" fn subr_command(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 2 {
        return env.signal_error("emacs-minder-core-command requires HANDLE JSON-CMD");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let cmd_str = match env.extract_string(slice[1]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let cmd: EditCommand = match serde_json::from_str(&cmd_str) {
        Ok(c) => c,
        Err(e) => return env.signal_error(&format!("Invalid minder command JSON: {e}")),
    };
    if let Err(e) = apply_command(&mut sess.doc, cmd) {
        return env.signal_error(&e);
    }
    if sess.doc.layout_dirty || sess.doc.dirty_measure_node.is_some() {
        crate::render::prepare_document_for_render(&mut sess.doc, &mut sess.assets, &sess.latex);
    }
    let json = serde_json::to_string(&sess.doc.to_state_json()).unwrap_or_else(|_| "{}".into());
    env.make_string(&json)
}

unsafe extern "C" fn subr_hit_test(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 3 {
        return env.signal_error("emacs-minder-core-hit-test requires HANDLE X Y");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let x = env.extract_float_or_int(slice[1]).unwrap_or(0.0);
    let y = env.extract_float_or_int(slice[2]).unwrap_or(0.0);
    let hit = hit_test(&sess.doc, x, y);
    let json = serde_json::to_string(&hit).unwrap_or_else(|_| r#"{"kind":"none"}"#.into());
    env.make_string(&json)
}

unsafe extern "C" fn subr_state_json(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 1 {
        return env.signal_error("emacs-minder-core-state-json requires HANDLE");
    }
    let sess = match env.get_user_ptr::<MinderSession>(*args) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let json = serde_json::to_string(&sess.doc.to_state_json()).unwrap_or_else(|_| "{}".into());
    env.make_string(&json)
}

unsafe extern "C" fn subr_poll_updates(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 1 {
        return env.nil();
    }
    let sess = match env.get_user_ptr::<MinderSession>(*args) {
        Ok(s) => s,
        Err(_) => return env.nil(),
    };
    let cur_gen = sess.latex.generation();
    if cur_gen != sess.last_latex_gen {
        sess.last_latex_gen = cur_gen;
        sess.doc.layout_dirty = true;
        sess.doc.needs_measure = true;
        sess.doc.scene_version = sess.doc.scene_version.wrapping_add(1);
        env.t()
    } else {
        env.nil()
    }
}

unsafe extern "C" fn subr_wait_latex(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 1 {
        return env.nil();
    }
    let sess = match env.get_user_ptr::<MinderSession>(*args) {
        Ok(s) => s,
        Err(_) => return env.nil(),
    };
    sess.latex.wait_idle();
    let cur_gen = sess.latex.generation();
    if cur_gen != sess.last_latex_gen {
        sess.last_latex_gen = cur_gen;
        sess.doc.layout_dirty = true;
        sess.doc.needs_measure = true;
        sess.doc.scene_version = sess.doc.scene_version.wrapping_add(1);
        env.t()
    } else {
        env.nil()
    }
}

unsafe extern "C" fn subr_drag_begin(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 8 {
        return env.signal_error(
            "emacs-minder-core-drag-begin requires HANDLE KIND NODE-ID MOVE-SUBTREE W H RW RH",
        );
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let kind = match env.extract_string(slice[1]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let node_id = if env.is_not_nil(slice[2]) {
        Some(env.extract_integer(slice[2]).unwrap_or(0) as i32)
    } else {
        None
    };
    let move_subtree = env.is_not_nil(slice[3]);
    let w = env.extract_integer(slice[4]).unwrap_or(1200) as i32;
    let h = env.extract_integer(slice[5]).unwrap_or(800) as i32;
    let rw = env.extract_integer(slice[6]).unwrap_or(w as i64) as i32;
    let rh = env.extract_integer(slice[7]).unwrap_or(h as i64) as i32;

    match drag_begin(
        &mut sess.doc,
        &mut sess.assets,
        &sess.latex,
        &mut sess.bufs,
        &kind,
        node_id,
        move_subtree,
        w,
        h,
        rw,
        rh,
    ) {
        Ok(()) => env.t(),
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_drag_step(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 8 {
        return env.signal_error(
            "emacs-minder-core-drag-step requires HANDLE DX DY WIDTH W H RW RH",
        );
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let dx = env.extract_float_or_int(slice[1]).unwrap_or(0.0);
    let dy = env.extract_float_or_int(slice[2]).unwrap_or(0.0);
    let width = env.extract_float_or_int(slice[3]).unwrap_or(180.0);
    let w = env.extract_integer(slice[4]).unwrap_or(1200) as i32;
    let h = env.extract_integer(slice[5]).unwrap_or(800) as i32;
    let rw = env.extract_integer(slice[6]).unwrap_or(w as i64) as i32;
    let rh = env.extract_integer(slice[7]).unwrap_or(h as i64) as i32;

    match drag_step(
        &mut sess.doc,
        &mut sess.assets,
        &sess.latex,
        &mut sess.bufs,
        dx,
        dy,
        width,
        w,
        h,
        rw,
        rh,
    ) {
        Ok(png) => env.make_unibyte_string(png),
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_drag_end(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 1 {
        return env.signal_error("emacs-minder-core-drag-end requires HANDLE");
    }
    let sess = match env.get_user_ptr::<MinderSession>(*args) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    drag_end(&mut sess.doc, &mut sess.assets, &sess.latex, &mut sess.bufs);
    let json = serde_json::to_string(&sess.doc.to_state_json()).unwrap_or_else(|_| "{}".into());
    env.make_string(&json)
}

unsafe extern "C" fn subr_pan_fast(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 7 {
        return env.signal_error("emacs-minder-core-pan-fast requires HANDLE DX DY W H RW RH");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let dx = env.extract_float_or_int(slice[1]).unwrap_or(0.0);
    let dy = env.extract_float_or_int(slice[2]).unwrap_or(0.0);
    let w = env.extract_integer(slice[3]).unwrap_or(1200) as i32;
    let h = env.extract_integer(slice[4]).unwrap_or(800) as i32;
    let rw = env.extract_integer(slice[5]).unwrap_or(w as i64) as i32;
    let rh = env.extract_integer(slice[6]).unwrap_or(h as i64) as i32;

    match pan_fast(
        &mut sess.doc,
        &mut sess.assets,
        &sess.latex,
        &mut sess.bufs,
        dx,
        dy,
        w,
        h,
        rw,
        rh,
    ) {
        Ok(png) => env.make_unibyte_string(png),
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_zoom_fast(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 8 {
        return env.signal_error(
            "emacs-minder-core-zoom-fast requires HANDLE FACTOR ANCHOR-X ANCHOR-Y W H RW RH",
        );
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let factor = env.extract_float_or_int(slice[1]).unwrap_or(1.0);
    let anchor_x = if env.is_not_nil(slice[2]) {
        env.extract_float_or_int(slice[2]).ok()
    } else {
        None
    };
    let anchor_y = if env.is_not_nil(slice[3]) {
        env.extract_float_or_int(slice[3]).ok()
    } else {
        None
    };
    let w = env.extract_integer(slice[4]).unwrap_or(1200) as i32;
    let h = env.extract_integer(slice[5]).unwrap_or(800) as i32;
    let rw = env.extract_integer(slice[6]).unwrap_or(w as i64) as i32;
    let rh = env.extract_integer(slice[7]).unwrap_or(h as i64) as i32;

    match zoom_fast(
        &mut sess.doc,
        &mut sess.assets,
        &sess.latex,
        &mut sess.bufs,
        factor,
        anchor_x,
        anchor_y,
        w,
        h,
        rw,
        rh,
    ) {
        Ok(png) => env.make_unibyte_string(png),
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_render_pan_surface(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 4 {
        return env.signal_error("emacs-minder-core-render-pan-surface requires HANDLE W H DPR");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let w = env.extract_integer(slice[1]).unwrap_or(1200) as i32;
    let h = env.extract_integer(slice[2]).unwrap_or(800) as i32;
    let dpr = env.extract_float_or_int(slice[3]).unwrap_or(1.0);

    match render_pan_surface(
        &mut sess.doc,
        &mut sess.assets,
        &sess.latex,
        &mut sess.bufs,
        w,
        h,
        dpr,
    ) {
        Ok((png, info)) => {
            let mut items = [
                env.make_unibyte_string(png),
                env.make_integer(info.logical_w as i64),
                env.make_integer(info.logical_h as i64),
                env.make_float(info.cache_origin_x),
                env.make_float(info.cache_origin_y),
                env.make_float(info.scale),
                env.make_integer(info.scene_version as i64),
                env.make_float(info.actual_dpr),
            ];
            env.make_vector(&mut items)
        }
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_pan_offset(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 3 {
        return env.signal_error("emacs-minder-core-pan-offset requires HANDLE DX DY");
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let dx = env.extract_float_or_int(slice[1]).unwrap_or(0.0);
    let dy = env.extract_float_or_int(slice[2]).unwrap_or(0.0);
    match pan_offset(&mut sess.doc, &mut sess.bufs, dx, dy) {
        Some((ox, oy)) => {
            let mut items = [env.make_integer(ox as i64), env.make_integer(oy as i64)];
            env.make_vector(&mut items)
        }
        None => env.nil(),
    }
}

unsafe extern "C" fn subr_drag_begin_tiled(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 8 {
        return env.signal_error(
            "emacs-minder-core-drag-begin-tiled requires HANDLE KIND NODE-ID MOVE-SUBTREE W H DPR TILE-SIZE",
        );
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let kind = match env.extract_string(slice[1]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let node_id = if env.is_not_nil(slice[2]) {
        Some(env.extract_integer(slice[2]).unwrap_or(0) as i32)
    } else {
        None
    };
    let move_subtree = env.is_not_nil(slice[3]);
    let w = env.extract_integer(slice[4]).unwrap_or(1200) as i32;
    let h = env.extract_integer(slice[5]).unwrap_or(800) as i32;
    let dpr = env.extract_float_or_int(slice[6]).unwrap_or(1.0);
    let tile_size = env.extract_integer(slice[7]).unwrap_or(256) as i32;

    match drag_begin_tiled(
        &mut sess.doc,
        &mut sess.assets,
        &sess.latex,
        &mut sess.bufs,
        &kind,
        node_id,
        move_subtree,
        w,
        h,
        dpr,
        tile_size,
    ) {
        Ok(()) => env.t(),
        Err(e) => env.signal_error(&e),
    }
}

unsafe extern "C" fn subr_drag_step_tiles(
    raw_env: *mut EmacsEnv,
    nargs: isize,
    args: *mut EmacsValue,
    _data: *mut std::ffi::c_void,
) -> EmacsValue {
    let env = Env::from_raw(raw_env);
    if nargs < 8 {
        return env.signal_error(
            "emacs-minder-core-drag-step-tiles requires HANDLE DX DY WIDTH W H DPR TILE-SIZE",
        );
    }
    let slice = std::slice::from_raw_parts(args, nargs as usize);
    let sess = match env.get_user_ptr::<MinderSession>(slice[0]) {
        Ok(s) => s,
        Err(e) => return env.signal_error(&e),
    };
    let dx = env.extract_float_or_int(slice[1]).unwrap_or(0.0);
    let dy = env.extract_float_or_int(slice[2]).unwrap_or(0.0);
    let width = env.extract_float_or_int(slice[3]).unwrap_or(180.0);
    let w = env.extract_integer(slice[4]).unwrap_or(1200) as i32;
    let h = env.extract_integer(slice[5]).unwrap_or(800) as i32;
    let dpr = env.extract_float_or_int(slice[6]).unwrap_or(1.0);
    let tile_size = env.extract_integer(slice[7]).unwrap_or(256) as i32;

    match drag_step_tiles(
        &mut sess.doc,
        &mut sess.assets,
        &sess.latex,
        &mut sess.bufs,
        dx,
        dy,
        width,
        w,
        h,
        dpr,
        tile_size,
    ) {
        Ok(tiles) => {
            let mut vec_items = Vec::with_capacity(tiles.len());
            for (c, r, bytes) in tiles {
                let mut pair = [
                    env.make_integer(c as i64),
                    env.make_integer(r as i64),
                    env.make_unibyte_string(&bytes),
                ];
                vec_items.push(env.make_vector(&mut pair));
            }
            env.make_vector(&mut vec_items)
        }
        Err(e) => env.signal_error(&e),
    }
}

#[no_mangle]
pub unsafe extern "C" fn emacs_module_init(runtime: *mut EmacsRuntime) -> c_int {
    let raw_env = ((*runtime).get_environment)(runtime);
    let env = Env::from_raw(raw_env);

    env.defun(
        "emacs-minder-core-new",
        0,
        1,
        subr_new,
        "Create a new in-memory Minder document handle.",
    );
    env.defun(
        "emacs-minder-core-open-file",
        1,
        1,
        subr_open_file,
        "Open a .minder or .org file into a Minder document handle.",
    );
    env.defun(
        "emacs-minder-core-save-file",
        2,
        2,
        subr_save_file,
        "Save Minder HANDLE to PATH (.minder or .org based on extension).",
    );
    env.defun(
        "emacs-minder-core-render-png",
        3,
        4,
        subr_render_png,
        "Render Minder HANDLE viewport WIDTH x HEIGHT [DPR] into raw PNG bytes.",
    );
    env.defun(
        "emacs-minder-core-export-png",
        2,
        3,
        subr_export_png,
        "Export full Minder HANDLE diagram to OUT-PATH PNG file.",
    );
    env.defun(
        "emacs-minder-core-set-viewport",
        3,
        3,
        subr_set_viewport,
        "Update Minder HANDLE viewport dimensions WIDTH x HEIGHT.",
    );
    env.defun(
        "emacs-minder-core-command",
        2,
        2,
        subr_command,
        "Execute a JSON EditCommand on Minder HANDLE and return state JSON.",
    );
    env.defun(
        "emacs-minder-core-hit-test",
        3,
        3,
        subr_hit_test,
        "Hit-test pixel coordinates (X, Y) on Minder HANDLE.",
    );
    env.defun(
        "emacs-minder-core-state-json",
        1,
        1,
        subr_state_json,
        "Return full JSON state for Minder HANDLE.",
    );
    env.defun(
        "emacs-minder-core-poll-updates",
        1,
        1,
        subr_poll_updates,
        "Return non-nil if async LaTeX compiles resolved since last render.",
    );
    env.defun(
        "emacs-minder-core-wait-latex",
        1,
        1,
        subr_wait_latex,
        "Wait for queued LaTeX compiles on HANDLE to finish and return non-nil if updated.",
    );
    env.defun(
        "emacs-minder-core-drag-begin",
        8,
        8,
        subr_drag_begin,
        "Begin cached interactive drag session on HANDLE.",
    );
    env.defun(
        "emacs-minder-core-drag-step",
        8,
        8,
        subr_drag_step,
        "Advance cached drag session on HANDLE and return fast PNG bytes.",
    );
    env.defun(
        "emacs-minder-core-drag-end",
        1,
        1,
        subr_drag_end,
        "Finalize cached drag session on HANDLE and return state JSON.",
    );
    env.defun(
        "emacs-minder-core-pan-fast",
        7,
        7,
        subr_pan_fast,
        "Pan HANDLE using overscanned PanCache and return fast PNG bytes.",
    );
    env.defun(
        "emacs-minder-core-zoom-fast",
        8,
        8,
        subr_zoom_fast,
        "Cursor-anchored zoom on HANDLE and return fast PNG bytes.",
    );
    env.defun(
        "emacs-minder-core-render-pan-surface",
        4,
        4,
        subr_render_pan_surface,
        "Render overscanned crisp pan surface on HANDLE and return metadata + PNG bytes.",
    );
    env.defun(
        "emacs-minder-core-pan-offset",
        3,
        3,
        subr_pan_offset,
        "Pan HANDLE by (DX, DY) and return cached slice [OFF-X OFF-Y] or nil.",
    );
    env.defun(
        "emacs-minder-core-drag-begin-tiled",
        8,
        8,
        subr_drag_begin_tiled,
        "Begin crisp tiled interactive drag session on HANDLE.",
    );
    env.defun(
        "emacs-minder-core-drag-step-tiles",
        8,
        8,
        subr_drag_step_tiles,
        "Advance tiled drag session on HANDLE and return vector of [COL ROW PNG] dirty tiles.",
    );

    let sym = env.intern("emacs-minder-core");
    let mut args = [sym];
    let _ = env.funcall("provide", &mut args);
    0
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::latex::{
        compile_latex_sync, normalize_expression, parse_tex_metrics, split_latex_spans, SpanPart,
    };
    use crate::minder_io::load_minder_bytes;
    use crate::model::*;
    use crate::org_io::{load_org_str, serialize_org};
    use crate::render::render_viewport_png;

    #[test]
    fn test_latex_span_parser_and_normalization() {
        let spans = split_latex_spans("Energy $E=mc^2$ and cost $5 vs \\(\\vec{A}=B\\)");
        assert_eq!(spans.len(), 4);
        assert!(matches!(&spans[1], SpanPart::Formula { normalized, display: false, .. } if normalized == "E=mc^2"));
        assert!(matches!(&spans[3], SpanPart::Formula { normalized, display: false, .. } if normalized == "\\vec{A}=B"));
        assert!(matches!(&spans[2], SpanPart::Text(t) if t.contains("$5")));

        let norm = normalize_expression("\\begin{align*}a&=b\\end{align*}");
        assert_eq!(norm, "\\begin{aligned}a&=b\\end{aligned}");

        let m = parse_tex_metrics("MINDER-METRICS:655360,458752,131072").unwrap();
        assert!(m.width_px > 10.0 && m.ascent_px > 5.0 && m.descent_px > 1.0);
    }

    #[test]
    fn test_render_transparent_argb32_png_and_layouts() {
        let mut sess = MinderSession::from_doc(MapDocument::new_empty());
        for i in 0..4 {
            apply_command(
                &mut sess.doc,
                EditCommand::AddChild {
                    parent_id: Some(0),
                    text: Some(format!("Branch {i}")),
                },
            )
            .unwrap();
        }
        for layout_name in [
            "Horizontal",
            "To right",
            "To left",
            "Vertical",
            "Upwards",
            "Downwards",
            "Manual",
        ] {
            apply_command(
                &mut sess.doc,
                EditCommand::SetLayout {
                    id: Some(0),
                    layout: layout_name.into(),
                },
            )
            .unwrap();
            let png = render_viewport_png(&mut sess.doc, &mut sess.assets, &sess.latex, 640, 420)
                .expect("PNG render");
            assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
            assert!(png.len() > 200);
            let decoded = crate::ffi::CairoSurface::from_pixbuf_bytes(&png).expect("fast PNG decode");
            assert_eq!(decoded.width, 640);
            assert_eq!(decoded.height, 420);
        }

        // Hit-test root center at zoom reset
        apply_command(&mut sess.doc, EditCommand::ZoomReset).unwrap();
        let root = &sess.doc.nodes[&0];
        let sx = (root.posx + root.width / 2.0 - sess.doc.origin_x) * sess.doc.scale;
        let sy = (root.posy + root.height / 2.0 - sess.doc.origin_y) * sess.doc.scale;
        let hit = hit_test(&sess.doc, sx, sy);
        assert_eq!(hit.kind, "node");
        assert_eq!(hit.node_id, Some(0));
    }

    #[test]
    fn test_resize_and_free_move_node() {
        let mut sess = MinderSession::from_doc(MapDocument::new_empty());
        let long_text = "This is a deliberately long optical propagation sentence that wraps into multiple lines at narrow box width.";
        apply_command(
            &mut sess.doc,
            EditCommand::AddChild {
                parent_id: Some(0),
                text: Some(long_text.into()),
            },
        )
        .unwrap();
        let cid = sess.doc.selected_node.unwrap();
        apply_command(
            &mut sess.doc,
            EditCommand::ResizeNode {
                id: Some(cid),
                width: 180.0,
                record_undo: true,
            },
        )
        .unwrap();
        crate::render::prepare_document_for_render(&mut sess.doc, &mut sess.assets, &sess.latex);
        let narrow_w = sess.doc.nodes[&cid].width;
        let narrow_h = sess.doc.nodes[&cid].height;

        // Grab resizer hit test on selected node outer edge
        apply_command(&mut sess.doc, EditCommand::ZoomReset).unwrap();
        let rx_screen = (sess.doc.nodes[&cid].resizer_bbox.x + 8.0 - sess.doc.origin_x) * sess.doc.scale;
        let ry_screen = (sess.doc.nodes[&cid].resizer_bbox.y + 11.0 - sess.doc.origin_y) * sess.doc.scale;
        let r_hit = hit_test(&sess.doc, rx_screen, ry_screen);
        assert_eq!(r_hit.kind, "resizer");
        assert_eq!(r_hit.node_id, Some(cid));

        // Widen node to 560px -> width grows, height shrinks as sentence unwraps
        apply_command(
            &mut sess.doc,
            EditCommand::ResizeNode {
                id: Some(cid),
                width: 560.0,
                record_undo: false,
            },
        )
        .unwrap();
        crate::render::prepare_document_for_render(&mut sess.doc, &mut sess.assets, &sess.latex);
        let wide_w = sess.doc.nodes[&cid].width;
        let wide_h = sess.doc.nodes[&cid].height;
        assert!(wide_w > 500.0 && wide_w > narrow_w);
        assert!(wide_h < narrow_h);

        // Single undo restores initial AddChild/pre-resize size
        assert!(sess.doc.undo());
        crate::render::prepare_document_for_render(&mut sess.doc, &mut sess.assets, &sess.latex);
        assert!(sess.doc.nodes[&cid].custom_width.is_none());

        // Free-move child across parent to flip side to Left & anchor right edge on left-side resize
        let orig_x = sess.doc.nodes[&cid].posx;
        let orig_y = sess.doc.nodes[&cid].posy;
        apply_command(
            &mut sess.doc,
            EditCommand::MoveNode {
                id: Some(cid),
                dx: -600.0,
                dy: 85.0,
                move_subtree: true,
                record_undo: true,
            },
        )
        .unwrap();
        assert_eq!(sess.doc.nodes[&0].layout, LayoutKind::Manual);
        assert_eq!(sess.doc.nodes[&cid].side, NodeSide::Left);
        assert!(sess.doc.nodes[&cid].resizer_on_left());
        assert!((sess.doc.nodes[&cid].posx - (orig_x - 600.0)).abs() < 1e-6);
        assert!((sess.doc.nodes[&cid].posy - (orig_y + 85.0)).abs() < 1e-6);

        let right_edge = sess.doc.nodes[&cid].posx + sess.doc.nodes[&cid].width;
        apply_command(
            &mut sess.doc,
            EditCommand::ResizeNode {
                id: Some(cid),
                width: 420.0,
                record_undo: false,
            },
        )
        .unwrap();
        crate::render::prepare_document_for_render(&mut sess.doc, &mut sess.assets, &sess.latex);
        let new_right = sess.doc.nodes[&cid].posx + sess.doc.nodes[&cid].width;
        assert!((new_right - right_edge).abs() < 1e-6);
    }

    #[test]
    fn test_org_roundtrip_and_tables() {
        let sample = "#+TITLE: Test Optics\n#+AUTHOR: User\n\n* Section One :tag1:tag2:\n  - Formula :: \\(n_1 \\sin\\theta_1 = n_2 \\sin\\theta_2\\)\n  - Subitem\n** Child Heading\n| ColA | ColB |\n|------+------|\n| 1    | 2    |\n\n* TODO Second Section\nBody note text.\n";
        let doc = load_org_str(sample, None).unwrap();
        let orig_len = doc.nodes.len();
        assert_eq!(doc.source_format, SourceFormat::Org);
        assert!(orig_len >= 5);
        assert!(doc.nodes.values().any(|n| n.table.is_some()));
        assert!(doc.nodes.values().any(|n| n.tags.contains(&"tag1".to_string())));

        let mut sess = MinderSession::from_doc(doc);
        let png =
            render_viewport_png(&mut sess.doc, &mut sess.assets, &sess.latex, 800, 600).unwrap();
        assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));

        let out_org = serialize_org(&sess.doc, None);
        assert!(out_org.contains("#+TITLE: Test Optics"));
        assert!(out_org.contains("* Section One :tag1:tag2:"));
        assert!(out_org.contains("| ColA | ColB |"));
        assert!(out_org.contains("* TODO Second Section"));

        let reloaded = load_org_str(&out_org, None).unwrap();
        assert_eq!(reloaded.nodes.len(), orig_len);
    }

    #[test]
    fn test_minder_tar_gz_and_xml_roundtrip() {
        let mut sess = MinderSession::from_doc(MapDocument::new_empty());
        let fake_svg = br#"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20" fill="red"/></svg>"#;
        sess.doc.images.insert(
            7,
            ImageAsset {
                id: 7,
                uri: "".into(),
                ext: ".svg".into(),
                data: fake_svg.to_vec(),
            },
        );
        sess.doc.source_format = SourceFormat::MinderTarGz;
        if let Some(r) = sess.doc.nodes.get_mut(&0) {
            r.image = Some(NodeImageRef {
                id: 7,
                crop_x: 0,
                crop_y: 0,
                crop_w: 0,
                crop_h: 0,
                size: 80.0,
            });
            r.table = Some(NodeTable {
                rows: 2,
                columns: 2,
                cells: vec![
                    TableCell {
                        row: 0,
                        col: 0,
                        rowspan: 1,
                        colspan: 1,
                        text: "H1".into(),
                        align: "left".into(),
                        highlighted: true,
                        bold: true,
                        italic: false,
                        underline: false,
                        strikethrough: false,
                    },
                    TableCell {
                        row: 1,
                        col: 1,
                        rowspan: 1,
                        colspan: 1,
                        text: "V2".into(),
                        align: "right".into(),
                        highlighted: false,
                        bold: false,
                        italic: false,
                        underline: false,
                        strikethrough: false,
                    },
                ],
            });
        }

        let tmp = std::env::temp_dir().join(format!("emacs-minder-rt-{}.minder", std::process::id()));
        let tmp_str = tmp.to_string_lossy().into_owned();
        save_minder_file(&sess.doc, &tmp_str).unwrap();
        let reloaded_bytes = std::fs::read(&tmp).unwrap();
        let _ = std::fs::remove_file(&tmp);

        let reloaded = load_minder_bytes(&reloaded_bytes, None).unwrap();
        assert_eq!(reloaded.source_format, SourceFormat::MinderTarGz);
        assert!(reloaded.images.contains_key(&7));
        assert!(reloaded.nodes[&0].image.is_some());
        assert!(reloaded.nodes[&0].table.is_some());
    }

    #[test]
    fn test_real_user_fixtures_if_present() {
        let formula_path = "/home/thinky/Projects/Kraken-Optical-Simulator/attachment/Formula.minder";
        if Path::new(formula_path).exists() {
            let doc = load_minder_file(formula_path).expect("load Formula.minder");
            assert!(doc.nodes.len() > 100);
            assert!(!doc.images.is_empty());
            assert!(doc.nodes.values().any(|n| n.table.is_some()));
            let mut sess = MinderSession::from_doc(doc);
            zoom_fit(&mut sess.doc);
            let png = render_viewport_png(&mut sess.doc, &mut sess.assets, &sess.latex, 1000, 700)
                .unwrap();
            assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
        }

        let build_path = "/home/thinky/Projects/Minder/build.minder";
        if Path::new(build_path).exists() {
            let doc = load_minder_file(build_path).expect("load build.minder");
            assert!(doc.nodes.len() > 10);
            let mut sess = MinderSession::from_doc(doc);
            zoom_fit(&mut sess.doc);
            let png = render_viewport_png(&mut sess.doc, &mut sess.assets, &sess.latex, 800, 600)
                .unwrap();
            assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
        }

        let optics_path = "/home/thinky/Projects/org/optics.org";
        if Path::new(optics_path).exists() {
            let doc = load_org_file(optics_path).expect("load optics.org");
            assert!(doc.nodes.len() > 30);
            let mut sess = MinderSession::from_doc(doc);
            zoom_fit(&mut sess.doc);
            let png = render_viewport_png(&mut sess.doc, &mut sess.assets, &sess.latex, 1000, 700)
                .unwrap();
            assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
        }
    }

    #[test]
    fn test_live_latex_when_available() {
        let has_latex = std::process::Command::new("latex")
            .arg("--version")
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false);
        let has_dvisvgm = std::process::Command::new("dvisvgm")
            .arg("--version")
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false);
        if has_latex && has_dvisvgm {
            let res = compile_latex_sync("\\frac{1}{\\lambda} = R\\left(\\frac{1}{n_1^2} - \\frac{1}{n_2^2}\\right)").expect("live latex compile");
            assert!(res.metrics.width_px > 20.0);
            assert!(res.svg.windows(4).any(|w| w == b"<svg"));
        }
    }

    #[test]
    fn test_unpremul_lut_exact() {
        for a in 1u32..=255 {
            for c in 0u32..=a {
                let exact = ((c * 255 + (a >> 1)) / a).min(255) as u8;
                let lut = crate::ffi::unpremul_channel(c, a);
                assert_eq!(lut, exact, "mismatch for c={c}, a={a}");
            }
        }
    }

    #[test]
    fn test_fast_drag_session_pan_move_resize() {
        let mut sess = MinderSession::from_doc(MapDocument::new_empty());
        apply_command(
            &mut sess.doc,
            EditCommand::AddChild {
                parent_id: Some(0),
                text: Some("Long optical wavefront propagation note for drag wrapping test.".into()),
            },
        )
        .unwrap();
        let cid = sess.doc.selected_node.unwrap();
        apply_command(
            &mut sess.doc,
            EditCommand::AddChild {
                parent_id: Some(cid),
                text: Some("Grandchild".into()),
            },
        )
        .unwrap();
        apply_command(&mut sess.doc, EditCommand::SelectNode { id: cid }).unwrap();
        apply_command(&mut sess.doc, EditCommand::ZoomReset).unwrap();

        // 1. Pan drag with adaptive raster dimensions (800x500 -> 640x400)
        let ox0 = sess.doc.origin_x;
        let oy0 = sess.doc.origin_y;
        drag_begin(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            "pan",
            None,
            true,
            800,
            500,
            640,
            400,
        )
        .unwrap();
        assert!(sess.bufs.pan_cache.is_some());
        let png_pan = drag_step(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            -45.0,
            25.0,
            0.0,
            800,
            500,
            640,
            400,
        )
        .unwrap()
        .to_vec();
        assert!(png_pan.starts_with(b"\x89PNG\r\n\x1a\n"));
        let dec_pan = crate::ffi::CairoSurface::from_pixbuf_bytes(&png_pan).unwrap();
        assert_eq!(dec_pan.width, 640);
        assert_eq!(dec_pan.height, 400);
        drag_end(&mut sess.doc, &mut sess.assets, &sess.latex, &mut sess.bufs);
        assert!((sess.doc.origin_x - (ox0 - 45.0)).abs() < 1e-6);
        assert!((sess.doc.origin_y - (oy0 + 25.0)).abs() < 1e-6);

        // 2. Subtree Move drag with side flip & single undo
        let gcid = sess.doc.nodes[&cid].children[0];
        let orig_cx = sess.doc.nodes[&cid].posx;
        let orig_gx = sess.doc.nodes[&gcid].posx;
        drag_begin(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            "move",
            Some(cid),
            true,
            800,
            500,
            640,
            400,
        )
        .unwrap();
        let png_mv = drag_step(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            -550.0,
            60.0,
            0.0,
            800,
            500,
            640,
            400,
        )
        .unwrap()
        .to_vec();
        assert!(png_mv.starts_with(b"\x89PNG\r\n\x1a\n"));
        drag_end(&mut sess.doc, &mut sess.assets, &sess.latex, &mut sess.bufs);
        assert_eq!(sess.doc.nodes[&0].layout, LayoutKind::Manual);
        assert_eq!(sess.doc.nodes[&cid].side, NodeSide::Left);
        assert!((sess.doc.nodes[&cid].posx - (orig_cx - 550.0)).abs() < 1e-6);
        assert!((sess.doc.nodes[&gcid].posx - (orig_gx - 550.0)).abs() < 1e-6);
        assert!(sess.doc.undo());
        assert!((sess.doc.nodes[&cid].posx - orig_cx).abs() < 1e-6);

        // 3. Resize drag on Org document (defers full relayout until drag_end)
        let org_doc = load_org_str(
            "* Root\n** Child A wraps cleanly when resized wider or narrower interactively\n** Child B\n",
            None,
        )
        .unwrap();
        let mut org_sess = MinderSession::from_doc(org_doc);
        let child_a = org_sess
            .doc
            .nodes
            .values()
            .find(|n| n.text.contains("Child A"))
            .unwrap()
            .id;
        let orig_w = org_sess.doc.nodes[&child_a].width;
        drag_begin(
            &mut org_sess.doc,
            &mut org_sess.assets,
            &org_sess.latex,
            &mut org_sess.bufs,
            "resize",
            Some(child_a),
            true,
            800,
            500,
            640,
            400,
        )
        .unwrap();
        let png_rs = drag_step(
            &mut org_sess.doc,
            &mut org_sess.assets,
            &org_sess.latex,
            &mut org_sess.bufs,
            0.0,
            0.0,
            460.0,
            800,
            500,
            640,
            400,
        )
        .unwrap()
        .to_vec();
        assert!(png_rs.starts_with(b"\x89PNG\r\n\x1a\n"));
        assert!(org_sess.doc.nodes[&child_a].width > 420.0);
        drag_end(
            &mut org_sess.doc,
            &mut org_sess.assets,
            &org_sess.latex,
            &mut org_sess.bufs,
        );
        assert!(org_sess.doc.undo());
        crate::render::prepare_document_for_render(
            &mut org_sess.doc,
            &mut org_sess.assets,
            &org_sess.latex,
        );
        assert!((org_sess.doc.nodes[&child_a].width - orig_w).abs() < 2.0);
    }

    #[test]
    fn test_zoom_invariant_text_and_fast_wheel() {
        let optics_path = "/home/thinky/Projects/org/optics.org";
        let mut sess = if Path::new(optics_path).exists() {
            let mut doc = load_org_file(optics_path).expect("load optics.org");
            doc.layout_dirty = true;
            MinderSession::from_doc(doc)
        } else {
            let doc = load_org_str("* OPTICS\n** Tasks\n** Multiline Equation\n", None).unwrap();
            MinderSession::from_doc(doc)
        };
        crate::render::prepare_document_for_render(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
        );

        let surf = crate::ffi::CairoSurface::new_argb32(64, 64).unwrap();
        let cr = crate::ffi::CairoContext::new(&surf).unwrap();
        for title in ["OPTICS", "Tasks", "Multiline Equation"] {
            if let Some(node) = sess.doc.nodes.values().find(|n| n.text == title) {
                let pad = node.style.nodepadding.max(4.0);
                let (left_bw, right_bw) = crate::layout::node_badge_widths(node);
                let draw_w = (node.width - 2.0 * pad - left_bw - right_bw).max(20.0);
                for sc in [1.0f64, 0.72, 0.21] {
                    cr.save();
                    cr.scale(sc, sc);
                    let layout = crate::layout::build_rich_pango_layout(
                        &cr,
                        &node.text,
                        &node.style.nodefont,
                        draw_w,
                        Rgba::rgb(0.0, 0.0, 0.0),
                        &node.style.nodetextalign,
                        &sess.latex,
                    )
                    .unwrap();
                    assert_eq!(
                        layout.line_count(),
                        1,
                        "Expected '{}' to remain 1 line at scale {sc} (draw_w={draw_w}, width={})",
                        title,
                        node.width
                    );
                    cr.restore();
                }
            }
        }

        // Verify pan_fast and zoom_fast subr backends
        apply_command(&mut sess.doc, EditCommand::ZoomReset).unwrap();
        let ox0 = sess.doc.origin_x;
        let oy0 = sess.doc.origin_y;
        let sc0 = sess.doc.scale;
        let p_pan = pan_fast(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            -30.0,
            45.0,
            1280,
            720,
            800,
            450,
        )
        .unwrap()
        .to_vec();
        assert!(p_pan.starts_with(b"\x89PNG\r\n\x1a\n"));
        let dec1 = crate::ffi::CairoSurface::from_pixbuf_bytes(&p_pan).unwrap();
        assert_eq!((dec1.width, dec1.height), (800, 450));
        assert!((sess.doc.origin_x - (ox0 - 30.0 / sc0)).abs() < 1e-6);
        assert!((sess.doc.origin_y - (oy0 + 45.0 / sc0)).abs() < 1e-6);

        let p_zoom = zoom_fast(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            1.25,
            Some(640.0),
            Some(360.0),
            1280,
            720,
            800,
            450,
        )
        .unwrap()
        .to_vec();
        assert!(p_zoom.starts_with(b"\x89PNG\r\n\x1a\n"));
        assert!((sess.doc.scale - sc0 * 1.25).abs() < 1e-6);
    }

    #[test]
    fn test_stored_png_subrect_exact() {
        let surf = crate::ffi::CairoSurface::new_argb32(128, 96).unwrap();
        let cr = crate::ffi::CairoContext::new(&surf).unwrap();
        cr.clear();
        cr.set_operator_source();
        cr.set_rgba(1.0, 0.0, 0.0, 1.0);
        cr.rectangle(20.0, 16.0, 24.0, 20.0);
        cr.fill();
        cr.set_rgba(0.0, 0.0, 1.0, 0.5);
        cr.rectangle(44.0, 24.0, 20.0, 20.0);
        cr.fill();
        drop(cr);

        let mut raw = Vec::new();
        let mut idat = Vec::new();
        let mut out = Vec::new();
        surf.write_rect_to_png_stored_into(16, 12, 64, 48, &mut raw, &mut idat, &mut out)
            .unwrap();
        assert!(out.starts_with(b"\x89PNG\r\n\x1a\n"));

        let decoded = crate::ffi::CairoSurface::from_pixbuf_bytes(&out).unwrap();
        assert_eq!((decoded.width, decoded.height), (64, 48));
        // (16, 12) in source -> (0, 0) in subrect: transparent
        assert_eq!(decoded.argb_pixel(0, 0), 0);
        // (24, 20) in source -> (8, 8) in subrect: opaque red
        assert_eq!(decoded.argb_pixel(8, 8), 0xffff_0000);
        // (50, 30) in source -> (34, 18) in subrect: ~50% translucent blue
        let blue_px = decoded.argb_pixel(34, 18);
        let a = (blue_px >> 24) & 0xff;
        let b = blue_px & 0xff;
        assert!((126..=129).contains(&a), "expected alpha ~128, got {a}");
        assert!((126..=129).contains(&b), "expected premul blue ~128, got {b}");
    }

    #[test]
    fn test_pan_surface_and_pan_offset() {
        let mut sess = MinderSession::from_doc(MapDocument::new_empty());
        for i in 0..4 {
            apply_command(
                &mut sess.doc,
                EditCommand::AddChild {
                    parent_id: Some(0),
                    text: Some(format!("Pan Child {i}")),
                },
            )
            .unwrap();
        }
        apply_command(&mut sess.doc, EditCommand::ZoomReset).unwrap();

        let (png, info) = crate::render::render_pan_surface(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            800,
            600,
            1.0,
        )
        .unwrap();
        assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
        assert!(info.logical_w > 800);
        assert!(info.logical_h > 600);
        let dec = crate::ffi::CairoSurface::from_pixbuf_bytes(png).unwrap();
        assert_eq!((dec.width, dec.height), (info.logical_w, info.logical_h));

        let (ox0, oy0) =
            crate::render::pan_offset(&mut sess.doc, &mut sess.bufs, 0.0, 0.0).unwrap();
        let (ox1, oy1) =
            crate::render::pan_offset(&mut sess.doc, &mut sess.bufs, 40.0, -30.0).unwrap();
        assert_eq!(ox1 - ox0, 40);
        assert_eq!(oy1 - oy0, -30);

        // Moving past overscan boundary returns None
        assert!(crate::render::pan_offset(&mut sess.doc, &mut sess.bufs, 5000.0, 0.0).is_none());
    }

    #[test]
    fn test_tiled_drag_dirty_subset_and_large_subtree() {
        let mut sess = MinderSession::from_doc(MapDocument::new_empty());
        apply_command(
            &mut sess.doc,
            EditCommand::AddChild {
                parent_id: Some(0),
                text: Some("Draggable Child".into()),
            },
        )
        .unwrap();
        let cid = sess.doc.selected_node.unwrap();
        apply_command(
            &mut sess.doc,
            EditCommand::AddChild {
                parent_id: Some(cid),
                text: Some("Grandchild".into()),
            },
        )
        .unwrap();
        apply_command(&mut sess.doc, EditCommand::SelectNode { id: cid }).unwrap();
        apply_command(&mut sess.doc, EditCommand::ZoomReset).unwrap();

        crate::render::drag_begin_tiled(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            "move",
            Some(cid),
            true,
            1280,
            800,
            1.0,
            256,
        )
        .unwrap();
        let tiles = crate::render::drag_step_tiles(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
            24.0,
            16.0,
            0.0,
            1280,
            800,
            1.0,
            256,
        )
        .unwrap();
        // 1280x800 with 256px tiles = 5 * 4 = 20 total tiles; dirty subset must be much smaller
        assert!(!tiles.is_empty() && tiles.len() < 20, "tiles.len() = {}", tiles.len());
        for (col, row, bytes) in &tiles {
            assert!((0..5).contains(col));
            assert!((0..4).contains(row));
            let dec = crate::ffi::CairoSurface::from_pixbuf_bytes(bytes).unwrap();
            assert!(dec.width <= 256 && dec.height <= 256);
        }
        crate::render::drag_end(
            &mut sess.doc,
            &mut sess.assets,
            &sess.latex,
            &mut sess.bufs,
        );

        // Verify shift_subtree shifts tree_bbox and hitboxes alongside posx/posy
        let before_tb = sess.doc.nodes[&cid].tree_bbox.clone();
        let before_fb = sess.doc.nodes[&cid].fold_bbox.clone();
        let before_rb = sess.doc.nodes[&cid].resizer_bbox.clone();
        crate::layout::shift_subtree(&mut sess.doc, cid, 50.0, -25.0);
        assert!((sess.doc.nodes[&cid].tree_bbox.x - (before_tb.x + 50.0)).abs() < 1e-6);
        assert!((sess.doc.nodes[&cid].tree_bbox.y - (before_tb.y - 25.0)).abs() < 1e-6);
        assert!((sess.doc.nodes[&cid].fold_bbox.x - (before_fb.x + 50.0)).abs() < 1e-6);
        assert!((sess.doc.nodes[&cid].resizer_bbox.x - (before_rb.x + 50.0)).abs() < 1e-6);
    }

    #[test]
    fn test_undo_preserves_emacs_dynamic_theme() {
        let mut sess = MinderSession::from_doc(MapDocument::new_empty());
        apply_command(
            &mut sess.doc,
            EditCommand::SetEmacsColors {
                bg: "#10141c".into(),
                fg: "#e5e9f0".into(),
                accent: "#88c0d0".into(),
                selection_bg: "#4c566a".into(),
                selection_fg: "#eceff4".into(),
                branch_colors: vec!["#bf616a".into(), "#a3be8c".into()],
            },
        )
        .unwrap();
        assert_eq!(sess.doc.theme_name, "emacs_dynamic");
        assert!(sess.doc.theme.background.is_dark());

        apply_command(
            &mut sess.doc,
            EditCommand::AddChild {
                parent_id: Some(0),
                text: Some("Temporary Node".into()),
            },
        )
        .unwrap();
        assert!(sess.doc.undo());
        assert_eq!(sess.doc.theme_name, "emacs_dynamic");
        assert_eq!(
            sess.doc.theme.background,
            Rgba::from_hex_or_name("#10141c").unwrap()
        );
        assert_eq!(
            sess.doc.theme.foreground,
            Rgba::from_hex_or_name("#e5e9f0").unwrap()
        );
    }

    #[test]
    fn test_minder_roundtrip_preserves_groups_ideas_stickers_nodelinks() {
        let xml = r##"<?xml version="1.0"?>
<minder version="2.0.9" parent-etag="" etag="1">
  <theme name="default" label="Light"/>
  <nodes>
    <node id="0" posx="0" posy="0" width="120" height="36" side="right">
      <nodename><text data="Root"/></nodename>
      <nodelink id="9" doc="other.minder" url="https://example.com/ref"/>
    </node>
    <node id="1" posx="220" posy="0" width="120" height="36" side="right">
      <nodename><text data="Leaf"/></nodename>
    </node>
  </nodes>
  <groups>
    <group color="#ff0000">
      <node id="0"/>
      <node id="1"/>
      <groupnote>Cluster Alpha</groupnote>
    </group>
  </groups>
  <connections/>
  <stickers>
    <sticker name="star" posx="10" posy="20"/>
  </stickers>
  <nodelinks id="2">
    <nodelink id="9" fname="other.minder" title="Ref"/>
  </nodelinks>
  <ideas>
    <idea text="Brainstorm item"/>
  </ideas>
</minder>
"##;
        let doc = load_minder_bytes(xml.as_bytes(), None).unwrap();
        assert_eq!(doc.groups.len(), 1);
        assert_eq!(doc.groups[0].nodes, vec![0, 1]);
        assert_eq!(doc.groups[0].note, "Cluster Alpha");
        assert_eq!(doc.braindump, vec!["Brainstorm item"]);
        assert!(doc.nodes[&0].node_link.is_some());
        assert!(doc.raw_stickers_xml.is_some());
        assert!(doc.raw_nodelinks_xml.is_some());

        let saved_xml = crate::minder_io::serialize_minder_xml(&doc);
        let reloaded = load_minder_bytes(saved_xml.as_bytes(), None).unwrap();
        assert_eq!(reloaded.groups.len(), 1);
        assert_eq!(reloaded.groups[0].nodes, vec![0, 1]);
        assert_eq!(reloaded.groups[0].note, "Cluster Alpha");
        assert_eq!(reloaded.braindump, vec!["Brainstorm item"]);
        let nl = reloaded.nodes[&0].node_link.as_ref().unwrap();
        assert_eq!(nl.id, 9);
        assert_eq!(nl.doc, "other.minder");
        assert_eq!(nl.url, "https://example.com/ref");
        assert!(reloaded
            .raw_stickers_xml
            .as_deref()
            .unwrap()
            .contains("star"));
        assert!(reloaded
            .raw_nodelinks_xml
            .as_deref()
            .unwrap()
            .contains("other.minder"));
    }

    #[test]
    fn test_hit_test_topmost_overlapping_node() {
        let mut sess = MinderSession::from_doc(MapDocument::new_empty());
        apply_command(
            &mut sess.doc,
            EditCommand::AddChild {
                parent_id: Some(0),
                text: Some("Top Node".into()),
            },
        )
        .unwrap();
        let cid = sess.doc.selected_node.unwrap();
        crate::render::prepare_document_for_render(&mut sess.doc, &mut sess.assets, &sess.latex);
        let rx = sess.doc.nodes[&0].posx;
        let ry = sess.doc.nodes[&0].posy;
        if let Some(c) = sess.doc.nodes.get_mut(&cid) {
            c.posx = rx;
            c.posy = ry;
        }
        apply_command(&mut sess.doc, EditCommand::SelectClear).unwrap();
        apply_command(&mut sess.doc, EditCommand::ZoomReset).unwrap();
        let sx = (rx + 15.0 - sess.doc.origin_x) * sess.doc.scale;
        let sy = (ry + 12.0 - sess.doc.origin_y) * sess.doc.scale;
        let hit = hit_test(&sess.doc, sx, sy);
        assert_eq!(hit.kind, "node");
        assert_eq!(hit.node_id, Some(cid));
    }
}
