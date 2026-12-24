// RD远控 - HarmonyOS 远程桌面客户端
// Copyright (C) 2026 wenbin
// SPDX-License-Identifier: AGPL-3.0
//! Turning one decoded NV12 picture into the pixels of a surface buffer.
//!
//! Kept apart from `surface.rs`, which owns the window and the render thread, because this is the
//! one part of the video path that is pure arithmetic: given a picture and a destination rectangle
//! it writes bytes, and nothing else. That makes it testable without a device -- see the tests at
//! the bottom, which run on a host with `rustc --test`.
//!
//! ### Why the conversion happens here
//!
//! It used to happen in the decoder, at the picture's own size, and the result was then copied
//! twice more before reaching the surface. Measured on a desktop CPU with the real 2560x1440
//! geometry, that conversion alone cost 33-46ms per frame -- more than the 33ms a 30fps stream
//! allows -- and the two full-size copies added ~30MB of traffic per frame on top. A phone does not
//! do it faster.
//!
//! What the surface actually shows is far fewer pixels than the picture has: a 2560x1440 desktop
//! fitted into a 1276x718 area is 0.92M pixels, not 3.7M. So the picture is kept as NV12 (a plain
//! copy, no arithmetic) all the way to the render thread, and converted only where it lands, at the
//! size it lands. Same output, a quarter of the work, and no intermediate to copy.
//!
//! ### Colour
//!
//! BT.601 limited range in fixed point, matching what the other platforms in this codebase produce
//! and what the decoder produced before this move. The bytes come out R, G, B, A because the
//! surface is `RGBA_8888` and `src/client.rs` names this platform's format `ABGR` -- see the note
//! in `libs/scrap/src/common/ohos.rs`.

/// Where the picture lands in the surface buffer, and which part of the picture that is.
///
/// Every field is in whole pixels and already clipped to the buffer: `dst_x`/`dst_y` are where the
/// visible part of the picture starts, `span_w`/`span_h` how much of it is visible, and
/// `src_x`/`src_y` the picture pixel that the first visible surface pixel shows. `view_w`/`view_h`
/// are the picture's size after scaling, which is what the sampling ratio is taken from -- it is
/// not `span_w`/`span_h` whenever the picture is partly outside the surface.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ViewRect {
    pub dst_x: usize,
    pub dst_y: usize,
    pub span_w: usize,
    pub span_h: usize,
    pub src_x: usize,
    pub src_y: usize,
    pub view_w: usize,
    pub view_h: usize,
}

impl ViewRect {
    /// Work out where a picture lands in a surface buffer of `dst_w` by `dst_h` pixels.
    ///
    /// `scale` is how many surface pixels one picture pixel covers; it comes from the display mode
    /// (fit, fill, one-to-one, or the user's own zoom). The picture is centred, and what falls
    /// outside the buffer is cropped rather than squeezed -- which is what makes fill and
    /// one-to-one work.
    pub fn new(
        src_w: usize,
        src_h: usize,
        dst_w: usize,
        dst_h: usize,
        scale: f64,
    ) -> Option<ViewRect> {
        Self::new_with_pan(src_w, src_h, dst_w, dst_h, scale, 0, 0)
    }

