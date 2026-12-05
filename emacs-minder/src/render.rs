use crate::ffi::*;
use crate::latex::LatexCache;
use crate::layout::{
    build_rich_pango_layout, document_bounds, ensure_all_tree_bboxes, ensure_minimum_node_sizes,
    measure_single_node, node_badge_widths, relayout_document, shift_subtree, update_badge_hitboxes,
    update_single_badge_hitbox, AssetCache,
};
use crate::model::*;
use std::collections::HashSet;

fn rects_intersect(a: &Rect, b: &Rect) -> bool {
    a.x < b.x + b.w && a.x + a.w > b.x && a.y < b.y + b.h && a.y + a.h > b.y
}

fn expand_rect(r: &Rect, margin: f64) -> Rect {
    Rect {
        x: r.x - margin,
        y: r.y - margin,
        w: r.w + 2.0 * margin,
        h: r.h + 2.0 * margin,
    }
}

fn merge_rects(a: &Rect, b: &Rect) -> Rect {
    let min_x = a.x.min(b.x);
    let min_y = a.y.min(b.y);
    let max_x = (a.x + a.w).max(b.x + b.w);
    let max_y = (a.y + a.h).max(b.y + b.h);
    Rect {
        x: min_x,
        y: min_y,
        w: max_x - min_x,
        h: max_y - min_y,
    }
}

fn set_dash_from_style(cr: &CairoContext, dash: &str, width: f64) {
    let w = width.max(1.0);
    match dash.to_ascii_lowercase().as_str() {
        "dotted" => cr.set_dash(&[w, w * 2.2], 0.0),
        "short" | "dashed" => cr.set_dash(&[w * 3.0, w * 2.0], 0.0),
        "long" => cr.set_dash(&[w * 6.0, w * 3.0], 0.0),
        _ => cr.set_dash(&[], 0.0),
    }
}

fn draw_arrow_head(cr: &CairoContext, x: f64, y: f64, angle: f64, size: f64) {
    let len = (size * 3.8).max(7.0);
    let spread = 0.45;
    cr.save();
    cr.new_path();
    cr.move_to(x, y);
    cr.line_to(
        x - len * (angle - spread).cos(),
        y - len * (angle - spread).sin(),
    );
    cr.line_to(
        x - len * (angle + spread).cos(),
        y - len * (angle + spread).sin(),
    );
    cr.close_path();
    cr.fill();
    cr.restore();
}

fn link_points(parent: &Node, child: &Node) -> ((f64, f64), (f64, f64)) {
    let from_under = parent.style.nodeborder == NodeBorder::Underlined && !parent.is_root();
    let to_under = child.style.nodeborder == NodeBorder::Underlined && !child.is_root();

    let py = if from_under {
        parent.posy + parent.height
    } else {
        parent.posy + parent.height / 2.0
    };
    let cy = if to_under {
        child.posy + child.height
    } else {
        child.posy + child.height / 2.0
    };

    match child.side {
        NodeSide::Right => {
            let fx = parent.posx + parent.width;
            let tx = child.posx;
            ((fx, py), (tx, cy))
        }
        NodeSide::Left => {
            let fx = parent.posx;
            let tx = child.posx + child.width;
            ((fx, py), (tx, cy))
        }
        NodeSide::Bottom => (
            (parent.posx + parent.width / 2.0, parent.posy + parent.height),
            (child.posx + child.width / 2.0, child.posy),
        ),
        NodeSide::Top => (
            (parent.posx + parent.width / 2.0, parent.posy),
            (child.posx + child.width / 2.0, child.posy + child.height),
        ),
    }
}

fn draw_branch_link(cr: &CairoContext, doc: &MapDocument, parent: &Node, child: &Node) {
    let color = doc
        .get_effective_color(child.id)
        .unwrap_or(doc.theme.foreground);
    let style = &parent.style;
    let lw = style.linkwidth.clamp(1.5, 6.0);
    let ((x1, y1), (x2, y2)) = link_points(parent, child);

    cr.save();
    cr.set_rgba(color.r, color.g, color.b, 0.92);
    cr.set_line_width(lw);
    cr.set_line_cap(CAIRO_LINE_CAP_ROUND);
    cr.set_line_join(CAIRO_LINE_JOIN_ROUND);
    set_dash_from_style(cr, &style.linkdash, lw);

    let horizontal = child.side.is_horizontal();
    cr.new_path();
    cr.move_to(x1, y1);

    let end_angle = match style.linktype {
        LinkType::Straight => {
            cr.line_to(x2, y2);
            (y2 - y1).atan2(x2 - x1)
        }
        LinkType::Squared => {
            if horizontal {
                let mx = (x1 + x2) / 2.0;
                cr.line_to(mx, y1);
                cr.line_to(mx, y2);
                cr.line_to(x2, y2);
                if x2 >= mx { 0.0 } else { std::f64::consts::PI }
            } else {
                let my = (y1 + y2) / 2.0;
                cr.line_to(x1, my);
                cr.line_to(x2, my);
                cr.line_to(x2, y2);
                if y2 >= my {
                    std::f64::consts::FRAC_PI_2
                } else {
                    -std::f64::consts::FRAC_PI_2
                }
            }
        }
        LinkType::Curved => {
            if horizontal {
                let mx = (x1 + x2) / 2.0;
                cr.curve_to(mx, y1, mx, y2, x2, y2);
                if x2 >= x1 { 0.0 } else { std::f64::consts::PI }
            } else {
                let my = (y1 + y2) / 2.0;
                cr.curve_to(x1, my, x2, my, x2, y2);
                if y2 >= y1 {
                    std::f64::consts::FRAC_PI_2
                } else {
                    -std::f64::consts::FRAC_PI_2
                }
            }
        }
        LinkType::Rounded => {
            let r = style.branchradius.clamp(6.0, 28.0);
            if horizontal {
                let dx = x2 - x1;
                let dy = y2 - y1;
                if dy.abs() < 1.0 || dx.abs() < 8.0 {
                    cr.line_to(x2, y2);
                } else {
                    let sdx = dx.signum();
                    let sdy = dy.signum();
                    let rad = r.min(dx.abs() / 2.0).min(dy.abs() / 2.0);
                    let bend_x = x1 + sdx * rad;
                    cr.curve_to(x1 + sdx * rad * 0.55, y1, bend_x, y1 + sdy * rad * 0.45, bend_x, y1 + sdy * rad);
                    cr.line_to(bend_x, y2 - sdy * rad);
                    cr.curve_to(bend_x, y2 - sdy * rad * 0.45, bend_x + sdx * rad * 0.55, y2, bend_x + sdx * rad, y2);
                    cr.line_to(x2, y2);
                }
                if x2 >= x1 { 0.0 } else { std::f64::consts::PI }
            } else {
                let mx = x1;
                let dy = y2 - y1;
                let dx = x2 - x1;
                if dx.abs() < 1.0 || dy.abs() < 8.0 {
                    cr.line_to(x2, y2);
                } else {
                    let sdx = dx.signum();
                    let sdy = dy.signum();
                    let rad = r.min(dx.abs() / 2.0).min(dy.abs() / 2.0);
                    let bend_y = y1 + sdy * rad;
                    cr.line_to(mx, bend_y - sdy * rad);
                    cr.curve_to(mx, bend_y, mx + sdx * rad * 0.45, bend_y, mx + sdx * rad, bend_y);
                    cr.line_to(x2, bend_y);
                    cr.line_to(x2, y2);
                }
                if y2 >= y1 {
                    std::f64::consts::FRAC_PI_2
                } else {
                    -std::f64::consts::FRAC_PI_2
                }
            }
        }
    };
    cr.stroke();

    if style.linkarrow {
        draw_arrow_head(cr, x2, y2, end_angle, style.linkarrowsize);
    }

    cr.restore();
}

fn draw_single_connection(
    cr: &CairoContext,
    doc: &MapDocument,
    idx: usize,
    conn: &Connection,
    latex_cache: &LatexCache,
    view_world: Option<&Rect>,
) {
    let Some(from_n) = doc.nodes.get(&conn.from_id) else {
        return;
    };
    let Some(to_n) = doc.nodes.get(&conn.to_id) else {
        return;
    };
    let x1 = from_n.posx + from_n.width / 2.0;
    let y1 = from_n.posy + from_n.height / 2.0;
    let x2 = to_n.posx + to_n.width / 2.0;
    let y2 = to_n.posy + to_n.height / 2.0;

    let (cx, cy) = if conn.drag_x == 0.0 && conn.drag_y == 0.0 {
        let mx = (x1 + x2) / 2.0;
        let my = (y1 + y2) / 2.0;
        let dx = x2 - x1;
        let dy = y2 - y1;
        let dist = (dx * dx + dy * dy).sqrt().max(1.0);
        (mx - dy / dist * 40.0, my + dx / dist * 40.0)
    } else {
        (conn.drag_x, conn.drag_y)
    };

    if let Some(vw) = view_world {
        let min_x = x1.min(x2).min(cx) - 160.0;
        let min_y = y1.min(y2).min(cy) - 120.0;
        let max_x = x1.max(x2).max(cx) + 160.0;
        let max_y = y1.max(y2).max(cy) + 120.0;
        let cb = Rect {
            x: min_x,
            y: min_y,
            w: max_x - min_x,
            h: max_y - min_y,
        };
        if !rects_intersect(&cb, vw) {
            return;
        }
    }

    let col = conn.color.unwrap_or(doc.theme.connection_background);
    let selected = doc.selected_connection == Some(idx);

    cr.save();
    cr.set_rgba(col.r, col.g, col.b, if selected { 1.0 } else { 0.85 });
    let lw = conn.style.connectionlwidth.max(2.0);
    cr.set_line_width(lw);
    set_dash_from_style(cr, &conn.style.connectiondash, lw);

    cr.new_path();
    cr.move_to(x1, y1);
    let c1x = x1 + (2.0 / 3.0) * (cx - x1);
    let c1y = y1 + (2.0 / 3.0) * (cy - y1);
    let c2x = x2 + (2.0 / 3.0) * (cx - x2);
    let c2y = y2 + (2.0 / 3.0) * (cy - y2);
    cr.curve_to(c1x, c1y, c2x, c2y, x2, y2);
    cr.stroke();

    cr.set_dash(&[], 0.0);
    let arrow = conn.style.connectionarrow.as_str();
    if arrow.contains("to") {
        let angle = (y2 - c2y).atan2(x2 - c2x);
        draw_arrow_head(cr, x2, y2, angle, 2.2);
    }
    if arrow.contains("from") {
        let angle = (y1 - c1y).atan2(x1 - c1x);
        draw_arrow_head(cr, x1, y1, angle, 2.2);
    }

    if !conn.title.trim().is_empty() {
        let mx = 0.25 * x1 + 0.5 * cx + 0.25 * x2;
        let my = 0.25 * y1 + 0.5 * cy + 0.25 * y2;
        let fg = col.contrast_fg();
        if let Ok(layout) = build_rich_pango_layout(
            cr,
            &conn.title,
            &conn.style.connectionfont,
            conn.style.connectiontwidth.max(180.0),
            fg,
            "center",
            latex_cache,
        ) {
            let (pw, ph) = layout.pixel_size();
            let pad = 6.0;
            let bx = mx - pw / 2.0 - pad;
            let by = my - ph / 2.0 - pad;
            cr.set_rgba(col.r, col.g, col.b, 0.94);
            cr.rounded_rect(bx, by, pw + 2.0 * pad, ph + 2.0 * pad, 6.0);
            cr.fill();
            cr.set_rgba(fg.r, fg.g, fg.b, 1.0);
            layout.update_and_show(cr, mx - pw / 2.0, my - ph / 2.0);
        }
    }
    cr.restore();
}