    /// Like [`ViewRect::new`], but shifts the visible window over the picture by `(pan_x, pan_y)`
    /// surface pixels. Positive values move the window right/down, i.e. show more of the picture
    /// on the left/top. The window is clamped so that no blank margin can be exposed: a desktop
    /// larger than the surface stops at its own edges, and one smaller stays centred.
    pub fn new_with_pan(
        src_w: usize,
        src_h: usize,
        dst_w: usize,
        dst_h: usize,
        scale: f64,
        pan_x: i32,
        pan_y: i32,
    ) -> Option<ViewRect> {
        if src_w == 0 || src_h == 0 || dst_w == 0 || dst_h == 0 || !scale.is_finite() || scale <= 0.0
        {
            return None;
        }
        let view_w = ((src_w as f64 * scale).round() as usize).max(1);
        let view_h = ((src_h as f64 * scale).round() as usize).max(1);
        // Where the picture's left/top edge would sit with no pan. When the picture is wider
        // than the surface this is negative (centred crop); the pan may only move it between
        // `dst - view` (right/bottom edge showing) and 0 (left/top edge showing).
        let base_x = (dst_w as isize - view_w as isize) / 2;
        let base_y = (dst_h as isize - view_h as isize) / 2;
        let off_x = if view_w > dst_w {
            (base_x + pan_x as isize).clamp(dst_w as isize - view_w as isize, 0)
        } else {
            base_x
        };
        let off_y = if view_h > dst_h {
            (base_y + pan_y as isize).clamp(dst_h as isize - view_h as isize, 0)
        } else {
            base_y
        };
        let dst_x = off_x.max(0) as usize;
        let dst_y = off_y.max(0) as usize;
        let dst_x1 = (off_x + view_w as isize).clamp(0, dst_w as isize) as usize;
        let dst_y1 = (off_y + view_h as isize).clamp(0, dst_h as isize) as usize;
        Some(ViewRect {
            dst_x,
            dst_y,
            span_w: dst_x1.saturating_sub(dst_x),
            span_h: dst_y1.saturating_sub(dst_y),
            src_x: (dst_x as isize - off_x) as usize,
            src_y: (dst_y as isize - off_y) as usize,
            view_w,
            view_h,
        })
    }

    /// Whether any of the picture is on the surface at all.
    pub fn is_empty(&self) -> bool {
        self.span_w == 0 || self.span_h == 0
    }
}

/// How many threads to spend on one frame at most.
///
/// Four is where a phone stops gaining: the work is memory-bound as much as it is arithmetic, and
/// the small cores do not help. The render thread itself is one of them.
const MAX_THREADS: usize = 4;

/// Paint the parts of the surface the picture does not cover black.
///
/// Only the margins: the area the picture lands on is written by the conversion and painting it
/// first would mean touching it twice, which at 1440p is 14MB per frame of work that is then
/// overwritten.
///
/// Rows `first_row..first_row + rows` only, so this can be split across threads the same way the
/// picture is.
fn paint_margins(
    dst: &mut [u8],
    first_row: usize,
    dst_stride: usize,
    dst_w: usize,
    dst_h: usize,
    view: &ViewRect,
) {
    let rows = dst.len() / dst_stride;
    let row_bytes = dst_w * 4;
    if row_bytes > dst_stride {
        return;
    }
    let last_row = (first_row + rows).min(dst_h);
    let picture_top = view.dst_y;
    let picture_bottom = (view.dst_y + view.span_h).min(dst_h);
    let left = view.dst_x * 4;
    let right = ((view.dst_x + view.span_w) * 4).min(row_bytes);

    for row in first_row..last_row {
        let at = (row - first_row) * dst_stride;
        let line = &mut dst[at..at + row_bytes];
        // Above and below the picture: black from edge to edge.
        if row < picture_top || row >= picture_bottom || view.is_empty() {
            line.fill(0);
            continue;
        }
        // Within the picture's own rows, only the columns beside it.
        if left > 0 {
            line[..left.min(row_bytes)].fill(0);
        }
        if right < row_bytes {
            line[right..].fill(0);
        }
    }
}