fn draw_connections(
    cr: &CairoContext,
    doc: &MapDocument,
    latex_cache: &LatexCache,
    view_world: Option<&Rect>,
    skip_nodes: Option<&HashSet<i32>>,
) {
    for (idx, conn) in doc.connections.iter().enumerate() {
        if let Some(skip) = skip_nodes {
            if skip.contains(&conn.from_id) || skip.contains(&conn.to_id) {
                continue;
            }
        }
        draw_single_connection(cr, doc, idx, conn, latex_cache, view_world);
    }
}

fn draw_connections_for_nodes(
    cr: &CairoContext,
    doc: &MapDocument,
    latex_cache: &LatexCache,
    node_ids: &HashSet<i32>,
    exclude_internal: bool,
    view_world: Option<&Rect>,
) {
    for (idx, conn) in doc.connections.iter().enumerate() {
        let from_in = node_ids.contains(&conn.from_id);
        let to_in = node_ids.contains(&conn.to_id);
        if !from_in && !to_in {
            continue;
        }
        if exclude_internal && from_in && to_in {
            continue;
        }
        draw_single_connection(cr, doc, idx, conn, latex_cache, view_world);
    }
}

fn draw_node_table(
    cr: &CairoContext,
    table: &NodeTable,
    x: f64,
    y: f64,
    font_str: &str,
    fg: Rgba,
    accent: Rgba,
    latex_cache: &LatexCache,
) -> f64 {
    let rows = table.rows.max(1);
    let cols = table.columns.max(1);
    let mut col_widths = vec![28.0f64; cols];
    let mut row_heights = vec![24.0f64; rows];
    let cell_pad_x = 12.0;
    let cell_pad_y = 8.0;

    let mut layouts: Vec<Option<PangoLayout>> = Vec::with_capacity(table.cells.len());
    for cell in &table.cells {
        if cell.row >= rows || cell.col >= cols {
            layouts.push(None);
            continue;
        }
        let layout = if !cell.text.trim().is_empty() {
            build_rich_pango_layout(cr, &cell.text, font_str, 260.0, fg, &cell.align, latex_cache).ok()
        } else {
            None
        };
        if let Some(ref l) = layout {
            let (pw, ph) = l.pixel_size();
            let need_w = pw + cell_pad_x;
            let need_h = ph + cell_pad_y;

            let cspan = cell.colspan.max(1).min(cols - cell.col);
            let rspan = cell.rowspan.max(1).min(rows - cell.row);

            let cur_w: f64 = col_widths[cell.col..cell.col + cspan].iter().sum();
            if need_w > cur_w {
                let add = (need_w - cur_w) / cspan as f64;
                for w in &mut col_widths[cell.col..cell.col + cspan] {
                    *w += add;
                }
            }
            let cur_h: f64 = row_heights[cell.row..cell.row + rspan].iter().sum();
            if need_h > cur_h {
                let add = (need_h - cur_h) / rspan as f64;
                for h in &mut row_heights[cell.row..cell.row + rspan] {
                    *h += add;
                }
            }
        }
        layouts.push(layout);
    }

    let total_h: f64 = row_heights.iter().sum();
    let mut col_x = vec![x; cols + 1];
    for c in 0..cols {
        col_x[c + 1] = col_x[c] + col_widths[c];
    }
    let mut row_y = vec![y; rows + 1];
    for r in 0..rows {
        row_y[r + 1] = row_y[r] + row_heights[r];
    }

    cr.save();
    for (cell, layout_opt) in table.cells.iter().zip(layouts.into_iter()) {
        if cell.row >= rows || cell.col >= cols {
            continue;
        }
        let r2 = (cell.row + cell.rowspan.max(1)).min(rows);
        let c2 = (cell.col + cell.colspan.max(1)).min(cols);
        let cx = col_x[cell.col];
        let cy = row_y[cell.row];
        let cw = col_x[c2] - cx;
        let ch = row_y[r2] - cy;

        if cell.highlighted {
            cr.set_rgba(accent.r, accent.g, accent.b, 0.22);
            cr.rectangle(cx, cy, cw, ch);
            cr.fill();
        }
        cr.set_rgba(fg.r, fg.g, fg.b, 0.45);
        cr.set_line_width(1.0);
        cr.rectangle(cx, cy, cw, ch);
        cr.stroke();

        if let Some(layout) = layout_opt {
            layout.set_width_px(Some((cw - 8.0).max(20.0)));
            let (pw, ph) = layout.pixel_size();
            let tx = match cell.align.as_str() {
                "center" => cx + (cw - pw) / 2.0,
                "right" => cx + cw - pw - 5.0,
                _ => cx + 5.0,
            };
            let ty = cy + (ch - ph) / 2.0;
            cr.set_rgba(fg.r, fg.g, fg.b, 1.0);
            layout.update_and_show(cr, tx, ty);
        }
    }
    cr.restore();
    total_h
}

fn draw_single_node_only(
    cr: &CairoContext,
    doc: &MapDocument,
    id: i32,
    assets: &AssetCache,
    latex_cache: &LatexCache,
) {
    let Some(n) = doc.nodes.get(&id) else {
        return;
    };

    let is_sel = doc.selected_node == Some(id);
    let is_connect_src = doc.connect_from == Some(id);
    let branch_color = doc
        .get_effective_color(id)
        .unwrap_or(doc.theme.root_background);
    let fill_color = if n.is_root() {
        n.color.unwrap_or(doc.theme.root_background)
    } else {
        branch_color
    };

    let filled = n.is_root() || (n.style.nodefill && n.style.nodeborder.is_fillable());
    let text_fg = if is_sel && filled {
        fill_color.contrast_fg()
    } else if filled {
        if n.is_root() && n.color.is_none() {
            doc.theme.root_foreground
        } else {
            fill_color.contrast_fg()
        }
    } else {
        doc.theme.foreground
    };

    cr.save();

    // Selection glow / highlight frame
    if is_sel || is_connect_src {
        let sel = if is_connect_src {
            Rgba::rgb(0.95, 0.55, 0.15)
        } else {
            doc.theme.nodesel_background
        };
        if !filled {
            cr.set_rgba(sel.r, sel.g, sel.b, 0.22);
            cr.rounded_rect(n.posx - 3.0, n.posy - 3.0, n.width + 6.0, n.height + 6.0, 8.0);
            cr.fill();
        }
        cr.set_rgba(sel.r, sel.g, sel.b, 0.95);
        cr.set_line_width(2.5);
        cr.rounded_rect(n.posx - 4.0, n.posy - 4.0, n.width + 8.0, n.height + 8.0, 9.0);
        cr.stroke();
    }

    // Node border & fill
    let bw = n.style.nodeborderwidth.clamp(1.5, 5.0);
    let x = n.posx;
    let y = n.posy;
    let w = n.width;
    let h = n.height;

    match n.style.nodeborder {
        NodeBorder::Squared => {
            if filled {
                cr.set_rgba(fill_color.r, fill_color.g, fill_color.b, 0.95);
                cr.rectangle(x, y, w, h);
                cr.fill();
            }
            cr.set_rgba(branch_color.r, branch_color.g, branch_color.b, 0.95);
            cr.set_line_width(bw);
            cr.rectangle(x, y, w, h);
            cr.stroke();
        }
        NodeBorder::Rounded | NodeBorder::Pill => {
            let rad = if n.style.nodeborder == NodeBorder::Pill {
                h / 2.0
            } else {
                10.0
            };
            if filled {
                cr.set_rgba(fill_color.r, fill_color.g, fill_color.b, 0.95);
                cr.rounded_rect(x, y, w, h, rad);
                cr.fill();
            }
            cr.set_rgba(branch_color.r, branch_color.g, branch_color.b, 0.95);
            cr.set_line_width(bw);
            cr.rounded_rect(x, y, w, h, rad);
            cr.stroke();
        }
        NodeBorder::Bracket => {
            cr.set_rgba(branch_color.r, branch_color.g, branch_color.b, 0.95);
            cr.set_line_width(bw);
            cr.new_path();
            cr.move_to(x + 8.0, y);
            cr.line_to(x, y);
            cr.line_to(x, y + h);
            cr.line_to(x + 8.0, y + h);
            cr.move_to(x + w - 8.0, y);
            cr.line_to(x + w, y);
            cr.line_to(x + w, y + h);
            cr.line_to(x + w - 8.0, y + h);
            cr.stroke();
        }
        NodeBorder::Underlined => {
            if n.is_root() {
                cr.set_rgba(fill_color.r, fill_color.g, fill_color.b, 0.96);
                cr.rounded_rect(x, y, w, h, 10.0);
                cr.fill();
            } else {
                cr.set_rgba(branch_color.r, branch_color.g, branch_color.b, 0.92);
                cr.set_line_width(n.style.linkwidth.clamp(1.5, 5.0));
                cr.set_line_cap(CAIRO_LINE_CAP_ROUND);
                cr.new_path();
                cr.move_to(x, y + h);
                cr.line_to(x + w, y + h);
                cr.stroke();
            }
        }
        NodeBorder::None => {
            if n.is_root() {
                cr.set_rgba(fill_color.r, fill_color.g, fill_color.b, 0.96);
                cr.rounded_rect(x, y, w, h, 10.0);
                cr.fill();
            }
        }
    }

    // Node content layout vertically stacked
    let pad = n.style.nodepadding.max(4.0);
    let mut cursor_y = y + pad;
    let inner_x = x + pad;
    let inner_w = (w - 2.0 * pad).max(20.0);

    // 1. Optional image
    if let Some(ref img_ref) = n.image {
        if let Some(meta) = assets.get_meta(img_ref.id) {
            let src_w = if img_ref.crop_w > 0 {
                img_ref.crop_w as f64
            } else {
                meta.width
            };
            let src_h = if img_ref.crop_h > 0 {
                img_ref.crop_h as f64
            } else {
                meta.height
            };
            let dw = img_ref.size.max(32.0).min(inner_w);
            let dh = (dw * src_h / src_w.max(1.0)).max(20.0);
            let ix = inner_x + (inner_w - dw) / 2.0;

            cr.save();
            cr.rounded_rect(ix, cursor_y, dw, dh, 4.0);
            cr.clip();
            if meta.is_svg {
                if let Some(svg_doc) = assets.get_svg(img_ref.id) {
                    let _ = svg_doc.render(cr, ix, cursor_y, dw, dh);
                }
            } else if let Some(surf) = assets.get_surface(img_ref.id) {
                cr.translate(ix, cursor_y);
                cr.scale(dw / surf.width.max(1) as f64, dh / surf.height.max(1) as f64);
                cr.set_source_surface(surf, 0.0, 0.0);
                cr.paint();
            }
            cr.restore();
            cursor_y += dh + 6.0;
        }
    }

    // 2. Task checkbox + TODO badge + Title text
    let mut text_x = inner_x;
    if n.task_enabled {
        let bx = text_x;
        let by = cursor_y + 2.0;
        if n.task_done {
            cr.set_rgba(0.20, 0.72, 0.36, 1.0);
            cr.rounded_rect(bx, by, 14.0, 14.0, 3.0);
            cr.fill();
            cr.set_rgba(1.0, 1.0, 1.0, 1.0);
            cr.set_line_width(2.0);
            cr.new_path();
            cr.move_to(bx + 3.0, by + 7.5);
            cr.line_to(bx + 6.0, by + 10.5);
            cr.line_to(bx + 11.5, by + 4.0);
            cr.stroke();
        } else {
            cr.set_rgba(branch_color.r, branch_color.g, branch_color.b, 0.9);
            cr.set_line_width(1.8);
            cr.rounded_rect(bx, by, 14.0, 14.0, 3.0);
            cr.stroke();
        }
        text_x += 20.0;
    }

    if let Some(ref kw) = n.todo_keyword {
        let kw_w = (kw.len() as f64) * 7.2 + 8.0;
        let kc = if n.task_done {
            Rgba::rgb(0.22, 0.65, 0.36)
        } else {
            Rgba::rgb(0.84, 0.38, 0.24)
        };
        cr.set_rgba(kc.r, kc.g, kc.b, 0.9);
        cr.rounded_rect(text_x, cursor_y + 1.0, kw_w, 16.0, 4.0);
        cr.fill();
        if let Ok(kl) = build_rich_pango_layout(
            cr,
            kw,
            "Sans Bold 8",
            kw_w,
            Rgba::rgb(1.0, 1.0, 1.0),
            "center",
            latex_cache,
        ) {
            cr.set_rgba(1.0, 1.0, 1.0, 1.0);
            kl.update_and_show(cr, text_x, cursor_y + 2.0);
        }
        text_x += kw_w + 6.0;
    }

    if !n.text.trim().is_empty() {
        let (_, right_badge_w) = node_badge_widths(n);
        let draw_w = (inner_w - (text_x - inner_x) - right_badge_w).max(20.0);
        if let Ok(layout) = build_rich_pango_layout(
            cr,
            &n.text,
            &n.style.nodefont,
            draw_w,
            text_fg,
            &n.style.nodetextalign,
            latex_cache,
        ) {
            let (_pw, ph) = layout.visual_size();
            cr.set_rgba(text_fg.r, text_fg.g, text_fg.b, 1.0);
            layout.update_and_show(cr, text_x, cursor_y);
            cursor_y += ph + 4.0;
        }
    }

    // Optional small indicators on right of title (note / url)
    let mut ind_x = x + w - pad - 12.0;
    if !n.note.trim().is_empty() {
        cr.set_rgba(branch_color.r, branch_color.g, branch_color.b, 0.8);
        cr.rounded_rect(ind_x, y + pad + 2.0, 11.0, 11.0, 2.5);
        cr.fill();
        ind_x -= 14.0;
    }
    if n.link.is_some() {
        cr.set_rgba(0.25, 0.62, 0.95, 0.9);
        cr.arc(ind_x + 5.5, y + pad + 7.5, 4.5, 0.0, std::f64::consts::TAU);
        cr.stroke();
    }

    // 3. Optional table
    if let Some(ref tbl) = n.table {
        let total_h = draw_node_table(
            cr,
            tbl,
            inner_x,
            cursor_y,
            &n.style.nodefont,
            text_fg,
            branch_color,
            latex_cache,
        );
        cursor_y += total_h + 4.0;
    }

    // 4. Optional tags row
    if !n.tags.is_empty() {
        let mut tx = inner_x;
        for tag in &n.tags {
            let pill_w = (tag.len() as f64) * 6.5 + 10.0;
            cr.set_rgba(branch_color.r, branch_color.g, branch_color.b, 0.22);
            cr.rounded_rect(tx, cursor_y, pill_w, 15.0, 4.0);
            cr.fill();
            if let Ok(tl) = build_rich_pango_layout(
                cr,
                tag,
                "Sans 8",
                pill_w,
                text_fg,
                "center",
                latex_cache,
            ) {
                cr.set_rgba(text_fg.r, text_fg.g, text_fg.b, 0.9);
                tl.update_and_show(cr, tx, cursor_y + 1.0);
            }
            tx += pill_w + 4.0;
        }
    }

    // 5. Fold indicator circle
    if !n.children.is_empty() && n.fold {
        let fb = &n.fold_bbox;
        cr.set_rgba(branch_color.r, branch_color.g, branch_color.b, 0.95);
        cr.arc(fb.x + fb.w / 2.0, fb.y + fb.h / 2.0, fb.w / 2.0, 0.0, std::f64::consts::TAU);
        cr.fill();
        let count_str = format!("{}", n.children.len());
        let cfg = branch_color.contrast_fg();
        if let Ok(fl) = build_rich_pango_layout(cr, &count_str, "Sans Bold 8", 24.0, cfg, "center", latex_cache) {
            let (fw, fh) = fl.pixel_size();
            cr.set_rgba(cfg.r, cfg.g, cfg.b, 1.0);
            fl.update_and_show(cr, fb.x + (fb.w - fw) / 2.0, fb.y + (fb.h - fh) / 2.0);
        }
    }

    // 6. Optional Callout bubble
    if let Some(ref co) = n.callout {
        let bg = doc.theme.callout_background;
        let cfg = bg.contrast_fg();
        if let Ok(cl) = build_rich_pango_layout(cr, &co.text, &n.style.calloutfont, 220.0, cfg, "left", latex_cache) {
            let (cw, ch) = cl.pixel_size();
            let cp = co.padding.max(4.0);
            let bw = cw + 2.0 * cp;
            let bh = ch + 2.0 * cp;
            let bx = x + w / 2.0 - bw / 2.0;
            let by = y - bh - 12.0;
            cr.set_rgba(bg.r, bg.g, bg.b, 0.95);
            cr.rounded_rect(bx, by, bw, bh, 6.0);
            cr.fill();
            cr.new_path();
            cr.move_to(x + w / 2.0 - 6.0, by + bh);
            cr.line_to(x + w / 2.0, by + bh + 9.0);
            cr.line_to(x + w / 2.0 + 6.0, by + bh);
            cr.close_path();
            cr.fill();
            cr.set_rgba(cfg.r, cfg.g, cfg.b, 1.0);
            cl.update_and_show(cr, bx + cp, by + cp);
        }
    }

    // 7. Resize handle on selected node's outer edge
    if is_sel {
        let rx = if n.resizer_on_left() {
            x - 5.0
        } else {
            x + w - 5.0
        };
        let ry = y + h / 2.0 - 8.0;
        let sel_bg = doc.theme.nodesel_background;
        let sel_fg = sel_bg.contrast_fg();
        cr.set_rgba(sel_bg.r, sel_bg.g, sel_bg.b, 0.96);
        cr.rounded_rect(rx, ry, 10.0, 16.0, 3.0);
        cr.fill();
        cr.set_rgba(sel_fg.r, sel_fg.g, sel_fg.b, 0.88);
        cr.set_line_width(1.2);
        cr.rounded_rect(rx, ry, 10.0, 16.0, 3.0);
        cr.stroke();
        cr.new_path();
        cr.move_to(rx + 3.5, ry + 4.0);
        cr.line_to(rx + 3.5, ry + 12.0);
        cr.move_to(rx + 6.5, ry + 4.0);
        cr.line_to(rx + 6.5, ry + 12.0);
        cr.stroke();
    }

    cr.restore();
}

fn draw_node_recursive(
    cr: &CairoContext,
    doc: &MapDocument,
    id: i32,
    assets: &AssetCache,
    latex_cache: &LatexCache,
    view_world: Option<&Rect>,
    skip_nodes: Option<&HashSet<i32>>,
) {
    let Some(n) = doc.nodes.get(&id) else {
        return;
    };

    if let Some(vw) = view_world {
        if n.tree_bbox.w > 0.0 && !rects_intersect(&expand_rect(&n.tree_bbox, 80.0), vw) {
            return;
        }
    }

    let self_skipped = skip_nodes.map_or(false, |s| s.contains(&id));
    let node_rect = Rect {
        x: n.posx,
        y: n.posy,
        w: n.width,
        h: n.height,
    };

    if !n.fold {
        for &cid in &n.children {
            if self_skipped || skip_nodes.map_or(false, |s| s.contains(&cid)) {
                continue;
            }
            if let Some(ch) = doc.nodes.get(&cid) {
                let draw_link = match view_world {
                    None => true,
                    Some(vw) => {
                        let cbox = if ch.tree_bbox.w > 0.0 {
                            &ch.tree_bbox
                        } else {
                            &Rect {
                                x: ch.posx,
                                y: ch.posy,
                                w: ch.width,
                                h: ch.height,
                            }
                        };
                        rects_intersect(&expand_rect(&merge_rects(&node_rect, cbox), 48.0), vw)
                    }
                };
                if draw_link {
                    draw_branch_link(cr, doc, n, ch);
                }
            }
        }
    }

    if !self_skipped {
        let draw_self = match view_world {
            None => true,
            Some(vw) => rects_intersect(&expand_rect(&node_rect, 80.0), vw),
        };
        if draw_self {
            draw_single_node_only(cr, doc, id, assets, latex_cache);
        }
    }

    if !n.fold {
        for &cid in &n.children {
            draw_node_recursive(cr, doc, cid, assets, latex_cache, view_world, skip_nodes);
        }
    }
}

const MAX_SURFACE_DIM: i32 = 5120;

pub struct PanCache {
    pub surface: CairoSurface,
    pub origin_x: f64,
    pub origin_y: f64,
    pub eff_scale: f64,
    pub scale: f64,
    pub dpr: f64,
    pub logical_w: i32,
    pub logical_h: i32,
    pub scene_version: u64,
    pub transparent_bg: bool,
}

pub struct PanSurfaceInfo {
    pub logical_w: i32,
    pub logical_h: i32,
    pub cache_origin_x: f64,
    pub cache_origin_y: f64,
    pub scale: f64,
    pub scene_version: u64,
    pub actual_dpr: f64,
}

pub enum DragKind {
    Pan,
    MoveNode {
        node_id: i32,
        move_subtree: bool,
        moved_ids: HashSet<i32>,
        static_bg: CairoSurface,
        drag_fg: Option<CairoSurface>,
        fg_world_x: f64,
        fg_world_y: f64,
        fg_pad_world: f64,
        cached_side: NodeSide,
    },
    ResizeNode {
        node_id: i32,
        static_bg: CairoSurface,
        needs_final_relayout: bool,
    },
}

pub struct DragCache {
    pub kind: DragKind,
    pub w: i32,
    pub h: i32,
    pub rw: i32,
    pub rh: i32,
    pub dpr: f64,
    pub tile_size: i32,
    pub prev_dirty_px: Option<(i32, i32, i32, i32)>,
    pub undo_recorded: bool,
}

#[derive(Default)]
pub struct RenderBuffers {
    pub viewport_surface: Option<CairoSurface>,
    pub png_raw_scratch: Vec<u8>,
    pub png_idat_scratch: Vec<u8>,
    pub png_out_buf: Vec<u8>,
    pub pan_cache: Option<PanCache>,
    pub drag_cache: Option<DragCache>,
    pub last_origin_x: f64,
    pub last_origin_y: f64,
    pub last_scale: f64,
    pub last_scene_version: u64,
}

fn ensure_viewport_surface(
    slot: &mut Option<CairoSurface>,
    rw: i32,
    rh: i32,
) -> Result<&CairoSurface, String> {
    let rebuild = match slot {
        Some(s) => s.width != rw || s.height != rh,
        None => true,
    };
    if rebuild {
        *slot = Some(CairoSurface::new_argb32(rw, rh)?);
    }
    slot.as_ref().ok_or_else(|| "missing viewport surface".to_string())
}