/// Convert and scale the visible part of one NV12 picture into the surface buffer.
///
/// `src` is packed NV12: `src_w * src_h` bytes of luma, then `src_w * src_h / 2` bytes of
/// interleaved chroma. `dst` is rows `first_row..` of the surface buffer, `dst_stride` bytes per
/// row.
///
/// Each surface pixel takes the average of the picture pixels it covers, which for a picture that
/// is being shrunk is more than one. That is not decoration: a desktop fitted onto a phone is
/// shrunk about two to one, and picking the nearest pixel instead -- which is what this did before
/// -- drops every other row and column of a glyph, so thin strokes vanish and small text stops
/// being readable. Averaging is one add per picture pixel, and there are never more picture pixels
/// than the picture has; the conversion itself still happens only for surface pixels.
#[allow(clippy::too_many_arguments)]
fn paint_picture(
    src: &[u8],
    src_w: usize,
    src_h: usize,
    dst: &mut [u8],
    first_row: usize,
    dst_stride: usize,
    dst_h: usize,
    view: &ViewRect,
) {
    if view.is_empty() {
        return;
    }
    let luma_len = src_w * src_h;
    let (luma, chroma) = src.split_at(luma_len);
    let rows = dst.len() / dst_stride;
    let last_row = (first_row + rows).min(dst_h);
    // The picture's own rows that this slice covers.
    let from = first_row.max(view.dst_y);
    let to = last_row.min((view.dst_y + view.span_h).min(dst_h));
    if from >= to {
        return;
    }

    // Which picture pixels each surface column covers. Worked out once for the whole slice rather
    // than per row: the mapping does not change from one row to the next.
    let columns = spans(view.src_x, view.view_w, view.span_w, src_w);
    // Dividing by the number of pixels in a block is the only division in the loop, and it is
    // replaced by a reciprocal multiply: at this size a per-pixel integer division costs more than
    // the whole conversion. Rounded up rather than down so that a block average which lands exactly
    // on a half rounds up, as the plain division would; the error that leaves is 1 part in 2^32.
    let mut inverses: Vec<u64> = vec![0; columns.len()];
    // The divisor is the block's area, and the number of picture rows in it only changes every few
    // surface rows, so the table above is only rebuilt when that changes.
    let mut inverse_rows = 0usize;
    // The column sums for one surface row are built up once and then shared by every pixel of it,
    // rather than summing the block separately for each pixel: the same picture row is under every
    // surface pixel of that row, so it is only worth touching it once.
    let mut vsum: Vec<u32> = vec![0; src_w];
    // Whether every surface column sits on exactly one picture column -- true whenever the picture
    // is being enlarged, or shown one to one. That is the common case on a phone -- a desktop is
    // almost always wider than what fits -- and it makes the average below unnecessary: one pixel
    // in, one pixel out. Worked out once rather than per row, and it turns the per-pixel work from
    // "sum a range, then divide" into "read one byte".
    let single_column = columns.iter().all(|c| c.len() == 1);
    // Every pixel of a row is assembled here and the finished row is copied into the surface in one
    // go. The surface buffer is locked graphics memory -- uncached or write-combined on this
    // device -- and a 4-byte store into it costs far more than a 4-byte store into ordinary memory:
    // measured on a 2848x1276 surface, writing pixel by pixel took ~28 ms per frame and the same
    // pixels written this way take a fraction of that, because the copy is a wide sequential store
    // that the memory system can coalesce.
    let mut row_buf: Vec<u8> = vec![0u8; view.span_w * 4];

    for row in from..to {
        let row_span = span_of(view.src_y + (row - view.dst_y), view.view_h, src_h);
        let picture_rows = row_span.len();
        // One divisor per column. Consecutive columns almost always cover the same number of
        // picture pixels, so the division is done when that number changes rather than once per
        // column.
        if picture_rows != inverse_rows {
            inverse_rows = picture_rows;
            let mut last_span = usize::MAX;
            let mut last_inverse = 0u64;
            for (slot, column) in inverses.iter_mut().zip(columns.iter()) {
                if column.len() != last_span {
                    last_span = column.len();
                    let count = (last_span * picture_rows) as u64;
                    last_inverse = ((1u64 << 32) + count - 1) / count;
                }
                *slot = last_inverse;
            }
        }
        // Chroma is subsampled two-to-one in both directions, so there is one chroma row per two
        // picture rows; the one under the middle of the block is the one that belongs to it.
        let chroma_row_at = ((row_span.start + row_span.end) / 2) / 2;
        let chroma_row = &chroma[chroma_row_at * src_w..chroma_row_at * src_w + src_w];
        let luma_line = |picture_row: usize| &luma[picture_row * src_w..picture_row * src_w + src_w];

        let start = (row - first_row) * dst_stride + view.dst_x * 4;
        let end = start + view.span_w * 4;
        let out = &mut dst[start..end];

        if picture_rows == 1 && single_column {
            // One picture pixel per surface pixel: no block average to take, so the loop is a
            // lookup and the colour conversion. This is the path a pinch and a fitted desktop both
            // take, and it is why the cost per output pixel is what decides how smooth zooming is.
            let line = luma_line(row_span.start);
            for (pixel, column) in row_buf.chunks_exact_mut(4).zip(columns.iter()) {
                let src_col = column.start;
                let chroma_at = src_col & !1;
                write_pixel(pixel, line[src_col] as i32, chroma_row[chroma_at],
                    chroma_row[chroma_at + 1]);
            }
            out.copy_from_slice(&row_buf);
            continue;
        }

        if picture_rows == 1 {
            // One picture row under this surface row, but several picture columns per surface
            // column: the block has to be averaged.
            let line = luma_line(row_span.start);
            for ((pixel, column), &inverse) in row_buf
                .chunks_exact_mut(4)
                .zip(columns.iter())
                .zip(inverses.iter())
            {
                let mut sum = 0u32;
                for &picture_col in &line[column.clone()] {
                    sum += picture_col as u32;
                }
                let y = (((sum as u64 * inverse) + ROUND) >> 32) as i32;
                let chroma_at = ((column.start + column.end) / 2) & !1;
                write_pixel(pixel, y, chroma_row[chroma_at], chroma_row[chroma_at + 1]);
            }
            out.copy_from_slice(&row_buf);
            continue;
        }

        vsum.fill(0);
        for picture_row in row_span {
            let line = luma_line(picture_row);
            for (sum, &value) in vsum.iter_mut().zip(line.iter()) {
                *sum += value as u32;
            }
        }
        for ((pixel, column), &inverse) in row_buf
            .chunks_exact_mut(4)
            .zip(columns.iter())
            .zip(inverses.iter())
        {
            let mut sum = 0u32;
            for &value in &vsum[column.clone()] {
                sum += value;
            }
            let y = (((sum as u64 * inverse) + ROUND) >> 32) as i32;
            // One chroma pair serves two columns and two rows.
            let chroma_at = ((column.start + column.end) / 2) & !1;
            write_pixel(pixel, y, chroma_row[chroma_at], chroma_row[chroma_at + 1]);
        }
        out.copy_from_slice(&row_buf);
    }
}