fn paint_scene_to_surface(
    surface: &CairoSurface,
    doc: &MapDocument,
    assets: &AssetCache,
    latex_cache: &LatexCache,
    origin_x: f64,
    origin_y: f64,
    eff_scale: f64,
    skip_nodes: Option<&HashSet<i32>>,
) -> Result<(), String> {
    let cr = CairoContext::new(surface)?;
    if doc.transparent_bg {
        cr.clear();
    } else {
        let bg = doc.theme.background;
        cr.save();
        cr.set_operator_source();
        cr.set_rgba(bg.r, bg.g, bg.b, bg.a);
        cr.paint();
        cr.restore();
    }
    cr.save();
    let s = eff_scale.clamp(0.025, 16.0);
    cr.scale(s, s);
    cr.translate(-origin_x, -origin_y);
    let view_world = Rect {
        x: origin_x - 32.0 / s,
        y: origin_y - 32.0 / s,
        w: (surface.width as f64 + 64.0) / s,
        h: (surface.height as f64 + 64.0) / s,
    };
    draw_connections(&cr, doc, latex_cache, Some(&view_world), skip_nodes);
    for &rid in &doc.root_ids {
        draw_node_recursive(&cr, doc, rid, assets, latex_cache, Some(&view_world), skip_nodes);
    }
    cr.restore();
    Ok(())
}

fn pan_cache_covers(
    cache: &PanCache,
    doc: &MapDocument,
    eff_scale: f64,
    rw: i32,
    rh: i32,
) -> Option<(f64, f64)> {
    if cache.scene_version != doc.scene_version
        || cache.transparent_bg != doc.transparent_bg
        || (cache.eff_scale - eff_scale).abs() > 1e-6
    {
        return None;
    }
    let off_x = (doc.origin_x - cache.origin_x) * eff_scale;
    let off_y = (doc.origin_y - cache.origin_y) * eff_scale;
    if off_x >= 0.0
        && off_y >= 0.0
        && off_x + (rw as f64) <= cache.surface.width as f64 + 0.5
        && off_y + (rh as f64) <= cache.surface.height as f64 + 0.5
    {
        let max_x = (cache.surface.width - rw).max(0) as f64;
        let max_y = (cache.surface.height - rh).max(0) as f64;
        Some((off_x.clamp(0.0, max_x), off_y.clamp(0.0, max_y)))
    } else {
        None
    }
}

fn build_overscanned_pan_cache(
    existing: Option<PanCache>,
    doc: &MapDocument,
    assets: &AssetCache,
    latex_cache: &LatexCache,
    w: i32,
    h: i32,
    dpr: f64,
    min_pad: i32,
    max_pad: i32,
) -> Result<Option<PanCache>, String> {
    let dpr = dpr.clamp(1.0, 3.0);
    let max_log_w = (MAX_SURFACE_DIM as f64 / dpr).floor() as i32;
    let max_log_h = (MAX_SURFACE_DIM as f64 / dpr).floor() as i32;
    let pad_x = (w / 2).clamp(min_pad, max_pad).min(((max_log_w - w) / 2).max(0));
    let pad_y = (h / 2).clamp(min_pad, max_pad).min(((max_log_h - h) / 2).max(0));
    let cw = (w + 2 * pad_x).min(max_log_w).max(w);
    let ch = (h + 2 * pad_y).min(max_log_h).max(h);
    let pw = (cw as f64 * dpr).round().clamp(64.0, MAX_SURFACE_DIM as f64) as i32;
    let actual_dpr = pw as f64 / cw.max(1) as f64;
    let ph = (ch as f64 * actual_dpr).round().clamp(64.0, MAX_SURFACE_DIM as f64) as i32;
    let scale = doc.scale.clamp(0.05, 8.0);
    let eff_scale = (scale * actual_dpr).clamp(0.025, 16.0);
    let c_origin_x = doc.origin_x - (pad_x as f64) / scale;
    let c_origin_y = doc.origin_y - (pad_y as f64) / scale;

    let surface = match existing {
        Some(prev) if prev.surface.width == pw && prev.surface.height == ph => prev.surface,
        _ => CairoSurface::new_argb32(pw, ph)?,
    };
    paint_scene_to_surface(
        &surface,
        doc,
        assets,
        latex_cache,
        c_origin_x,
        c_origin_y,
        eff_scale,
        None,
    )?;
    Ok(Some(PanCache {
        surface,
        origin_x: c_origin_x,
        origin_y: c_origin_y,
        eff_scale,
        scale,
        dpr: actual_dpr,
        logical_w: cw,
        logical_h: ch,
        scene_version: doc.scene_version,
        transparent_bg: doc.transparent_bg,
    }))
}

fn build_pan_cache(
    doc: &MapDocument,
    assets: &AssetCache,
    latex_cache: &LatexCache,
    eff_scale: f64,
    rw: i32,
    rh: i32,
) -> Result<Option<PanCache>, String> {
    let pad_x = ((rw / 2).clamp(128, 256)).min((MAX_SURFACE_DIM - rw) / 2);
    let pad_y = ((rh / 2).clamp(128, 256)).min((MAX_SURFACE_DIM - rh) / 2);
    if pad_x < 64 || pad_y < 64 {
        return Ok(None);
    }
    let cw = (rw + 2 * pad_x).min(MAX_SURFACE_DIM);
    let ch = (rh + 2 * pad_y).min(MAX_SURFACE_DIM);
    let c_origin_x = doc.origin_x - (pad_x as f64) / eff_scale;
    let c_origin_y = doc.origin_y - (pad_y as f64) / eff_scale;
    let surface = CairoSurface::new_argb32(cw, ch)?;
    paint_scene_to_surface(
        &surface,
        doc,
        assets,
        latex_cache,
        c_origin_x,
        c_origin_y,
        eff_scale,
        None,
    )?;
    Ok(Some(PanCache {
        surface,
        origin_x: c_origin_x,
        origin_y: c_origin_y,
        eff_scale,
        scale: doc.scale.clamp(0.05, 8.0),
        dpr: 1.0,
        logical_w: cw,
        logical_h: ch,
        scene_version: doc.scene_version,
        transparent_bg: doc.transparent_bg,
    }))
}

fn blit_pan_surface(vp: &CairoSurface, cache: &PanCache, off_x: f64, off_y: f64) -> Result<(), String> {
    let cr = CairoContext::new(vp)?;
    cr.set_operator_source();
    cr.set_source_surface(&cache.surface, -off_x.round(), -off_y.round());
    cr.paint();
    cr.set_operator_over();
    Ok(())
}

fn collect_moved_ids(doc: &MapDocument, id: i32, move_subtree: bool, out: &mut HashSet<i32>) {
    out.insert(id);
    if !move_subtree {
        return;
    }
    if let Some(n) = doc.nodes.get(&id) {
        for &cid in &n.children {
            collect_moved_ids(doc, cid, true, out);
        }
    }
}

fn visible_subtree_bounds(
    doc: &MapDocument,
    id: i32,
    recurse: bool,
    bounds: &mut (f64, f64, f64, f64, bool),
) {
    let Some(n) = doc.nodes.get(&id) else {
        return;
    };
    bounds.0 = bounds.0.min(n.posx);
    bounds.1 = bounds.1.min(n.posy);
    bounds.2 = bounds.2.max(n.posx + n.width);
    bounds.3 = bounds.3.max(n.posy + n.height);
    if n.callout.is_some() {
        bounds.4 = true;
    }
    if recurse && !n.fold {
        for &cid in &n.children {
            visible_subtree_bounds(doc, cid, true, bounds);
        }
    }
}

fn build_drag_fg(
    doc: &MapDocument,
    assets: &AssetCache,
    latex_cache: &LatexCache,
    node_id: i32,
    move_subtree: bool,
    moved_ids: &HashSet<i32>,
    eff_scale: f64,
) -> (Option<CairoSurface>, f64, f64, f64) {
    let mut bounds = (f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY, false);
    visible_subtree_bounds(doc, node_id, move_subtree, &mut bounds);
    if !bounds.0.is_finite() {
        return (None, 0.0, 0.0, 36.0);
    }
    let pad = if bounds.4 { 130.0 } else { 36.0 };
    let fg_x0 = bounds.0 - pad;
    let fg_y0 = bounds.1 - pad;
    let fg_w = (bounds.2 - bounds.0) + 2.0 * pad;
    let fg_h = (bounds.3 - bounds.1) + 2.0 * pad;
    let px_w = (fg_w * eff_scale).ceil() as i32;
    let px_h = (fg_h * eff_scale).ceil() as i32;
    if !(1..=2048).contains(&px_w) || !(1..=2048).contains(&px_h) {
        return (None, fg_x0, fg_y0, pad);
    }
    let Ok(surf) = CairoSurface::new_argb32(px_w, px_h) else {
        return (None, fg_x0, fg_y0, pad);
    };
    let Ok(cr) = CairoContext::new(&surf) else {
        return (None, fg_x0, fg_y0, pad);
    };
    cr.clear();
    cr.save();
    cr.scale(eff_scale, eff_scale);
    cr.translate(-fg_x0, -fg_y0);
    if move_subtree {
        for (idx, conn) in doc.connections.iter().enumerate() {
            if moved_ids.contains(&conn.from_id) && moved_ids.contains(&conn.to_id) {
                draw_single_connection(&cr, doc, idx, conn, latex_cache, None);
            }
        }
        draw_node_recursive(&cr, doc, node_id, assets, latex_cache, None, None);
    } else {
        draw_single_node_only(&cr, doc, node_id, assets, latex_cache);
    }
    cr.restore();
    (Some(surf), fg_x0, fg_y0, pad)
}

fn find_root_id(doc: &MapDocument, mut id: i32) -> i32 {
    while let Some(pid) = doc.nodes.get(&id).and_then(|n| n.parent) {
        id = pid;
    }
    id
}

pub fn prepare_document_for_render(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
) {
    let mut changed = false;
    if doc.layout_dirty || doc.needs_measure || doc.dirty_measure_node.is_some() {
        let img_assets: Vec<ImageAsset> = doc.images.values().cloned().collect();
        for asset in img_assets {
            let _ = assets.ensure_asset(&asset);
        }
    }
    if doc.layout_dirty {
        doc.dirty_measure_node = None;
        relayout_document(doc, assets, latex_cache);
        changed = true;
    } else if let Some(nid) = doc.dirty_measure_node.take() {
        measure_single_node(doc, nid, assets, latex_cache, false);
        ensure_all_tree_bboxes(doc);
        update_badge_hitboxes(doc);
        changed = true;
    } else if doc.needs_measure {
        ensure_minimum_node_sizes(doc, assets, latex_cache);
        ensure_all_tree_bboxes(doc);
        update_badge_hitboxes(doc);
        changed = true;
    }
    doc.layout_dirty = false;
    doc.needs_measure = false;
    if changed {
        doc.scene_version = doc.scene_version.wrapping_add(1);
    }
}