/// Convert one average luma and one chroma pair into R, G, B, A and store it.
///
/// BT.601 limited range in fixed point, which is what the other platforms in this codebase produce
/// and what this path produced before the conversion moved here.
#[inline]
fn write_pixel(pixel: &mut [u8], y: i32, u: u8, v: u8) {
    let c = if y > 16 { y - 16 } else { 0 };
    let d = u as i32 - 128;
    let e = v as i32 - 128;
    let r = (298 * c + 409 * e + 128) >> 8;
    let g = (298 * c - 100 * d - 208 * e + 128) >> 8;
    let b = (298 * c + 516 * d + 128) >> 8;

    pixel[0] = r.clamp(0, 255) as u8;
    pixel[1] = g.clamp(0, 255) as u8;
    pixel[2] = b.clamp(0, 255) as u8;
    // Opaque: a zero here would make the surface transparent where the desktop is.
    pixel[3] = 255;
}

/// Half of one reciprocal's unit, added before the shift so a reciprocal multiply rounds to the
/// nearest whole rather than always down. The column reciprocal is 32 bits and divides once, so
/// half of its unit sits at bit 31; the row reciprocal divides a value that is still 16 bits of
/// fraction, so its own half-unit sits at bit 47.
const ROUND: u64 = 1 << 31;

/// A half-open range of picture pixels that one surface pixel covers.
type Span = std::ops::Range<usize>;

/// The picture pixels that surface position `index` covers, for one axis.
///
/// `offset` is the picture pixel the first visible surface pixel shows and `view` the picture's
/// scaled size, so the range is the part of the picture between this surface pixel's edges.
/// Rounded outwards, so no picture pixel is skipped, and never empty.
fn span_of(index: usize, view: usize, length: usize) -> Span {
    let start = ((index * length) / view).min(length - 1);
    let end = ((index + 1) * length).div_ceil(view).max(start + 1).min(length);
    start..end
}