pub fn render_viewport_png_cached_dpr<'a>(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &'a mut RenderBuffers,
    width: i32,
    height: i32,
    dpr: f64,
) -> Result<(&'a [u8], f64), String> {
    let w = width.clamp(64, 4096);
    let h = height.clamp(64, 4096);
    let dpr = dpr.clamp(1.0, 3.0);
    let pw = (w as f64 * dpr).round().clamp(64.0, MAX_SURFACE_DIM as f64) as i32;
    let actual_dpr = pw as f64 / w as f64;
    let ph = (h as f64 * actual_dpr).round().clamp(64.0, MAX_SURFACE_DIM as f64) as i32;
    doc.viewport_w = w;
    doc.viewport_h = h;

    prepare_document_for_render(doc, assets, latex_cache);

    let s = doc.scale.clamp(0.05, 8.0);
    let eff_scale = (s * actual_dpr).clamp(0.025, 16.0);
    let origin_shifted = bufs.last_scene_version == doc.scene_version
        && (bufs.last_scale - s).abs() < 1e-6
        && ((bufs.last_origin_x - doc.origin_x).abs() > 1e-3
            || (bufs.last_origin_y - doc.origin_y).abs() > 1e-3);
    bufs.last_origin_x = doc.origin_x;
    bufs.last_origin_y = doc.origin_y;
    bufs.last_scale = s;
    bufs.last_scene_version = doc.scene_version;

    if let Some(ref cache) = bufs.pan_cache {
        if let Some((off_x, off_y)) = pan_cache_covers(cache, doc, eff_scale, pw, ph) {
            let vp = ensure_viewport_surface(&mut bufs.viewport_surface, pw, ph)?;
            blit_pan_surface(vp, cache, off_x, off_y)?;
            vp.write_to_png_fast_reused_into(
                &mut bufs.png_raw_scratch,
                &mut bufs.png_idat_scratch,
                &mut bufs.png_out_buf,
            )?;
            return Ok((&bufs.png_out_buf, actual_dpr));
        }
    }

    if origin_shifted {
        if let Some(cache) = build_overscanned_pan_cache(
            bufs.pan_cache.take(),
            doc,
            assets,
            latex_cache,
            w,
            h,
            actual_dpr,
            128,
            320,
        )? {
            if let Some((off_x, off_y)) = pan_cache_covers(&cache, doc, eff_scale, pw, ph) {
                let vp = ensure_viewport_surface(&mut bufs.viewport_surface, pw, ph)?;
                blit_pan_surface(vp, &cache, off_x, off_y)?;
                bufs.pan_cache = Some(cache);
                vp.write_to_png_fast_reused_into(
                    &mut bufs.png_raw_scratch,
                    &mut bufs.png_idat_scratch,
                    &mut bufs.png_out_buf,
                )?;
                return Ok((&bufs.png_out_buf, actual_dpr));
            }
            bufs.pan_cache = Some(cache);
        }
    }

    let vp = ensure_viewport_surface(&mut bufs.viewport_surface, pw, ph)?;
    paint_scene_to_surface(vp, doc, assets, latex_cache, doc.origin_x, doc.origin_y, eff_scale, None)?;
    vp.write_to_png_fast_reused_into(
        &mut bufs.png_raw_scratch,
        &mut bufs.png_idat_scratch,
        &mut bufs.png_out_buf,
    )?;
    Ok((&bufs.png_out_buf, actual_dpr))
}

pub fn render_viewport_png_cached<'a>(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &'a mut RenderBuffers,
    width: i32,
    height: i32,
) -> Result<&'a [u8], String> {
    let (png, _) = render_viewport_png_cached_dpr(doc, assets, latex_cache, bufs, width, height, 1.0)?;
    Ok(png)
}

pub fn render_viewport_png(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    width: i32,
    height: i32,
) -> Result<Vec<u8>, String> {
    let mut bufs = RenderBuffers::default();
    let bytes = render_viewport_png_cached(doc, assets, latex_cache, &mut bufs, width, height)?;
    Ok(bytes.to_vec())
}

pub fn render_pan_surface<'a>(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &'a mut RenderBuffers,
    width: i32,
    height: i32,
    dpr: f64,
) -> Result<(&'a [u8], PanSurfaceInfo), String> {
    let w = width.clamp(64, 4096);
    let h = height.clamp(64, 4096);
    doc.viewport_w = w;
    doc.viewport_h = h;
    prepare_document_for_render(doc, assets, latex_cache);

    let prev_cache = bufs.pan_cache.take();
    let cache = build_overscanned_pan_cache(prev_cache, doc, assets, latex_cache, w, h, dpr, 256, 640)?
        .ok_or_else(|| "Failed to allocate pan cache surface".to_string())?;

    cache.surface.write_to_png_fast_reused_into(
        &mut bufs.png_raw_scratch,
        &mut bufs.png_idat_scratch,
        &mut bufs.png_out_buf,
    )?;

    let info = PanSurfaceInfo {
        logical_w: cache.logical_w,
        logical_h: cache.logical_h,
        cache_origin_x: cache.origin_x,
        cache_origin_y: cache.origin_y,
        scale: cache.scale,
        scene_version: cache.scene_version,
        actual_dpr: cache.dpr,
    };

    bufs.last_origin_x = doc.origin_x;
    bufs.last_origin_y = doc.origin_y;
    bufs.last_scale = cache.scale;
    bufs.last_scene_version = doc.scene_version;
    bufs.pan_cache = Some(cache);

    Ok((&bufs.png_out_buf, info))
}

pub fn pan_offset(
    doc: &mut MapDocument,
    bufs: &mut RenderBuffers,
    dx: f64,
    dy: f64,
) -> Option<(i32, i32)> {
    let s = doc.scale.clamp(0.05, 8.0);
    doc.origin_x += dx / s;
    doc.origin_y += dy / s;
    bufs.last_origin_x = doc.origin_x;
    bufs.last_origin_y = doc.origin_y;
    bufs.last_scale = s;
    bufs.last_scene_version = doc.scene_version;

    if doc.layout_dirty || doc.needs_measure || doc.dirty_measure_node.is_some() {
        return None;
    }

    let cache = bufs.pan_cache.as_ref()?;
    if cache.scene_version != doc.scene_version
        || cache.transparent_bg != doc.transparent_bg
        || (cache.scale - s).abs() > 1e-6
        || cache.logical_w <= 0
        || cache.logical_h <= 0
    {
        return None;
    }

    let w = doc.viewport_w.max(64);
    let h = doc.viewport_h.max(64);
    let off_x = ((doc.origin_x - cache.origin_x) * s).round() as i32;
    let off_y = ((doc.origin_y - cache.origin_y) * s).round() as i32;
    if off_x >= 0 && off_y >= 0 && off_x + w <= cache.logical_w && off_y + h <= cache.logical_h {
        Some((off_x, off_y))
    } else {
        None
    }
}

fn build_drag_kind(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &mut RenderBuffers,
    kind: &str,
    node_id: Option<i32>,
    move_subtree: bool,
    rw: i32,
    rh: i32,
    eff_scale: f64,
) -> Result<DragKind, String> {
    match kind {
        "pan" => {
            let need_rebuild = bufs
                .pan_cache
                .as_ref()
                .and_then(|c| pan_cache_covers(c, doc, eff_scale, rw, rh))
                .is_none();
            if need_rebuild {
                bufs.pan_cache = build_pan_cache(doc, assets, latex_cache, eff_scale, rw, rh)?;
            }
            Ok(DragKind::Pan)
        }
        "move" => {
            let nid = node_id
                .or(doc.selected_node)
                .ok_or_else(|| "Move drag requires node id".to_string())?;
            if !doc.nodes.contains_key(&nid) {
                return Err(format!("Unknown node id {nid}"));
            }
            let mut moved_ids = HashSet::new();
            collect_moved_ids(doc, nid, move_subtree, &mut moved_ids);
            let static_bg = CairoSurface::new_argb32(rw, rh)?;
            paint_scene_to_surface(
                &static_bg,
                doc,
                assets,
                latex_cache,
                doc.origin_x,
                doc.origin_y,
                eff_scale,
                Some(&moved_ids),
            )?;
            let (drag_fg, fg_world_x, fg_world_y, fg_pad_world) = build_drag_fg(
                doc,
                assets,
                latex_cache,
                nid,
                move_subtree,
                &moved_ids,
                eff_scale,
            );
            let cached_side = doc.nodes[&nid].side;
            Ok(DragKind::MoveNode {
                node_id: nid,
                move_subtree,
                moved_ids,
                static_bg,
                drag_fg,
                fg_world_x,
                fg_world_y,
                fg_pad_world,
                cached_side,
            })
        }
        "resize" => {
            let nid = node_id
                .or(doc.selected_node)
                .ok_or_else(|| "Resize drag requires node id".to_string())?;
            if !doc.nodes.contains_key(&nid) {
                return Err(format!("Unknown node id {nid}"));
            }
            let mut skip = HashSet::new();
            skip.insert(nid);
            let static_bg = CairoSurface::new_argb32(rw, rh)?;
            paint_scene_to_surface(
                &static_bg,
                doc,
                assets,
                latex_cache,
                doc.origin_x,
                doc.origin_y,
                eff_scale,
                Some(&skip),
            )?;
            let root_id = find_root_id(doc, nid);
            let is_manual = doc
                .nodes
                .get(&root_id)
                .map(|r| r.layout == LayoutKind::Manual)
                .unwrap_or(false);
            let needs_final_relayout = doc.source_format == SourceFormat::Org && !is_manual;
            Ok(DragKind::ResizeNode {
                node_id: nid,
                static_bg,
                needs_final_relayout,
            })
        }
        other => Err(format!("Unknown drag kind: {other}")),
    }
}

fn world_rect_to_px(
    r: &Rect,
    origin_x: f64,
    origin_y: f64,
    eff_scale: f64,
    pw: i32,
    ph: i32,
) -> Option<(i32, i32, i32, i32)> {
    let x0 = ((r.x - origin_x) * eff_scale).floor() as i32 - 6;
    let y0 = ((r.y - origin_y) * eff_scale).floor() as i32 - 6;
    let x1 = (((r.x + r.w) - origin_x) * eff_scale).ceil() as i32 + 6;
    let y1 = (((r.y + r.h) - origin_y) * eff_scale).ceil() as i32 + 6;
    let cx0 = x0.clamp(0, pw);
    let cy0 = y0.clamp(0, ph);
    let cx1 = x1.clamp(0, pw);
    let cy1 = y1.clamp(0, ph);
    if cx1 > cx0 && cy1 > cy0 {
        Some((cx0, cy0, cx1 - cx0, cy1 - cy0))
    } else {
        None
    }
}

fn merge_px_rects(
    a: Option<(i32, i32, i32, i32)>,
    b: Option<(i32, i32, i32, i32)>,
) -> Option<(i32, i32, i32, i32)> {
    match (a, b) {
        (Some((ax, ay, aw, ah)), Some((bx, by, bw, bh))) => {
            let x0 = ax.min(bx);
            let y0 = ay.min(by);
            let x1 = (ax + aw).max(bx + bw);
            let y1 = (ay + ah).max(by + bh);
            Some((x0, y0, x1 - x0, y1 - y0))
        }
        (Some(r), None) | (None, Some(r)) => Some(r),
        (None, None) => None,
    }
}

fn px_rects_intersect(
    ax: i32,
    ay: i32,
    aw: i32,
    ah: i32,
    bx: i32,
    by: i32,
    bw: i32,
    bh: i32,
) -> bool {
    ax < bx + bw && ax + aw > bx && ay < by + bh && ay + ah > by
}

fn add_connections_dirty_world(
    doc: &MapDocument,
    node_ids: &HashSet<i32>,
    exclude_internal: bool,
    dirty_world: &mut Option<Rect>,
) {
    for conn in &doc.connections {
        let from_in = node_ids.contains(&conn.from_id);
        let to_in = node_ids.contains(&conn.to_id);
        if !from_in && !to_in {
            continue;
        }
        if exclude_internal && from_in && to_in {
            continue;
        }
        let (Some(from_n), Some(to_n)) = (doc.nodes.get(&conn.from_id), doc.nodes.get(&conn.to_id)) else {
            continue;
        };
        let x1 = from_n.posx + from_n.width / 2.0;
        let y1 = from_n.posy + from_n.height / 2.0;
        let x2 = to_n.posx + to_n.width / 2.0;
        let y2 = to_n.posy + to_n.height / 2.0;
        let (cx, cy) = if conn.drag_x == 0.0 && conn.drag_y == 0.0 {
            let mx = (x1 + x2) / 2.0;
            let my = (y1 + y2) / 2.0;
            let dx = x2 - x1;
            let dy = y2 - y1;
            let dist = (dx * dx + dy * dy).sqrt().max(1.0);
            (mx - dy / dist * 40.0, my + dx / dist * 40.0)
        } else {
            (conn.drag_x, conn.drag_y)
        };
        let min_x = x1.min(x2).min(cx) - 190.0;
        let min_y = y1.min(y2).min(cy) - 140.0;
        let max_x = x1.max(x2).max(cx) + 190.0;
        let max_y = y1.max(y2).max(cy) + 140.0;
        let r = Rect {
            x: min_x,
            y: min_y,
            w: max_x - min_x,
            h: max_y - min_y,
        };
        *dirty_world = Some(match dirty_world {
            Some(prev) => merge_rects(prev, &r),
            None => r,
        });
    }
}

fn add_visible_node_bounds_world(
    doc: &MapDocument,
    id: i32,
    recurse: bool,
    dirty_world: &mut Option<Rect>,
) {
    let Some(n) = doc.nodes.get(&id) else {
        return;
    };
    let margin = if n.callout.is_some() { 160.0 } else { 36.0 };
    let r = Rect {
        x: n.posx - margin,
        y: n.posy - margin,
        w: n.width + 2.0 * margin,
        h: n.height + 2.0 * margin,
    };
    *dirty_world = Some(match dirty_world {
        Some(prev) => merge_rects(prev, &r),
        None => r,
    });
    if recurse && !n.fold {
        for &cid in &n.children {
            add_visible_node_bounds_world(doc, cid, true, dirty_world);
        }
    }
}

fn push_world_rect(slot: &mut Option<Rect>, r: Rect) {
    *slot = Some(match slot {
        Some(prev) => merge_rects(prev, &r),
        None => r,
    });
}

fn compute_drag_dirty_px(
    doc: &MapDocument,
    kind: &DragKind,
    eff_scale: f64,
    pw: i32,
    ph: i32,
) -> Option<(i32, i32, i32, i32)> {
    let mut dirty_world: Option<Rect> = None;

    match kind {
        DragKind::Pan => return Some((0, 0, pw, ph)),
        DragKind::MoveNode {
            node_id,
            move_subtree,
            moved_ids,
            drag_fg,
            fg_world_x,
            fg_world_y,
            ..
        } => {
            if let Some(ref fg) = drag_fg {
                push_world_rect(
                    &mut dirty_world,
                    Rect {
                        x: *fg_world_x - 2.0 / eff_scale,
                        y: *fg_world_y - 2.0 / eff_scale,
                        w: fg.width as f64 / eff_scale + 4.0 / eff_scale,
                        h: fg.height as f64 / eff_scale + 4.0 / eff_scale,
                    },
                );
            }
            add_visible_node_bounds_world(doc, *node_id, *move_subtree, &mut dirty_world);
            if let Some(n) = doc.nodes.get(node_id) {
                let n_rect = Rect {
                    x: n.posx,
                    y: n.posy,
                    w: n.width,
                    h: n.height,
                };
                if let Some(pid) = n.parent {
                    if let Some(p) = doc.nodes.get(&pid) {
                        if !p.fold {
                            let p_rect = Rect {
                                x: p.posx,
                                y: p.posy,
                                w: p.width,
                                h: p.height,
                            };
                            push_world_rect(
                                &mut dirty_world,
                                expand_rect(&merge_rects(&p_rect, &n_rect), 40.0),
                            );
                        }
                    }
                }
                if !*move_subtree && !n.fold {
                    for &cid in &n.children {
                        if let Some(ch) = doc.nodes.get(&cid) {
                            let ch_rect = Rect {
                                x: ch.posx,
                                y: ch.posy,
                                w: ch.width,
                                h: ch.height,
                            };
                            push_world_rect(
                                &mut dirty_world,
                                expand_rect(&merge_rects(&n_rect, &ch_rect), 40.0),
                            );
                        }
                    }
                }
            }
            add_connections_dirty_world(
                doc,
                moved_ids,
                drag_fg.is_some() && *move_subtree,
                &mut dirty_world,
            );
        }
        DragKind::ResizeNode { node_id, .. } => {
            add_visible_node_bounds_world(doc, *node_id, false, &mut dirty_world);
            if let Some(n) = doc.nodes.get(node_id) {
                let n_rect = Rect {
                    x: n.posx,
                    y: n.posy,
                    w: n.width,
                    h: n.height,
                };
                if let Some(pid) = n.parent {
                    if let Some(p) = doc.nodes.get(&pid) {
                        if !p.fold {
                            let p_rect = Rect {
                                x: p.posx,
                                y: p.posy,
                                w: p.width,
                                h: p.height,
                            };
                            push_world_rect(
                                &mut dirty_world,
                                expand_rect(&merge_rects(&p_rect, &n_rect), 40.0),
                            );
                        }
                    }
                }
                if !n.fold {
                    for &cid in &n.children {
                        if let Some(ch) = doc.nodes.get(&cid) {
                            let ch_rect = Rect {
                                x: ch.posx,
                                y: ch.posy,
                                w: ch.width,
                                h: ch.height,
                            };
                            push_world_rect(
                                &mut dirty_world,
                                expand_rect(&merge_rects(&n_rect, &ch_rect), 40.0),
                            );
                        }
                    }
                }
            }
            let mut only_nid = HashSet::new();
            only_nid.insert(*node_id);
            add_connections_dirty_world(doc, &only_nid, false, &mut dirty_world);
        }
    }

    dirty_world.and_then(|r| world_rect_to_px(&r, doc.origin_x, doc.origin_y, eff_scale, pw, ph))
}

fn apply_move_drag_delta(
    doc: &mut MapDocument,
    assets: &AssetCache,
    latex_cache: &LatexCache,
    undo_recorded: &mut bool,
    nid: i32,
    sub: bool,
    moved_ids: &HashSet<i32>,
    drag_fg: &mut Option<CairoSurface>,
    fg_world_x: &mut f64,
    fg_world_y: &mut f64,
    cached_side: &mut NodeSide,
    dx: f64,
    dy: f64,
    eff_scale: f64,
) {
    if dx == 0.0 && dy == 0.0 {
        return;
    }
    if !*undo_recorded {
        doc.push_undo();
        *undo_recorded = true;
    }
    let root_id = find_root_id(doc, nid);
    if let Some(r) = doc.nodes.get_mut(&root_id) {
        r.layout = LayoutKind::Manual;
    }
    let s = doc.scale.max(0.05);
    let wx = dx / s;
    let wy = dy / s;
    if sub {
        shift_subtree(doc, nid, wx, wy);
    } else if let Some(n) = doc.nodes.get_mut(&nid) {
        n.posx += wx;
        n.posy += wy;
        if n.fold_bbox.w > 0.0 || n.fold_bbox.h > 0.0 {
            n.fold_bbox.x += wx;
            n.fold_bbox.y += wy;
        }
        if n.task_bbox.w > 0.0 || n.task_bbox.h > 0.0 {
            n.task_bbox.x += wx;
            n.task_bbox.y += wy;
        }
        if n.resizer_bbox.w > 0.0 || n.resizer_bbox.h > 0.0 {
            n.resizer_bbox.x += wx;
            n.resizer_bbox.y += wy;
        }
    }
    *fg_world_x += wx;
    *fg_world_y += wy;
    if let Some(pid) = doc.nodes.get(&nid).and_then(|n| n.parent) {
        if let (Some(n), Some(p)) = (doc.nodes.get(&nid), doc.nodes.get(&pid)) {
            let child_cx = n.posx + n.width / 2.0;
            let parent_cx = p.posx + p.width / 2.0;
            let new_side = if child_cx < parent_cx {
                NodeSide::Left
            } else {
                NodeSide::Right
            };
            if let Some(nm) = doc.nodes.get_mut(&nid) {
                if nm.side != new_side {
                    nm.side = new_side;
                    update_single_badge_hitbox(nm);
                }
            }
        }
    }
    doc.dirty = true;
    doc.scene_version = doc.scene_version.wrapping_add(1);

    let cur_side = doc.nodes.get(&nid).map(|n| n.side).unwrap_or(*cached_side);
    if drag_fg.is_some() && cur_side != *cached_side {
        *cached_side = cur_side;
        let (new_fg, nx, ny, _) =
            build_drag_fg(doc, assets, latex_cache, nid, sub, moved_ids, eff_scale);
        *drag_fg = new_fg;
        *fg_world_x = nx;
        *fg_world_y = ny;
    }
}

fn apply_resize_drag_width(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    undo_recorded: &mut bool,
    nid: i32,
    width: f64,
) {
    let new_outer = width.clamp(68.0, 1800.0);
    if !doc.nodes.contains_key(&nid) {
        return;
    }
    if !*undo_recorded {
        doc.push_undo();
        *undo_recorded = true;
    }
    let pad = doc
        .nodes
        .get(&nid)
        .map(|n| n.style.nodepadding.max(4.0))
        .unwrap_or(6.0);
    let inner_w = (new_outer - 2.0 * pad).max(48.0);
    if let Some(n) = doc.nodes.get_mut(&nid) {
        n.maxwidth = inner_w;
        n.style.nodewidth = inner_w;
        n.custom_width = Some(inner_w);
        if let Some(ref mut img) = n.image {
            img.size = inner_w;
        }
    }
    measure_single_node(doc, nid, assets, latex_cache, false);
    if let Some(n) = doc.nodes.get_mut(&nid) {
        update_single_badge_hitbox(n);
    }
    doc.dirty = true;
    doc.scene_version = doc.scene_version.wrapping_add(1);
}