/// The span of each of `count` surface positions along one axis.
fn spans(offset: usize, view: usize, count: usize, length: usize) -> Vec<Span> {
    (0..count)
        .map(|index| span_of(offset + index, view, length))
        .collect()
}

/// Paint one whole surface buffer from one NV12 picture, on up to `threads` threads.
///
/// The split is by destination rows, so every thread owns a disjoint slice of the buffer: rows
/// above the picture, through it, and below it are each somebody's range and nobody's twice.
#[allow(clippy::too_many_arguments)]
pub fn render(
    src: &[u8],
    src_w: usize,
    src_h: usize,
    dst: &mut [u8],
    dst_stride: usize,
    dst_w: usize,
    dst_h: usize,
    view: &ViewRect,
    threads: usize,
) -> Result<(), String> {
    let luma_len = src_w * src_h;
    if src_w == 0 || src_h == 0 || src.len() < luma_len + luma_len / 2 {
        return Err(format!(
            "picture has {} bytes, needs {} for {}x{}",
            src.len(),
            luma_len + luma_len / 2,
            src_w,
            src_h
        ));
    }
    if dst_stride < dst_w * 4 || dst.len() < dst_stride * dst_h {
        return Err(format!(
            "destination has {} bytes for {}x{} at stride {}",
            dst.len(),
            dst_w,
            dst_h,
            dst_stride
        ));
    }

    let threads = threads.clamp(1, MAX_THREADS);
    // One row per thread is not a split, it is thread startup per row.
    if threads < 2 || dst_h < threads * 2 {
        paint_margins(dst, 0, dst_stride, dst_w, dst_h, view);
        paint_picture(src, src_w, src_h, dst, 0, dst_stride, dst_h, view);
        return Ok(());
    }

    let chunk_rows = dst_h.div_ceil(threads);
    std::thread::scope(|scope| {
        for (index, chunk) in dst.chunks_mut(chunk_rows * dst_stride).enumerate() {
            let first_row = index * chunk_rows;
            scope.spawn(move || {
                paint_margins(chunk, first_row, dst_stride, dst_w, dst_h, view);
                paint_picture(src, src_w, src_h, chunk, first_row, dst_stride, dst_h, view);
            });
        }
    });
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A picture with a recognisable pattern in both planes, so a misplaced row or column shows up.
    fn picture(w: usize, h: usize) -> Vec<u8> {
        let mut data = Vec::with_capacity(w * h * 3 / 2);
        for row in 0..h {
            for col in 0..w {
                data.push(((row * 7 + col * 3) % 256) as u8);
            }
        }
        for row in 0..h / 2 {
            for col in 0..w / 2 {
                data.push(((row * 11 + col * 5) % 256) as u8);
                data.push(((row * 13 + col * 17) % 256) as u8);
            }
        }
        data
    }

    fn convert(y: u8, u: u8, v: u8) -> [u8; 4] {
        let c = if y as i32 > 16 { y as i32 - 16 } else { 0 };
        let d = u as i32 - 128;
        let e = v as i32 - 128;
        [
            ((298 * c + 409 * e + 128) >> 8).clamp(0, 255) as u8,
            ((298 * c - 100 * d - 208 * e + 128) >> 8).clamp(0, 255) as u8,
            ((298 * c + 516 * d + 128) >> 8).clamp(0, 255) as u8,
            255,
        ]
    }

    /// The picture pixels a surface position covers: floor of where it starts, ceiling of where it
    /// ends, never empty. Written with exact integer arithmetic because a floating-point version
    /// disagrees with it on positions that land exactly on a pixel boundary -- which is most of
    /// them at a whole-number scale.
    fn reference_span(index: usize, view: usize, length: usize) -> (usize, usize) {
        let first = index * length;
        let last = (index + 1) * length;
        let start = (first / view).min(length - 1);
        let end = last.div_ceil(view).clamp(start + 1, length);
        (start, end)
    }

    /// What the surface must contain, written the obvious way and independently of the code under
    /// test: for every surface pixel either the average of the picture pixels under it, or black.
    fn reference(
        src: &[u8],
        src_w: usize,
        src_h: usize,
        dst_w: usize,
        dst_h: usize,
        view: &ViewRect,
    ) -> Vec<u8> {
        let luma = &src[..src_w * src_h];
        let chroma = &src[src_w * src_h..];
        let mut out = vec![0u8; dst_w * dst_h * 4];
        for y in 0..dst_h {
            for x in 0..dst_w {
                let inside = y >= view.dst_y
                    && y < view.dst_y + view.span_h
                    && x >= view.dst_x
                    && x < view.dst_x + view.span_w;
                let at = (y * dst_w + x) * 4;
                if !inside {
                    out[at..at + 4].fill(0);
                    continue;
                }
                let (r0, r1) = reference_span(view.src_y + (y - view.dst_y), view.view_h, src_h);
                let (c0, c1) = reference_span(view.src_x + (x - view.dst_x), view.view_w, src_w);
                let mut sum = 0u32;
                let mut count = 0u32;
                for row in r0..r1 {
                    for col in c0..c1 {
                        sum += luma[row * src_w + col] as u32;
                        count += 1;
                    }
                }
                // Rounded to nearest, which is what the reciprocal multiply in the code under test
                // does; truncating here would make every block average disagree by one.
                let luma_value = ((sum + count / 2) / count) as u8;
                let chroma_row = (r0 + r1) / 2 / 2;
                let chroma_col = ((c0 + c1) / 2) & !1;
                let uv = chroma_row * src_w + chroma_col;
                out[at..at + 4].copy_from_slice(&convert(luma_value, chroma[uv], chroma[uv + 1]));
            }
        }
        out
    }

    fn check(src_w: usize, src_h: usize, dst_w: usize, dst_h: usize, scale: f64) {
        let src = picture(src_w, src_h);
        let view = ViewRect::new(src_w, src_h, dst_w, dst_h, scale).expect("a view rect");
        let want = reference(&src, src_w, src_h, dst_w, dst_h, &view);
        // A stride wider than the width, because that is what the graphics stack hands out and a
        // row copy that assumes otherwise shears the picture.
        let stride = dst_w * 4 + 64;
        for threads in [1usize, 2, 3, 4] {
            let mut got = vec![0xAAu8; stride * dst_h];
            render(
                &src, src_w, src_h, &mut got, stride, dst_w, dst_h, &view, threads,
            )
            .expect("a render");
            for y in 0..dst_h {
                let row = &got[y * stride..y * stride + dst_w * 4];
                let want_row = &want[y * dst_w * 4..y * dst_w * 4 + dst_w * 4];
                // The average is computed with a reciprocal multiply, so a channel may land one
                // step away from the reference's exact division. Anything larger than that is a
                // real disagreement, which is what this test is for.
                for (index, (got_byte, want_byte)) in row.iter().zip(want_row.iter()).enumerate() {
                    let channel = index % 4;
                    let tolerance = if channel == 3 { 0 } else { 1 };
                    assert!(
                        got_byte.abs_diff(*want_byte) <= tolerance,
                        "row {} byte {} (channel {}) is {} but should be {} for {}x{} -> {}x{} at \
                         scale {} on {} threads",
                        y,
                        index,
                        channel,
                        got_byte,
                        want_byte,
                        src_w,
                        src_h,
                        dst_w,
                        dst_h,
                        scale,
                        threads
                    );
                }
            }
            // Nothing outside the width may be written: the stride bytes past the picture are the
            // graphics stack's, and scribbling on them corrupts whatever is packed there.
            for y in 0..dst_h {
                let tail = &got[y * stride + dst_w * 4..(y + 1) * stride];
                assert!(
                    tail.iter().all(|b| *b == 0xAA),
                    "row {} wrote past the picture width on {} threads",
                    y,
                    threads
                );
            }
        }
    }

    #[test]
    fn fits_a_wide_desktop_into_a_portrait_surface() {
        check(256, 144, 128, 284, 0.5);
    }

    #[test]
    fn crops_when_the_picture_covers_the_surface() {
        check(256, 144, 128, 284, 2.0);
    }

    #[test]
    fn shows_one_to_one_and_crops_both_edges() {
        check(256, 144, 128, 100, 1.0);
    }

    #[test]
    fn keeps_the_whole_picture_visible_when_it_is_smaller() {
        check(64, 36, 128, 72, 1.0);
    }

    #[test]
    fn a_non_integer_scale_still_lands_on_pixels() {
        check(256, 144, 200, 200, 0.37);
    }

    #[test]
    fn a_picture_larger_than_the_surface_is_centred() {
        check(256, 144, 100, 60, 1.0);
    }

    #[test]
    fn panning_moves_the_visible_window_within_the_picture() {
        // 256x144 at 2x is 512x288 into a 100x100 surface. Centred, the window starts at
        // (206, 94). A positive pan shifts the window right/down, showing the picture further
        // towards its right/bottom edge.
        let centred = ViewRect::new(256, 144, 100, 100, 2.0).expect("a view rect");
        let right = ViewRect::new_with_pan(256, 144, 100, 100, 2.0, 40, 20).expect("a view rect");
        assert_eq!(right.dst_x, 0);
        assert_eq!(right.dst_y, 0);
        assert_eq!(right.span_w, 100);
        assert_eq!(right.view_w, 512);
        // A positive pan moves the picture's left/top edge right/down in the surface, which
        // shows an earlier picture pixel in the first visible column: src_x goes down by the pan,
        // the opposite of what the offset itself does.
        assert_eq!(right.src_x, centred.src_x - 40);
        assert_eq!(right.src_y, centred.src_y - 20);
        // Never exposes a blank margin: the picture's left/top edge can be brought to the
        // surface's left/top, but no further (a positive pan is clamped at offset 0, which
        // shows picture pixel 0 first), and a negative pan stops with the picture's right/bottom
        // edge flush with the surface's.
        let clamped = ViewRect::new_with_pan(256, 144, 100, 100, 2.0, 100_000, -100_000)
            .expect("a view rect");
        assert_eq!(clamped.src_x, 0);
        assert_eq!(clamped.src_y, (288 - 100) as usize);
    }

    #[test]
    fn panning_does_nothing_when_the_picture_fits() {
        // 64x36 at 1x fits in 128x72; its margins stay symmetrical whatever pan is asked for.
        let centred = ViewRect::new(64, 36, 128, 72, 1.0).expect("a view rect");
        let panned = ViewRect::new_with_pan(64, 36, 128, 72, 1.0, 30, -30).expect("a view rect");
        assert_eq!(panned, centred);
    }

    #[test]
    fn a_picture_narrower_than_a_row_of_threads_is_still_whole() {
        // One row is less than two threads can usefully split, and the split must not lose it.
        check(64, 36, 256, 3, 4.0);
    }

    #[test]
    fn rejects_a_truncated_picture() {
        let src = vec![0u8; 10];
        let view = ViewRect::new(64, 36, 64, 36, 1.0).expect("a view rect");
        let mut dst = vec![0u8; 64 * 36 * 4];
        assert!(render(&src, 64, 36, &mut dst, 64 * 4, 64, 36, &view, 1).is_err());
    }

    #[test]
    fn rejects_a_destination_that_is_too_small() {
        let src = picture(64, 36);
        let view = ViewRect::new(64, 36, 64, 36, 1.0).expect("a view rect");
        let mut dst = vec![0u8; 64 * 36 * 4 - 4];
        assert!(render(&src, 64, 36, &mut dst, 64 * 4, 64, 36, &view, 1).is_err());
    }

    #[test]
    fn an_empty_view_leaves_a_black_surface() {
        let src = picture(64, 36);
        let view = ViewRect {
            dst_x: 0,
            dst_y: 0,
            span_w: 0,
            span_h: 0,
            src_x: 0,
            src_y: 0,
            view_w: 64,
            view_h: 36,
        };
        let mut dst = vec![0x55u8; 32 * 32 * 4];
        render(&src, 64, 36, &mut dst, 32 * 4, 32, 32, &view, 2).expect("a render");
        assert!(dst.iter().all(|b| *b == 0));
    }
}