fn composite_drag_foreground(
    vp: &CairoSurface,
    doc: &MapDocument,
    assets: &AssetCache,
    latex_cache: &LatexCache,
    kind: &DragKind,
    eff_scale: f64,
    rw: i32,
    rh: i32,
    clip_px: Option<(i32, i32, i32, i32)>,
) -> Result<(), String> {
    let cr = CairoContext::new(vp)?;
    if let Some((cx, cy, cw, ch)) = clip_px {
        cr.save();
        cr.rectangle(cx as f64, cy as f64, cw as f64, ch as f64);
        cr.clip();
    }
    match kind {
        DragKind::Pan => {}
        DragKind::MoveNode {
            node_id,
            move_subtree,
            moved_ids,
            static_bg,
            drag_fg,
            fg_world_x,
            fg_world_y,
            ..
        } => {
            let nid = *node_id;
            let sub = *move_subtree;
            cr.set_operator_source();
            cr.set_source_surface(static_bg, 0.0, 0.0);
            cr.paint();
            cr.set_operator_over();

            cr.save();
            cr.scale(eff_scale, eff_scale);
            cr.translate(-doc.origin_x, -doc.origin_y);
            let view_world = Rect {
                x: doc.origin_x - 32.0 / eff_scale,
                y: doc.origin_y - 32.0 / eff_scale,
                w: (rw as f64 + 64.0) / eff_scale,
                h: (rh as f64 + 64.0) / eff_scale,
            };
            draw_connections_for_nodes(
                &cr,
                doc,
                latex_cache,
                moved_ids,
                drag_fg.is_some() && sub,
                Some(&view_world),
            );
            if let Some(n) = doc.nodes.get(&nid) {
                if let Some(pid) = n.parent {
                    if let Some(p) = doc.nodes.get(&pid) {
                        if !p.fold {
                            draw_branch_link(&cr, doc, p, n);
                        }
                    }
                }
                if !sub && !n.fold {
                    for &cid in &n.children {
                        if let Some(ch) = doc.nodes.get(&cid) {
                            draw_branch_link(&cr, doc, n, ch);
                        }
                    }
                }
            }
            if drag_fg.is_none() {
                if sub {
                    draw_node_recursive(
                        &cr,
                        doc,
                        nid,
                        assets,
                        latex_cache,
                        Some(&view_world),
                        None,
                    );
                } else {
                    draw_single_node_only(&cr, doc, nid, assets, latex_cache);
                }
            }
            cr.restore();

            if let Some(ref fg) = drag_fg {
                let fg_px_x = ((*fg_world_x - doc.origin_x) * eff_scale).round();
                let fg_px_y = ((*fg_world_y - doc.origin_y) * eff_scale).round();
                cr.set_source_surface(fg, fg_px_x, fg_px_y);
                cr.paint();
            }
        }
        DragKind::ResizeNode {
            node_id, static_bg, ..
        } => {
            let nid = *node_id;
            cr.set_operator_source();
            cr.set_source_surface(static_bg, 0.0, 0.0);
            cr.paint();
            cr.set_operator_over();

            cr.save();
            cr.scale(eff_scale, eff_scale);
            cr.translate(-doc.origin_x, -doc.origin_y);
            let view_world = Rect {
                x: doc.origin_x - 32.0 / eff_scale,
                y: doc.origin_y - 32.0 / eff_scale,
                w: (rw as f64 + 64.0) / eff_scale,
                h: (rh as f64 + 64.0) / eff_scale,
            };
            let mut only_nid = HashSet::new();
            only_nid.insert(nid);
            draw_connections_for_nodes(&cr, doc, latex_cache, &only_nid, false, Some(&view_world));
            if let Some(n) = doc.nodes.get(&nid) {
                if let Some(pid) = n.parent {
                    if let Some(p) = doc.nodes.get(&pid) {
                        if !p.fold {
                            draw_branch_link(&cr, doc, p, n);
                        }
                    }
                }
                if !n.fold {
                    for &cid in &n.children {
                        if let Some(ch) = doc.nodes.get(&cid) {
                            draw_branch_link(&cr, doc, n, ch);
                        }
                    }
                }
            }
            draw_single_node_only(&cr, doc, nid, assets, latex_cache);
            cr.restore();
        }
    }
    if clip_px.is_some() {
        cr.restore();
    }
    Ok(())
}

pub fn drag_begin(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &mut RenderBuffers,
    kind: &str,
    node_id: Option<i32>,
    move_subtree: bool,
    w: i32,
    h: i32,
    rw: i32,
    rh: i32,
) -> Result<(), String> {
    let w = w.clamp(64, 4096);
    let h = h.clamp(64, 4096);
    let rw = rw.clamp(64, MAX_SURFACE_DIM);
    let rh = rh.clamp(64, MAX_SURFACE_DIM);
    doc.viewport_w = w;
    doc.viewport_h = h;

    prepare_document_for_render(doc, assets, latex_cache);
    let eff_scale = (doc.scale.clamp(0.05, 8.0) * (rw as f64 / w as f64)).clamp(0.025, 16.0);
    let drag_kind = build_drag_kind(
        doc,
        assets,
        latex_cache,
        bufs,
        kind,
        node_id,
        move_subtree,
        rw,
        rh,
        eff_scale,
    )?;

    bufs.drag_cache = Some(DragCache {
        kind: drag_kind,
        w,
        h,
        rw,
        rh,
        dpr: rw as f64 / w as f64,
        tile_size: 256,
        prev_dirty_px: None,
        undo_recorded: false,
    });
    Ok(())
}

pub fn drag_begin_tiled(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &mut RenderBuffers,
    kind: &str,
    node_id: Option<i32>,
    move_subtree: bool,
    w: i32,
    h: i32,
    dpr: f64,
    tile_size: i32,
) -> Result<(), String> {
    let w = w.clamp(64, 4096);
    let h = h.clamp(64, 4096);
    let dpr = dpr.clamp(1.0, 3.0);
    let tile_size = tile_size.clamp(64, 1024);
    let pw = (w as f64 * dpr).round().clamp(64.0, MAX_SURFACE_DIM as f64) as i32;
    let actual_dpr = pw as f64 / w as f64;
    let ph = (h as f64 * actual_dpr).round().clamp(64.0, MAX_SURFACE_DIM as f64) as i32;
    doc.viewport_w = w;
    doc.viewport_h = h;

    prepare_document_for_render(doc, assets, latex_cache);
    let eff_scale = (doc.scale.clamp(0.05, 8.0) * actual_dpr).clamp(0.025, 16.0);
    let drag_kind = build_drag_kind(
        doc,
        assets,
        latex_cache,
        bufs,
        kind,
        node_id,
        move_subtree,
        pw,
        ph,
        eff_scale,
    )?;

    let vp = ensure_viewport_surface(&mut bufs.viewport_surface, pw, ph)?;
    composite_drag_foreground(vp, doc, assets, latex_cache, &drag_kind, eff_scale, pw, ph, None)?;
    let prev_dirty_px = compute_drag_dirty_px(doc, &drag_kind, eff_scale, pw, ph);

    bufs.drag_cache = Some(DragCache {
        kind: drag_kind,
        w,
        h,
        rw: pw,
        rh: ph,
        dpr: actual_dpr,
        tile_size,
        prev_dirty_px,
        undo_recorded: false,
    });
    Ok(())
}

pub fn drag_step<'a>(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &'a mut RenderBuffers,
    dx: f64,
    dy: f64,
    width: f64,
    w: i32,
    h: i32,
    rw: i32,
    rh: i32,
) -> Result<&'a [u8], String> {
    let w = w.clamp(64, 4096);
    let h = h.clamp(64, 4096);
    let rw = rw.clamp(64, MAX_SURFACE_DIM);
    let rh = rh.clamp(64, MAX_SURFACE_DIM);
    doc.viewport_w = w;
    doc.viewport_h = h;

    let eff_scale = (doc.scale.clamp(0.05, 8.0) * (rw as f64 / w as f64)).clamp(0.025, 16.0);
    let mut cache = bufs
        .drag_cache
        .take()
        .ok_or_else(|| "No active drag session".to_string())?;
    cache.w = w;
    cache.h = h;
    cache.rw = rw;
    cache.rh = rh;

    let res: Result<(), String> = (|| {
        match &mut cache.kind {
            DragKind::Pan => {
                let s = doc.scale.max(0.1);
                doc.origin_x += dx / s;
                doc.origin_y += dy / s;
                let cover = bufs
                    .pan_cache
                    .as_ref()
                    .and_then(|c| pan_cache_covers(c, doc, eff_scale, rw, rh));
                if let Some((off_x, off_y)) = cover {
                    if let Some(ref pan) = bufs.pan_cache {
                        let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
                        blit_pan_surface(vp, pan, off_x, off_y)?;
                    }
                } else {
                    bufs.pan_cache = build_pan_cache(doc, assets, latex_cache, eff_scale, rw, rh)?;
                    let cover2 = bufs
                        .pan_cache
                        .as_ref()
                        .and_then(|c| pan_cache_covers(c, doc, eff_scale, rw, rh));
                    let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
                    if let (Some(ref pan), Some((off_x, off_y))) = (&bufs.pan_cache, cover2) {
                        blit_pan_surface(vp, pan, off_x, off_y)?;
                    } else {
                        paint_scene_to_surface(
                            vp,
                            doc,
                            assets,
                            latex_cache,
                            doc.origin_x,
                            doc.origin_y,
                            eff_scale,
                            None,
                        )?;
                    }
                }
            }
            DragKind::MoveNode {
                node_id,
                move_subtree,
                moved_ids,
                static_bg,
                drag_fg,
                fg_world_x,
                fg_world_y,
                fg_pad_world: _,
                cached_side,
            } => {
                let nid = *node_id;
                let sub = *move_subtree;
                apply_move_drag_delta(
                    doc,
                    assets,
                    latex_cache,
                    &mut cache.undo_recorded,
                    nid,
                    sub,
                    moved_ids,
                    drag_fg,
                    fg_world_x,
                    fg_world_y,
                    cached_side,
                    dx,
                    dy,
                    eff_scale,
                );
                if static_bg.width != rw || static_bg.height != rh {
                    *static_bg = CairoSurface::new_argb32(rw, rh)?;
                    paint_scene_to_surface(
                        static_bg,
                        doc,
                        assets,
                        latex_cache,
                        doc.origin_x,
                        doc.origin_y,
                        eff_scale,
                        Some(moved_ids),
                    )?;
                }
                let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
                composite_drag_foreground(vp, doc, assets, latex_cache, &cache.kind, eff_scale, rw, rh, None)?;
            }
            DragKind::ResizeNode {
                node_id,
                static_bg,
                needs_final_relayout: _,
            } => {
                let nid = *node_id;
                apply_resize_drag_width(
                    doc,
                    assets,
                    latex_cache,
                    &mut cache.undo_recorded,
                    nid,
                    width,
                );
                if static_bg.width != rw || static_bg.height != rh {
                    let mut skip = HashSet::new();
                    skip.insert(nid);
                    *static_bg = CairoSurface::new_argb32(rw, rh)?;
                    paint_scene_to_surface(
                        static_bg,
                        doc,
                        assets,
                        latex_cache,
                        doc.origin_x,
                        doc.origin_y,
                        eff_scale,
                        Some(&skip),
                    )?;
                }
                let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
                composite_drag_foreground(vp, doc, assets, latex_cache, &cache.kind, eff_scale, rw, rh, None)?;
            }
        }
        let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
        vp.write_to_png_fast_reused_into(
            &mut bufs.png_raw_scratch,
            &mut bufs.png_idat_scratch,
            &mut bufs.png_out_buf,
        )
    })();

    bufs.drag_cache = Some(cache);
    res?;
    Ok(&bufs.png_out_buf)
}

pub fn drag_step_tiles(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &mut RenderBuffers,
    dx: f64,
    dy: f64,
    width: f64,
    w: i32,
    h: i32,
    dpr: f64,
    tile_size: i32,
) -> Result<Vec<(i32, i32, Vec<u8>)>, String> {
    let w = w.clamp(64, 4096);
    let h = h.clamp(64, 4096);
    let dpr = dpr.clamp(1.0, 3.0);
    let tile_size = tile_size.clamp(64, 1024);
    let pw = (w as f64 * dpr).round().clamp(64.0, MAX_SURFACE_DIM as f64) as i32;
    let actual_dpr = pw as f64 / w as f64;
    let ph = (h as f64 * actual_dpr).round().clamp(64.0, MAX_SURFACE_DIM as f64) as i32;
    doc.viewport_w = w;
    doc.viewport_h = h;

    let eff_scale = (doc.scale.clamp(0.05, 8.0) * actual_dpr).clamp(0.025, 16.0);
    let mut cache = bufs
        .drag_cache
        .take()
        .ok_or_else(|| "No active drag session".to_string())?;
    let size_changed = cache.rw != pw || cache.rh != ph;
    cache.w = w;
    cache.h = h;
    cache.rw = pw;
    cache.rh = ph;
    cache.dpr = actual_dpr;
    cache.tile_size = tile_size;

    let res: Result<Vec<(i32, i32, Vec<u8>)>, String> = (|| {
        match &mut cache.kind {
            DragKind::Pan => {
                return Err("drag_step_tiles only supports move and resize drags".to_string());
            }
            DragKind::MoveNode {
                node_id,
                move_subtree,
                moved_ids,
                static_bg,
                drag_fg,
                fg_world_x,
                fg_world_y,
                fg_pad_world: _,
                cached_side,
            } => {
                let nid = *node_id;
                let sub = *move_subtree;
                apply_move_drag_delta(
                    doc,
                    assets,
                    latex_cache,
                    &mut cache.undo_recorded,
                    nid,
                    sub,
                    moved_ids,
                    drag_fg,
                    fg_world_x,
                    fg_world_y,
                    cached_side,
                    dx,
                    dy,
                    eff_scale,
                );
                if static_bg.width != pw || static_bg.height != ph {
                    *static_bg = CairoSurface::new_argb32(pw, ph)?;
                    paint_scene_to_surface(
                        static_bg,
                        doc,
                        assets,
                        latex_cache,
                        doc.origin_x,
                        doc.origin_y,
                        eff_scale,
                        Some(moved_ids),
                    )?;
                }
            }
            DragKind::ResizeNode {
                node_id,
                static_bg,
                needs_final_relayout: _,
            } => {
                let nid = *node_id;
                apply_resize_drag_width(
                    doc,
                    assets,
                    latex_cache,
                    &mut cache.undo_recorded,
                    nid,
                    width,
                );
                if static_bg.width != pw || static_bg.height != ph {
                    let mut skip = HashSet::new();
                    skip.insert(nid);
                    *static_bg = CairoSurface::new_argb32(pw, ph)?;
                    paint_scene_to_surface(
                        static_bg,
                        doc,
                        assets,
                        latex_cache,
                        doc.origin_x,
                        doc.origin_y,
                        eff_scale,
                        Some(&skip),
                    )?;
                }
            }
        }

        let curr_dirty_px = compute_drag_dirty_px(doc, &cache.kind, eff_scale, pw, ph);
        let dirty_union = if size_changed {
            Some((0, 0, pw, ph))
        } else {
            merge_px_rects(cache.prev_dirty_px, curr_dirty_px)
        };
        cache.prev_dirty_px = curr_dirty_px;

        let Some((ux, uy, uw, uh)) = dirty_union else {
            return Ok(Vec::new());
        };

        let vp = ensure_viewport_surface(&mut bufs.viewport_surface, pw, ph)?;
        composite_drag_foreground(
            vp,
            doc,
            assets,
            latex_cache,
            &cache.kind,
            eff_scale,
            pw,
            ph,
            if size_changed { None } else { Some((ux, uy, uw, uh)) },
        )?;

        let cols = (w + tile_size - 1) / tile_size;
        let rows = (h + tile_size - 1) / tile_size;
        let mut tiles = Vec::new();
        for r in 0..rows {
            let ty0 = r * tile_size;
            let ty1 = ((r + 1) * tile_size).min(h);
            let py0 = (ty0 as f64 * actual_dpr).round() as i32;
            let py1 = if r + 1 == rows {
                ph
            } else {
                (ty1 as f64 * actual_dpr).round() as i32
            };
            let rh_t = (py1 - py0).max(1);
            for c in 0..cols {
                let tx0 = c * tile_size;
                let tx1 = ((c + 1) * tile_size).min(w);
                let px0 = (tx0 as f64 * actual_dpr).round() as i32;
                let px1 = if c + 1 == cols {
                    pw
                } else {
                    (tx1 as f64 * actual_dpr).round() as i32
                };
                let rw_t = (px1 - px0).max(1);
                if px_rects_intersect(px0, py0, rw_t, rh_t, ux, uy, uw, uh) {
                    vp.write_rect_to_png_stored_into(
                        px0,
                        py0,
                        rw_t,
                        rh_t,
                        &mut bufs.png_raw_scratch,
                        &mut bufs.png_idat_scratch,
                        &mut bufs.png_out_buf,
                    )?;
                    tiles.push((c, r, bufs.png_out_buf.clone()));
                }
            }
        }
        Ok(tiles)
    })();

    bufs.drag_cache = Some(cache);
    res
}

pub fn drag_end(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &mut RenderBuffers,
) {
    let Some(cache) = bufs.drag_cache.take() else {
        return;
    };
    match cache.kind {
        DragKind::Pan => {}
        DragKind::MoveNode { .. } => {
            if cache.undo_recorded {
                bufs.pan_cache = None;
                ensure_all_tree_bboxes(doc);
                update_badge_hitboxes(doc);
            }
        }
        DragKind::ResizeNode {
            needs_final_relayout,
            ..
        } => {
            if cache.undo_recorded {
                bufs.pan_cache = None;
                if needs_final_relayout {
                    doc.layout_dirty = true;
                    prepare_document_for_render(doc, assets, latex_cache);
                } else {
                    ensure_all_tree_bboxes(doc);
                    update_badge_hitboxes(doc);
                }
            }
        }
    }
}

pub fn pan_fast<'a>(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &'a mut RenderBuffers,
    dx: f64,
    dy: f64,
    w: i32,
    h: i32,
    rw: i32,
    rh: i32,
) -> Result<&'a [u8], String> {
    let w = w.clamp(64, 4096);
    let h = h.clamp(64, 4096);
    let rw = rw.clamp(64, 4096);
    let rh = rh.clamp(64, 4096);
    doc.viewport_w = w;
    doc.viewport_h = h;

    if doc.layout_dirty || doc.needs_measure || doc.dirty_measure_node.is_some() {
        prepare_document_for_render(doc, assets, latex_cache);
    }

    let s = doc.scale.max(0.1);
    doc.origin_x += dx / s;
    doc.origin_y += dy / s;
    let eff_scale = (doc.scale.clamp(0.05, 8.0) * (rw as f64 / w as f64)).clamp(0.025, 8.0);

    let cover = bufs
        .pan_cache
        .as_ref()
        .and_then(|c| pan_cache_covers(c, doc, eff_scale, rw, rh));
    if let Some((off_x, off_y)) = cover {
        if let Some(ref pan) = bufs.pan_cache {
            let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
            blit_pan_surface(vp, pan, off_x, off_y)?;
        }
    } else {
        bufs.pan_cache = build_pan_cache(doc, assets, latex_cache, eff_scale, rw, rh)?;
        let cover2 = bufs
            .pan_cache
            .as_ref()
            .and_then(|c| pan_cache_covers(c, doc, eff_scale, rw, rh));
        let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
        if let (Some(ref pan), Some((off_x, off_y))) = (&bufs.pan_cache, cover2) {
            blit_pan_surface(vp, pan, off_x, off_y)?;
        } else {
            paint_scene_to_surface(
                vp,
                doc,
                assets,
                latex_cache,
                doc.origin_x,
                doc.origin_y,
                eff_scale,
                None,
            )?;
        }
    }

    bufs.last_origin_x = doc.origin_x;
    bufs.last_origin_y = doc.origin_y;
    bufs.last_scale = doc.scale.clamp(0.05, 8.0);
    bufs.last_scene_version = doc.scene_version;

    let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
    vp.write_to_png_fast_reused_into(
        &mut bufs.png_raw_scratch,
        &mut bufs.png_idat_scratch,
        &mut bufs.png_out_buf,
    )?;
    Ok(&bufs.png_out_buf)
}

pub fn zoom_fast<'a>(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    bufs: &'a mut RenderBuffers,
    factor: f64,
    anchor_x: Option<f64>,
    anchor_y: Option<f64>,
    w: i32,
    h: i32,
    rw: i32,
    rh: i32,
) -> Result<&'a [u8], String> {
    let w = w.clamp(64, 4096);
    let h = h.clamp(64, 4096);
    let rw = rw.clamp(64, MAX_SURFACE_DIM);
    let rh = rh.clamp(64, MAX_SURFACE_DIM);
    doc.viewport_w = w;
    doc.viewport_h = h;

    if doc.layout_dirty || doc.needs_measure || doc.dirty_measure_node.is_some() {
        prepare_document_for_render(doc, assets, latex_cache);
    }

    let old = doc.scale.max(0.05);
    let new_scale = (old * factor).clamp(0.15, 4.0);
    let vw = w as f64;
    let vh = h as f64;
    let ax = anchor_x.unwrap_or(vw / 2.0).clamp(0.0, vw);
    let ay = anchor_y.unwrap_or(vh / 2.0).clamp(0.0, vh);
    let wx = doc.origin_x + ax / old;
    let wy = doc.origin_y + ay / old;
    doc.scale = new_scale;
    doc.origin_x = wx - ax / new_scale;
    doc.origin_y = wy - ay / new_scale;
    doc.scene_version = doc.scene_version.wrapping_add(1);

    let eff_scale = (doc.scale.clamp(0.05, 8.0) * (rw as f64 / w as f64)).clamp(0.025, 16.0);
    let vp = ensure_viewport_surface(&mut bufs.viewport_surface, rw, rh)?;
    paint_scene_to_surface(
        vp,
        doc,
        assets,
        latex_cache,
        doc.origin_x,
        doc.origin_y,
        eff_scale,
        None,
    )?;

    bufs.last_origin_x = doc.origin_x;
    bufs.last_origin_y = doc.origin_y;
    bufs.last_scale = doc.scale.clamp(0.05, 8.0);
    bufs.last_scene_version = doc.scene_version;

    vp.write_to_png_fast_reused_into(
        &mut bufs.png_raw_scratch,
        &mut bufs.png_idat_scratch,
        &mut bufs.png_out_buf,
    )?;
    Ok(&bufs.png_out_buf)
}

pub fn render_full_map_png(
    doc: &mut MapDocument,
    assets: &mut AssetCache,
    latex_cache: &LatexCache,
    max_dim: i32,
) -> Result<Vec<u8>, String> {
    prepare_document_for_render(doc, assets, latex_cache);
    let b = document_bounds(doc);
    let max_d = max_dim.clamp(200, 4096) as f64;
    let scale = (max_d / b.w.max(b.h).max(1.0)).min(1.5).max(0.15);
    let w = (b.w * scale).ceil().clamp(120.0, max_d) as i32;
    let h = (b.h * scale).ceil().clamp(120.0, max_d) as i32;

    let surface = CairoSurface::new_argb32(w, h)?;
    let cr = CairoContext::new(&surface)?;
    if doc.transparent_bg {
        cr.clear();
    } else {
        let bg = doc.theme.background;
        cr.set_rgba(bg.r, bg.g, bg.b, bg.a);
        cr.paint();
    }
    cr.save();
    cr.scale(scale, scale);
    cr.translate(-b.x, -b.y);
    draw_connections(&cr, doc, latex_cache, None, None);
    for &rid in &doc.root_ids {
        draw_node_recursive(&cr, doc, rid, assets, latex_cache, None, None);
    }
    cr.restore();
    surface.write_to_png()
}
